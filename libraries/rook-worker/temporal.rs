use super::*;
#[path = "../../platforms/common/temporal_endpoint.rs"]
mod endpoint;
use endpoint::Transport;
use temporalio_client::{
    Client, ClientOptions, Connection, ConnectionOptions, WorkflowExecutionStatus,
    WorkflowIdConflictPolicy, WorkflowIdReusePolicy, WorkflowStartOptions,
};
use temporalio_common::error::ApplicationFailure;
use temporalio_macros::{activities, workflow, workflow_methods};
use temporalio_sdk::{
    activities::{ActivityContext, ActivityError},
    ChildWorkflowOptions, Runtime, SyncWorkflowContext, Worker, WorkerOptions, WorkflowContext,
    WorkflowContextView, WorkflowResult, WorkflowTermination,
};

impl AttemptLimit {
    pub(super) fn temporal(self) -> temporalio_sdk::ActivityOptions {
        let mut options =
            temporalio_sdk::ActivityOptions::with_start_to_close_timeout(Duration::from_secs(70))
                .heartbeat_timeout(Duration::from_secs(6))
                .build();
        options.retry_policy = Some(
            temporalio_common::RetryPolicy::builder()
                .maximum_attempts(self.get())
                .build(),
        );
        options
    }
}

struct Activities;
#[activities]
impl Activities {
    #[activity]
    async fn execute(ctx: ActivityContext, task: Task) -> Result<Receipt, ActivityError> {
        let activity = catalog::execute(task, Engine::Temporal);
        tokio::pin!(activity);
        let mut beats = tokio::time::interval(Duration::from_secs(2));
        loop {
            tokio::select! {
                answer=&mut activity=>return Ok(answer?),
                _=beats.tick()=>ctx.record_heartbeat(()).await?,
            }
        }
    }
}
fn failed(err: anyhow::Error) -> WorkflowTermination {
    ApplicationFailure::non_retryable(err).into()
}
#[workflow]
#[derive(Default)]
struct Phase;
#[workflow_methods]
impl Phase {
    #[run(name = crate::worker::PHASE)]
    async fn run(ctx: &mut WorkflowContext<Self>, task: Task) -> WorkflowResult<Receipt> {
        Ok(ctx
            .execute_activity(Activities::execute, task.clone(), task.attempts.temporal())
            .await?)
    }
}

#[workflow]
#[derive(Default)]
struct Portable {
    message: Option<String>,
    step: usize,
}
#[workflow_methods]
impl Portable {
    #[signal(name = crate::worker::SIGNAL)]
    fn receive(&mut self, _ctx: &mut SyncWorkflowContext<Self>, value: String) {
        if APP
            .signal
            .is_some_and(|signal| (signal.accept)(self.message.as_deref(), &value))
        {
            self.message = Some(value)
        }
    }

    #[query]
    fn progress(&self, _ctx: &WorkflowContextView) -> usize {
        self.step
    }

    #[run(name = crate::worker::NAME)]
    async fn run(ctx: &mut WorkflowContext<Self>, id: String) -> WorkflowResult<String> {
        let mut state = Execution::new(id.clone()).map_err(failed)?;
        while let Some((past, effect)) = state.next().map_err(failed)? {
            ctx.state_mut(|s| s.step = past.step);
            let answer = match &effect {
                Effect::Batch {
                    name,
                    args,
                    width,
                    attempts,
                } => {
                    let mut results = Vec::new();
                    for (chunk, part) in args.chunks(*width).enumerate() {
                        let mut pending = Vec::new();
                        for (i, arg) in part.iter().enumerate() {
                            let task = past
                                .task(chunk * width + i, name, arg, *attempts)
                                .map_err(failed)?;
                            let call = ctx.execute_activity(
                                Activities::execute,
                                task.clone(),
                                task.attempts.temporal(),
                            );
                            pending.push((task, call));
                        }
                        for (task, call) in pending {
                            results.push(task.check(call.await?).map_err(failed)?);
                        }
                    }
                    Some(serde_json::to_string(&results).map_err(|e| failed(e.into()))?)
                }
                Effect::Child {
                    name,
                    raw,
                    attempts,
                } => {
                    let task = past.task(0, name, raw, *attempts).map_err(failed)?;
                    let child = ctx
                        .start_child_workflow(
                            Phase::run,
                            task.clone(),
                            ChildWorkflowOptions::workflow_id(task.id.clone()),
                        )
                        .await?;
                    Some(task.check(child.result().await?).map_err(failed)?)
                }
                Effect::Receive(r) if APP.signal.is_some() && r.topic == SIGNAL => {
                    temporalio_sdk::workflows::select! {
                        signal=ctx.wait_condition(|s|s.message.is_some())=>{signal?;ctx.state_mut(|s|s.message.take())},
                        _=ctx.timer(Duration::from_secs(r.timeout_seconds))=>None,
                    }
                }
                Effect::Sleep(ms) => {
                    ctx.timer(Duration::from_millis(*ms)).await;
                    None
                }
                _ => return Err(failed(anyhow::anyhow!("unsupported command"))),
            };
            state = past.resume(effect, answer).map_err(failed)?;
        }
        Ok(id)
    }
}

#[workflow]
#[derive(Default)]
struct Direct;

