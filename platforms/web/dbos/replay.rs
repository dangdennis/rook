use serde::{de::DeserializeOwned, Deserialize, Serialize};
use serde_json::Value;
use std::cell::RefCell;
use std::fmt;
use std::time::Duration;

const MAX_STEPS: usize = 256;
const MAX_BYTES: usize = 1024 * 1024;
const READY: u8 = 0;
const PENDING: u8 = 1;
const FAILED: u8 = 2;
const TIMEOUT: u8 = 3;

#[derive(Debug, Deserialize, Serialize)]
pub(crate) enum WorkerError {
    Protocol(String),
    Limit,
    Handler,
    InvalidInput,
    InvalidOutput,
}

impl fmt::Display for WorkerError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "Roc workflow error: {self:?}")
    }
}

impl std::error::Error for WorkerError {}

fn protocol(message: &str) -> WorkerError {
    WorkerError::Protocol(message.to_owned())
}

#[derive(Debug, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub(crate) struct Event {
    pub(crate) key: String,
    pub(crate) value: Value,
}

#[derive(Debug, Deserialize, PartialEq)]
#[serde(deny_unknown_fields)]
pub(crate) struct Receive {
    pub(crate) topic: String,
    pub(crate) timeout_seconds: u64,
}

#[derive(Debug, PartialEq)]
pub(crate) enum Effect {
    Batch {
        name: String,
        args: Vec<String>,
        width: usize,
        attempts: u32,
    },
    Sleep(u64),
    Child {
        name: String,
        raw: String,
        attempts: u32,
    },
    Event(Event),
    Receive(Receive),
}

struct Checkpoint {
    effect: Effect,
    message: Option<String>,
}

pub(crate) struct Replay {
    name: &'static str,
    input: Vec<u8>,
    history: Vec<Checkpoint>,
    bytes: usize,
}

struct Pass {
    replay: Replay,
    cursor: usize,
    command: Vec<u8>,
    read_message: Option<usize>,
    pending: Option<Effect>,
    output: Option<Vec<u8>>,
    error: Option<WorkerError>,
}

impl Replay {
    pub(crate) fn new(name: &'static str, input: Vec<u8>) -> Result<Self, WorkerError> {
        if input.len() > MAX_BYTES {
            return Err(WorkerError::Limit);
        }
        Ok(Self {
            name,
            bytes: input.len(),
            input,
            history: Vec::new(),
        })
    }

    pub(crate) fn resume(
        mut self,
        effect: Effect,
        message: Option<String>,
    ) -> Result<Self, WorkerError> {
        if let Some(value) = &message {
            if value.len() > MAX_BYTES - self.bytes {
                return Err(WorkerError::Limit);
            }
            self.bytes += value.len();
        }
        self.history.push(Checkpoint { effect, message });
        Ok(self)
    }
}

impl Pass {
    fn input(&self) -> &[u8] {
        match self.read_message {
            None => &self.replay.input,
            Some(index) => self.replay.history[index]
                .message
                .as_deref()
                .unwrap_or("")
                .as_bytes(),
        }
    }

    fn writable(&self) -> Result<(), WorkerError> {
        if self.pending.is_some() || self.output.is_some() {
            return Err(protocol("continued after suspension or completion"));
        }
        Ok(())
    }

