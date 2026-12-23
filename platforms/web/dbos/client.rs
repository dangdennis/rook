use crate::{abi::roc_host, roc_platform_abi::RocStr};
use dbos::{
    Client, ClientConfig, EngineOnly, EnqueueOptions, PortableWorkflowArgs, SendMessage,
    SendOptions, SerializationFormat, WorkflowHandle,
};
use serde::Deserialize;
use serde_json::Value;
use std::{sync::OnceLock, time::Duration};
use tokio::{
    runtime::Runtime,
    sync::{OnceCell, Semaphore},
    time::timeout,
};

const DEADLINE: Duration = Duration::from_secs(10);
static RUNTIME: OnceLock<std::io::Result<Runtime>> = OnceLock::new();
static CLIENT: OnceCell<Client> = OnceCell::const_new();
static SLOTS: Semaphore = Semaphore::const_new(16);

#[derive(Deserialize)]
struct Workflow {
    id: String,
    name: String,
    queue: String,
    application: String,
}

#[derive(Deserialize)]
struct Message {
    workflow_id: String,
    id: String,
    topic: String,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "lowercase")]
enum Request {
    Enqueue { work: Workflow, args: String },
    Send { message: Message, value: String },
    Status { id: String },
}

type Result<T> = std::result::Result<T, &'static str>;

fn key(value: &str) -> bool {
    !value.trim().is_empty() && value.len() <= 512 && !value.chars().any(char::is_control)
}

impl Request {
    fn decode(input: &str) -> Result<Self> {
        if input.len() > 65536 {
            return Err("InvalidInput");
        }
        let request: Self = serde_json::from_str(input).map_err(|_| "InvalidInput")?;
        let valid = match &request {
            Self::Enqueue { work, .. } => [&work.id, &work.name, &work.queue, &work.application]
                .iter()
                .all(|field| key(field)),
            Self::Send { message, .. } => [&message.workflow_id, &message.id, &message.topic]
                .iter()
                .all(|field| key(field)),
            Self::Status { id } => key(id),
        };
        if valid {
            Ok(request)
        } else {
            Err("InvalidInput")
        }
    }

    async fn execute(self, client: &Client) -> Result<String> {
        match self {
            Self::Enqueue { work, args } => {
                let options = EnqueueOptions {
                    workflow_id: Some(&work.id),
                    app_name: Some(&work.application),
                    ..EnqueueOptions::new(&work.queue)
                };
                let args = PortableWorkflowArgs {
                    positional_args: serde_json::from_str(&args).map_err(|_| "InvalidInput")?,
                    named_args: Default::default(),
                };
                let handle: WorkflowHandle<Value, EngineOnly> = client
                    .enqueue_portable(work.name.as_str(), args, options)
                    .await
                    .map_err(write_error)?;
                Ok(handle.workflow_id().to_owned())
            }
            Self::Send { message, value } => {
                let value: Value = serde_json::from_str(&value).map_err(|_| "InvalidInput")?;
                client
                    .send_with(
                        SendMessage {
                            topic: Some(&message.topic),
                            idempotency_key: Some(&message.id),
                            ..SendMessage::new(&message.workflow_id, &value)
                        },
                        SendOptions {
                            serialization: SerializationFormat::Portable,
                            ..Default::default()
                        },
                    )
                    .await
                    .map_err(write_error)?;
                Ok(String::new())
            }
            Self::Status { id } => {
                let status = client
                    .workflow_status(&id)
                    .await
                    .map_err(|_| "Unavailable")?;
                Ok(status
                    .map(|state| state.as_str())
                    .unwrap_or("MISSING")
                    .to_owned())
            }
        }
    }
}

fn write_error(error: dbos::Error) -> &'static str {
    match error {
        dbos::Error::InvalidArgument { .. } => "InvalidInput",
        _ => "OutcomeUnknown",
    }
}

async fn connect() -> Result<Client> {
    let config = ClientConfig::from_env();
    if config.database_url.is_empty() {
        return Err("Configuration");
    }
    Client::connect(config).await.map_err(|error| match error {
        dbos::Error::Config(_) => "Configuration",
        _ => "Unavailable",
    })
}

fn call(input: &str) -> Result<String> {
    let request = Request::decode(input)?;
    let permit = SLOTS.try_acquire().map_err(|_| "Busy")?;
    let runtime = RUNTIME
        .get_or_init(|| {
            tokio::runtime::Builder::new_multi_thread()
                .worker_threads(2)
                .enable_all()
                .build()
        })
        .as_ref()
        .map_err(|_| "Unavailable")?;
    let (tx, rx) = std::sync::mpsc::sync_channel(1);
    runtime.spawn(async move {
        let _permit = permit;
        let result = async {
            let deadline = tokio::time::Instant::now() + DEADLINE;
            let client = tokio::time::timeout_at(deadline, CLIENT.get_or_try_init(connect))
                .await
                .map_err(|_| "TimedOut")??;
            let timeout_error = if matches!(request, Request::Status { .. }) {
                "TimedOut"
            } else {
                "OutcomeUnknown"
            };
            tokio::time::timeout_at(deadline, request.execute(client))
                .await
                .map_err(|_| timeout_error)?
        }
        .await;
        let _ = tx.send(result);
    });
    rx.recv().unwrap_or(Err("OutcomeUnknown"))
}

pub(crate) fn shutdown() {
    SLOTS.close();
    if let (Some(Ok(runtime)), Some(client)) = (RUNTIME.get(), CLIENT.get()) {
        let (tx, rx) = std::sync::mpsc::sync_channel(1);
        runtime.spawn(async move {
            let _ = timeout(DEADLINE, client.close()).await;
            let _ = tx.send(());
        });
        let _ = rx.recv_timeout(DEADLINE);
    }
}

#[no_mangle]
pub extern "C" fn hosted_dbos_call(request: RocStr) -> RocStr {
    let host = roc_host();
    let result = crate::inline::blocking(|| call(request.as_str()));
    unsafe { request.decref(host) };
    let (status, value) = match result {
        Ok(value) => ("ok", value),
        Err(status) => (status, String::new()),
    };
    let reply = serde_json::json!({ "status": status, "value": value });
    RocStr::from_str(&reply.to_string(), host)
}