#[workflow_methods]
impl Direct {
    #[run(name = crate::worker::DIRECT)]
    async fn run(ctx: &mut WorkflowContext<Self>, id: String) -> WorkflowResult<String> {
        let hooks = native().map_err(failed)?;
        let mut step = 0;
        loop {
            let task = hooks.task(&id, step).map_err(failed)?;
            let receipt = ctx
                .execute_activity(Activities::execute, task.clone(), task.attempts.temporal())
                .await?;
            let Some(delay) = hooks.advance(&task, receipt).map_err(failed)? else {
                return Ok(id);
            };
            if !delay.is_zero() {
                ctx.timer(delay).await;
            }
            step += 1;
        }
    }
}

async fn sync(client: &Client, row: &catalog::Run) -> Result<Status> {
    let id = row.workflow_id();
    let handle = client.get_workflow_handle::<Portable>(&id);
    if row.needs_start() {
        let opts = WorkflowStartOptions::new(NAME, &id)
            .id_conflict_policy(WorkflowIdConflictPolicy::UseExisting)
            .id_reuse_policy(WorkflowIdReusePolicy::RejectDuplicate)
            .build();
        let started = if row.direct {
            client
                .start_workflow(Direct::run, row.id.clone(), opts)
                .await
                .map(|_| ())
        } else {
            client
                .start_workflow(Portable::run, row.id.clone(), opts)
                .await
                .map(|_| ())
        };
        if let Err(e) = started {
            if handle.describe(Default::default()).await.is_err() {
                return Err(e.into());
            }
        }
    }
    match handle.describe(Default::default()).await?.status() {
        WorkflowExecutionStatus::Completed => return Ok(Status::Completed),
        WorkflowExecutionStatus::Running => {}
        _ => return Ok(Status::Failed),
    }
    if let Some(signal) = row.pending_signal()? {
        let mut options = temporalio_client::WorkflowSignalOptions::default();
        options.request_id = Some(format!("{id}/{signal}"));
        handle.signal(Portable::receive, signal, options).await?;
    }
    Ok(Status::Running)
}

fn endpoint_for(raw: &str, credentials: bool) -> Result<temporalio_client::Url> {
    let mut url = raw.parse::<temporalio_client::Url>()?;
    ensure!(
        url.username().is_empty()
            && url.password().is_none()
            && url.path() == "/"
            && url.query().is_none()
            && url.fragment().is_none(),
        "expected a Temporal origin"
    );
    let transport = Transport::parse(url.scheme(), url.host_str().unwrap_or_default())
        .ok_or_else(|| anyhow::anyhow!("remote Temporal endpoints require HTTPS"))?;
    if let Transport::Loopback(ip) = transport {
        ensure!(
            !credentials,
            "Temporal credentials and custom CAs require HTTPS"
        );
        url.set_ip_host(ip)
            .map_err(|_| anyhow::anyhow!("invalid loopback address"))?;
    }
    Ok(url)
}

pub async fn serve() -> Result<()> {
    let url =
        std::env::var("ROOK_TEMPORAL_ENDPOINT").unwrap_or_else(|_| "http://127.0.0.1:7233".into());
    let runtime = Runtime::from_current_tokio(Default::default())?;
    let ca = std::env::var_os("ROOK_TEMPORAL_CA_FILE")
        .map(std::fs::read)
        .transpose()?;
    let api_key = std::env::var("TEMPORAL_API_KEY").ok();
    let endpoint = endpoint_for(&url, ca.is_some() || api_key.is_some())?;
    let tls = (endpoint.scheme() == "https").then(|| {
        temporalio_client::TlsOptions::builder()
            .maybe_server_root_ca_cert(ca)
            .build()
    });
    let opts = ConnectionOptions::new(endpoint)
        .maybe_tls_options(tls)
        .maybe_api_key(api_key)
        .build();
    let conn = Connection::connect(opts).await?;
    let client = Client::new(
        conn,
        ClientOptions::new(
            std::env::var("TEMPORAL_NAMESPACE").unwrap_or_else(|_| "default".to_string()),
        )
        .build(),
    )?;
    let opts = WorkerOptions::new(NAME)
        .register_workflow::<Portable>()?
        .register_workflow::<Phase>()?;
    let opts = if APP.native.is_some() {
        opts.register_workflow::<Direct>()?
    } else {
        opts
    };
    let opts = opts.register_activities(Activities).build();
    let mut worker = Worker::new(&runtime, client.clone(), opts)?;
    tokio::select! {
        result = worker.run() => { result?; Ok(()) },
        result = catalog::relay(Engine::Temporal, async |row| sync(&client, row).await) => result,
    }
}

#[cfg(test)]
mod endpoint_tests {
    use super::endpoint_for;

    #[test]
    fn reject_plaintext_credentials_and_non_origins() {
        assert!(endpoint_for("http://localhost:7233", true).is_err());
        assert!(endpoint_for("http://example.org", false).is_err());
        assert!(endpoint_for("https://user@example.org", false).is_err());
        assert!(endpoint_for("https://example.org/api", false).is_err());
        assert!(endpoint_for("https://example.org", true).is_ok());
        assert_eq!(
            endpoint_for("http://localhost:7233", false)
                .unwrap()
                .host_str(),
            Some("127.0.0.1")
        );
    }
}