    fn submit(&mut self, op: u8) -> Result<u8, WorkerError> {
        self.writable()?;
        let command = std::mem::take(&mut self.command);
        let effect = match op {
            1 => Effect::Event(
                serde_json::from_slice(&command).map_err(|_| protocol("invalid event"))?,
            ),
            2 => Effect::Receive(
                serde_json::from_slice(&command).map_err(|_| protocol("invalid receive"))?,
            ),
            3 => {
                if self.cursor != self.replay.history.len() {
                    return Err(protocol("completed before replaying every checkpoint"));
                }
                self.output = Some(command);
                return Ok(READY);
            }
            4 => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Batch {
                    name: String,
                    args: Vec<String>,
                    width: usize,
                    attempts: u32,
                }
                let Batch {
                    name,
                    args,
                    width,
                    attempts,
                } = serde_json::from_slice(&command).map_err(|_| protocol("invalid batch"))?;
                if !(1..=20).contains(&attempts)
                    || !(1..=32).contains(&width)
                    || !(1..=128).contains(&args.len())
                {
                    return Err(WorkerError::Limit);
                }
                Effect::Batch {
                    name,
                    args,
                    width,
                    attempts,
                }
            }
            5 => Effect::Sleep(
                serde_json::from_slice(&command).map_err(|_| protocol("invalid delay"))?,
            ),
            6 => {
                #[derive(Deserialize)]
                #[serde(deny_unknown_fields)]
                struct Child {
                    name: String,
                    raw: String,
                    attempts: u32,
                }
                let Child {
                    name,
                    raw,
                    attempts,
                } = serde_json::from_slice(&command).map_err(|_| protocol("invalid child"))?;
                if !(1..=20).contains(&attempts) {
                    return Err(WorkerError::Limit);
                }
                Effect::Child {
                    name,
                    raw,
                    attempts,
                }
            }
            _ => return Err(protocol("unknown operation")),
        };
        if let Some(prior) = self.replay.history.get(self.cursor) {
            if prior.effect != effect {
                return Err(protocol("effect differs from its checkpoint"));
            }
            let index = self.cursor;
            self.cursor += 1;
            if matches!(
                effect,
                Effect::Receive(_) | Effect::Batch { .. } | Effect::Child { .. }
            ) {
                self.read_message = Some(index);
                if prior.message.is_none() {
                    return Ok(TIMEOUT);
                }
            }
            return Ok(READY);
        }
        if self.cursor >= MAX_STEPS || self.replay.bytes + command.len() > MAX_BYTES {
            return Err(WorkerError::Limit);
        }
        self.replay.bytes += command.len();
        self.pending = Some(effect);
        Ok(PENDING)
    }
}

thread_local! {
    static PASS: RefCell<Option<Pass>> = const { RefCell::new(None) };
}

fn callback(action: impl FnOnce(&mut Pass) -> Result<u8, WorkerError>) -> u8 {
    PASS.with_borrow_mut(|slot| {
        let Some(pass) = slot else { return FAILED };
        if pass.error.is_some() {
            return FAILED;
        }
        match action(pass) {
            Ok(status) => status,
            Err(error) => {
                pass.error = Some(error);
                FAILED
            }
        }
    })
}

#[no_mangle]
pub extern "C" fn rook_workflow_name(index: u64) -> u16 {
    PASS.with_borrow(|slot| {
        slot.as_ref()
            .and_then(|pass| {
                pass.replay
                    .name
                    .as_bytes()
                    .get(usize::try_from(index).ok()?)
            })
            .map_or(256, |byte| u16::from(*byte))
    })
}

#[no_mangle]
pub extern "C" fn rook_workflow_read(index: u64) -> u16 {
    PASS.with_borrow(|slot| {
        slot.as_ref()
            .and_then(|pass| pass.input().get(usize::try_from(index).ok()?))
            .map_or(256, |byte| u16::from(*byte))
    })
}

#[no_mangle]
pub extern "C" fn rook_workflow_write(byte: u8) -> u8 {
    callback(|pass| {
        pass.writable()?;
        if pass.command.len() == MAX_BYTES {
            return Err(WorkerError::Limit);
        }
        pass.command.push(byte);
        Ok(READY)
    })
}

#[no_mangle]
pub extern "C" fn rook_workflow_submit(op: u8) -> u8 {
    callback(|pass| pass.submit(op))
}

pub(crate) enum Outcome {
    Complete(Vec<u8>),
    Suspend(Replay, Effect),
}

pub(crate) fn invoke(
    replay: Replay,
    runner: unsafe extern "C" fn() -> u8,
) -> Result<Outcome, WorkerError> {
    PASS.with_borrow_mut(|slot| {
        if slot.is_some() {
            return Err(protocol("nested workflow invocation"));
        }
        *slot = Some(Pass {
            replay,
            cursor: 0,
            command: Vec::new(),
            read_message: None,
            pending: None,
            output: None,
            error: None,
        });
        Ok(())
    })?;
    let status = unsafe { runner() };
    let mut pass = PASS
        .take()
        .ok_or_else(|| protocol("missing workflow frame"))?;
    if let Some(error) = pass.error {
        return Err(error);
    }
    if !pass.command.is_empty() {
        return Err(protocol("unsubmitted command"));
    }
    match (status, pass.pending.take(), pass.output.take()) {
        (PENDING, Some(effect), None) => Ok(Outcome::Suspend(pass.replay, effect)),
        (READY, None, Some(output)) => Ok(Outcome::Complete(output)),
        (FAILED, None, None) => Err(WorkerError::Handler),
        _ => Err(protocol(
            "workflow return status disagrees with its last operation",
        )),
    }
}

