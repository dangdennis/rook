use super::*;
use dbos::{Config, StartOptions, WorkflowRef, DBOS};
use replay::WorkerError;

static CHILD: OnceLock<WorkflowRef<Task, Receipt, WorkerError>> = OnceLock::new();
type DbResult<T> = dbos::Result<T, WorkerError>;

impl AttemptLimit {
    pub(super) fn dbos(self) -> dbos::StepOptions<WorkerError> {
        dbos::StepOptions {
            max_attempts: self.get(),
            interval: Duration::from_secs(1),
            ..Default::default()
        }
    }
}

fn failure(e: anyhow::Error) -> dbos::Error<WorkerError> {
    WorkerError::Protocol(e.to_string()).into()
}

async fn activity(task: Task) -> DbResult<Receipt> {
    let options = task.attempts.dbos();
    dbos::step_with(&task.stage, options, || async {
        catalog::execute(task.clone(), Engine::Dbos)
            .await
            .map_err(failure)
    })
    .await
}

async fn run(id: String) -> DbResult<String> {
    let mut state = Execution::new(id.clone()).map_err(failure)?;
    while let Some((past, effect)) = state.next().map_err(failure)? {
        let answer = match &effect {
            Effect::Batch {
                name,
                args,
                width,
                attempts,
            } => {
                let mut results = Vec::new();
                for (chunk, part) in args.chunks(*width).enumerate() {
                    let calls = part.iter().enumerate().map(|(i, arg)| {
                        let task = past.task(chunk * width + i, name, arg, *attempts);
                        async move {
                            let task = task.map_err(failure)?;
                            task.check(activity(task.clone()).await?).map_err(failure)
                        }
                    });
                    results.extend(futures::future::try_join_all(calls).await?);
                }
                Some(serde_json::to_string(&results).map_err(|_| WorkerError::InvalidOutput)?)
            }
            Effect::Child {
                name,
                raw,
                attempts,
            } => {
                let task = past.task(0, name, raw, *attempts).map_err(failure)?;
                let result = CHILD.get().unwrap().run(task.clone()).await?;
                Some(task.check(result).map_err(failure)?)
            }
            Effect::Receive(r) => {
                dbos::recv::<String, WorkerError>(
                    Some(&r.topic),
                    Duration::from_secs(r.timeout_seconds),
                )
                .await?
            }
            Effect::Sleep(ms) => {
                dbos::sleep::<WorkerError>(Duration::from_millis(*ms)).await?;
                None
            }
            Effect::Event(e) => {
                dbos::set_event::<_, WorkerError>(&e.key, &e.value).await?;
                None
            }
        };
        state = past.resume(effect, answer).map_err(failure)?;
    }
    Ok(id)
}

async fn direct(id: String) -> DbResult<String> {
    let hooks = native().map_err(failure)?;
    let mut step = 0;
    loop {
        let task = hooks.task(&id, step).map_err(failure)?;
        let receipt = activity(task.clone()).await?;
        let Some(delay) = hooks.advance(&task, receipt).map_err(failure)? else {
            return Ok(id);
        };
        if !delay.is_zero() {
            dbos::sleep::<WorkerError>(delay).await?;
        }
        step += 1;
    }
}

async fn sync(
    db: &DBOS,
    flow: &WorkflowRef<String, String, WorkerError>,
    row: &catalog::Run,
) -> Result<Status> {
    let id = row.workflow_id();
    if row.needs_start() {
        flow.start_with(
            row.id.clone(),
            StartOptions {
                workflow_id: Some(&id),
                ..Default::default()
            },
        )
        .await?;
    }
    let handle = db.retrieve_workflow::<String, WorkerError>(&id)?;
    match handle.status().await? {
        dbos::sysdb::types::WorkflowStatus::Success => return Ok(Status::Completed),
        dbos::sysdb::types::WorkflowStatus::Pending
        | dbos::sysdb::types::WorkflowStatus::Enqueued
        | dbos::sysdb::types::WorkflowStatus::Delayed => {}
        _ => return Ok(Status::Failed),
    }
    if let Some(signal) = row.pending_signal()? {
        let key = format!("{id}/{signal}");
        db.send_with(
            dbos::SendMessage {
                destination_id: &id,
                topic: Some(SIGNAL),
                message: &signal,
                idempotency_key: Some(&key),
            },
            Default::default(),
        )
        .await?;
    }
    Ok(Status::Running)
}

pub async fn serve() -> Result<()> {
    let mut config = Config::from_env(APP.name);
    config.executor_id = Some(std::env::var("ROOK_EXECUTOR_ID")?);
    config.app_version = Some(NAME.into());
    let db = DBOS::new(config);
    CHILD
        .set(db.register_workflow(PHASE, activity)?)
        .map_err(|_| anyhow::anyhow!("duplicate worker"))?;
    let flow = db.register_workflow(NAME, run)?;
    let native = if APP.native.is_some() {
        Some(db.register_workflow(DIRECT, direct)?)
    } else {
        None
    };
    db.launch().await?;
    catalog::relay(Engine::Dbos, async |row| {
        let workflow = if row.direct {
            native
                .as_ref()
                .ok_or_else(|| anyhow::anyhow!("missing direct workflow"))?
        } else {
            &flow
        };
        sync(&db, workflow, row).await
    })
    .await
}