pub(crate) async fn run_workflow<I: Serialize, O: DeserializeOwned>(
    runner: unsafe extern "C" fn() -> u8,
    name: &'static str,
    input: I,
) -> dbos::Result<O, WorkerError> {
    let input = serde_json::to_vec(&input).map_err(|_| WorkerError::InvalidInput)?;
    let mut replay = Replay::new(name, input)?;
    loop {
        match invoke(replay, runner)? {
            Outcome::Complete(output) => {
                return serde_json::from_slice(&output)
                    .map_err(|_| WorkerError::InvalidOutput.into());
            }
            Outcome::Suspend(past, effect) => {
                let message: Option<String> = match &effect {
                    Effect::Sleep(ms) => {
                        dbos::sleep::<WorkerError>(Duration::from_millis(*ms)).await?;
                        None
                    }
                    Effect::Batch { .. } | Effect::Child { .. } => {
                        return Err(protocol("this operation requires the durable worker").into())
                    }
                    Effect::Event(event) => {
                        dbos::set_event(&event.key, &event.value)
                            .await
                            .map_err(dbos::Error::lift)?;
                        None
                    }
                    Effect::Receive(receive) => dbos::recv(
                        Some(&receive.topic),
                        Duration::from_secs(receive.timeout_seconds),
                    )
                    .await
                    .map_err(dbos::Error::lift)?,
                };
                replay = past.resume(effect, message)?;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn replay() -> Replay {
        Replay {
            name: "rook.echo",
            input: b"42".to_vec(),
            bytes: 2,
            history: Vec::new(),
        }
    }

    fn event() -> u8 {
        for byte in br#"{"key":"ready","value":true}"# {
            let status = rook_workflow_write(*byte);
            if status != READY {
                return status;
            }
        }
        rook_workflow_submit(1)
    }

    #[test]
    fn suspension_must_be_returned() {
        unsafe extern "C" fn swallowed() -> u8 {
            let _ = event();
            READY
        }
        assert!(matches!(
            invoke(replay(), swallowed),
            Err(WorkerError::Protocol(_))
        ));
    }

    #[test]
    fn effect_after_suspension_fails_even_if_handler_returns_pending() {
        unsafe extern "C" fn continued() -> u8 {
            let _ = event();
            let _ = event();
            PENDING
        }
        assert!(matches!(
            invoke(replay(), continued),
            Err(WorkerError::Protocol(_))
        ));
    }

    #[test]
    fn replay_rejects_changed_effect_arguments() {
        unsafe extern "C" fn run() -> u8 {
            event()
        }
        let mut past = replay();
        past.history.push(Checkpoint {
            effect: Effect::Event(Event {
                key: "ready".to_owned(),
                value: Value::Bool(false),
            }),
            message: None,
        });
        assert!(matches!(invoke(past, run), Err(WorkerError::Protocol(_))));
    }

    #[test]
    fn completion_cannot_skip_checkpoints() {
        unsafe extern "C" fn run() -> u8 {
            let _ = rook_workflow_write(b'0');
            rook_workflow_submit(3)
        }
        let mut past = replay();
        past.history.push(Checkpoint {
            effect: Effect::Event(Event {
                key: "ready".to_owned(),
                value: Value::Bool(true),
            }),
            message: None,
        });
        assert!(matches!(invoke(past, run), Err(WorkerError::Protocol(_))));
    }

    unsafe extern "C" {
        fn rook_workflow_run() -> u8;
    }

    #[test]
    fn rejects_invalid_batches_before_dispatch() {
        for (width, count, attempts) in [
            (0, 1, 1),
            (33, 1, 1),
            (1, 129, 1),
            (1, 0, 1),
            (1, 1, 21),
            (1, 1, 0),
        ] {
            let mut pass = Pass {
                replay: replay(),
                cursor: 0,
                command: serde_json::to_vec(&serde_json::json!({
                    "name":"test", "width":width, "args":vec!["x";count], "attempts":attempts
                }))
                .unwrap(),
                read_message: None,
                pending: None,
                output: None,
                error: None,
            };
            assert!(matches!(pass.submit(4), Err(WorkerError::Limit)));
        }
    }

    #[test]
    fn linked_worker_rejects_an_unknown_workflow() {
        let mut past = replay();
        past.name = "not.registered";
        assert!(matches!(
            invoke(past, rook_workflow_run),
            Err(WorkerError::Handler)
        ));
    }
}
