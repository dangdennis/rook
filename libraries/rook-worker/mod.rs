mod catalog;
mod postgres;
#[path = "../../platforms/web/dbos/replay.rs"]
#[allow(dead_code)]
mod replay;
mod retry;
mod temporal;

use crate::APP;
use anyhow::{ensure, Result};
use catalog::{Engine, Status};
use replay::{Effect, Outcome, Replay};
use retry::AttemptLimit;
use serde::{Deserialize, Serialize};
use std::{path::PathBuf, sync::OnceLock, time::Duration};

static PATH: OnceLock<PathBuf> = OnceLock::new();

pub struct Application {
    pub name: &'static str,
    pub workflow: &'static str,
    pub phase: &'static str,
    pub stages: &'static [&'static str],
    pub signal: Option<Signal>,
    pub cursor: Option<Cursor>,
    pub native: Option<Native>,
}

pub struct Signal {
    pub topic: &'static str,
    pub accept: fn(Option<&str>, &str) -> bool,
}

const SIGNAL: &str = match APP.signal {
    Some(channel) => channel.topic,
    None => "rook_unregistered",
};

type Cursor = fn(&str, Option<&[u8]>) -> Result<Option<Vec<u8>>>;

pub struct Native {
    pub name: &'static str,
    pub selection: fn(&rusqlite::Connection) -> Result<&'static str>,
    pub stage: fn(usize) -> &'static str,
    pub attempts: u32,
    pub next: fn(&str) -> Result<Option<Duration>>,
}

impl Native {
    fn task(&self, run: &str, step: usize) -> Result<Task> {
        Task::new(
            run,
            Step::Direct(step),
            (self.stage)(step),
            serde_json::to_string(run)?,
            self.attempts,
        )
    }

    fn advance(&self, task: &Task, receipt: Receipt) -> Result<Option<Duration>> {
        (self.next)(&task.check(receipt)?)
    }
}

const PHASE: &str = APP.phase;
const NAME: &str = APP.workflow;
const DIRECT: &str = match APP.native {
    Some(native) => native.name,
    None => "rook.unregistered.v1",
};

fn native() -> Result<Native> {
    APP.native
        .ok_or_else(|| anyhow::anyhow!("native workflow not configured"))
}

unsafe extern "C" {
    fn rook_workflow_run() -> u8;
}

enum Step {
    Portable(usize, usize),
    Direct(usize),
}

impl Step {
    fn id(&self, run: &str) -> String {
        match self {
            Self::Portable(step, item) => format!("durable/{run}/{step}/{item}"),
            Self::Direct(step) => format!("durable/{run}/direct/{step}"),
        }
    }
}

#[derive(Deserialize)]
struct StoredTask {
    run: String,
    id: String,
    stage: String,
    input: String,
    attempts: u32,
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
#[serde(try_from = "StoredTask")]
struct Task {
    run: String,
    id: String,
    stage: String,
    input: String,
    attempts: AttemptLimit,
}

impl TryFrom<StoredTask> for Task {
    type Error = anyhow::Error;

    fn try_from(raw: StoredTask) -> Result<Self> {
        let (prefix, index) = raw
            .id
            .rsplit_once('/')
            .ok_or_else(|| anyhow::anyhow!("invalid task id"))?;
        let (_, step) = prefix
            .rsplit_once('/')
            .ok_or_else(|| anyhow::anyhow!("invalid task id"))?;
        let index = index.parse()?;
        let position = match step {
            "direct" => Step::Direct(index),
            _ => Step::Portable(step.parse()?, index),
        };
        let task = Self::new(&raw.run, position, &raw.stage, raw.input, raw.attempts)?;
        ensure!(task.id == raw.id, "invalid task id");
        Ok(task)
    }
}

#[derive(Debug, Serialize, Deserialize)]
struct Receipt {
    task: Task,
    output: String,
}

impl Task {
    fn new(run: &str, step: Step, stage: &str, input: String, attempts: u32) -> Result<Self> {
        ensure!(APP.stages.contains(&stage), "unexpected phase");
        ensure!(
            serde_json::from_str::<String>(&input)? == run,
            "run mismatch"
        );
        let id = step.id(run);
        ensure!(!run.is_empty() && id.len() <= 256, "invalid job id");
        Ok(Self {
            run: run.into(),
            id,
            stage: stage.into(),
            input,
            attempts: AttemptLimit::new(attempts)?,
        })
    }

    fn check(&self, receipt: Receipt) -> Result<String> {
        ensure!(receipt.task == *self, "incompatible activity replay");
        Ok(receipt.output)
    }
}

struct Execution {
    run: String,
    frame: Replay,
    step: usize,
}
impl Execution {
    fn new(run: String) -> Result<Self> {
        let input = match APP.cursor {
            Some(cursor) => {
                cursor(&run, None)?.ok_or_else(|| anyhow::anyhow!("missing initial input"))?
            }
            None => serde_json::to_vec(&run)?,
        };
        let frame = Replay::new(NAME, input)?;
        Ok(Self {
            run,
            frame,
            step: 0,
        })
    }
    fn next(mut self) -> Result<Option<(Self, Effect)>> {
        for _ in 0..2 {
            match replay::invoke(self.frame, rook_workflow_run)? {
                Outcome::Complete(raw) => {
                    let Some(cursor) = APP.cursor else {
                        return Ok(None);
                    };
                    let Some(input) = cursor(&self.run, Some(&raw))? else {
                        return Ok(None);
                    };
                    self.frame = Replay::new(NAME, input)?;
                }
                Outcome::Suspend(frame, e) => return Ok(Some((Self { frame, ..self }, e))),
            }
        }
        anyhow::bail!("workflow returned a cursor without making progress")
    }
    fn resume(self, effect: Effect, answer: Option<String>) -> Result<Self> {
        Ok(Self {
            frame: self.frame.resume(effect, answer)?,
            step: self.step + 1,
            ..self
        })
    }
    fn task(&self, index: usize, name: &str, arg: &str, attempts: u32) -> Result<Task> {
        Task::new(
            &self.run,
            Step::Portable(self.step, index),
            name,
            arg.into(),
            attempts,
        )
    }
}

pub async fn serve() -> Result<()> {
    let args: Vec<_> = std::env::args().collect();
    ensure!(args.len() == 3, "usage: {} dbos|temporal CATALOG", args[0]);
    ensure!(
        !APP.stages.is_empty() && APP.stages.iter().all(|s| !s.is_empty() && s.len() <= 128),
        "invalid activity stages"
    );
    ensure!(
        NAME != PHASE && NAME != DIRECT && PHASE != DIRECT,
        "duplicate workflow name"
    );
    ensure!(
        APP.signal.is_none() || !SIGNAL.is_empty(),
        "empty signal topic"
    );
    PATH.set(std::fs::canonicalize(&args[2])?)
        .map_err(|_| anyhow::anyhow!("one worker per process"))?;
    match args[1].as_str() {
        "dbos" => postgres::serve().await,
        "temporal" => temporal::serve().await,
        _ => anyhow::bail!("unknown workflow engine"),
    }
}

#[cfg(test)]
pub(crate) mod testing {
    use super::*;
    pub(crate) fn drive(
        run: &str,
        mut respond: impl FnMut(&Effect) -> Result<Option<String>>,
    ) -> Result<()> {
        let mut execution = Execution::new(run.into())?;
        while let Some((past, effect)) = execution.next()? {
            let answer = respond(&effect)?;
            execution = past.resume(effect, answer)?;
        }
        Ok(())
    }
    pub(crate) use super::replay::Effect as Command;
}

#[cfg(test)]
mod tests {
    use super::*;

    fn stored() -> serde_json::Value {
        serde_json::json!({
            "run": "team/a",
            "id": "durable/team/a/3/2",
            "stage": APP.stages[0],
            "input": r#""team/a""#,
            "attempts": 5
        })
    }

    #[test]
    fn task_wire_format_survives_replay() -> Result<()> {
        let task = Task::new(
            "team/a",
            Step::Portable(3, 2),
            APP.stages[0],
            r#""team/a""#.into(),
            5,
        )?;
        assert_eq!(serde_json::to_value(&task)?, stored());
        assert_eq!(serde_json::from_value::<Task>(stored())?, task);
        if let Some(native) = APP.native {
            let direct = native.task("team/a", 3)?;
            assert_eq!(direct.id, "durable/team/a/direct/3");
            assert_eq!(
                serde_json::from_value::<Task>(serde_json::to_value(&direct)?)?,
                direct
            );
            let wrong = Receipt {
                task,
                output: r#"{"action":"done","delay":0}"#.into(),
            };
            assert!(native.advance(&direct, wrong).is_err());
        }
        Ok(())
    }

    #[test]
    fn malformed_provider_tasks_fail_before_dispatch() {
        for (field, value) in [
            ("stage", serde_json::json!("unknown")),
            ("input", serde_json::json!(r#""other""#)),
            ("id", serde_json::json!("durable/other/3/2")),
            ("id", serde_json::json!("durable/team/a/03/2")),
            ("id", serde_json::json!("invalid")),
            ("attempts", serde_json::json!(0)),
            ("attempts", serde_json::json!(21)),
        ] {
            let mut raw = stored();
            raw[field] = value;
            assert!(serde_json::from_value::<Task>(raw).is_err(), "{field}");
        }
    }

    #[test]
    fn receipt_must_match_the_entire_task() -> Result<()> {
        let task: Task = serde_json::from_value(stored())?;
        let mut other = stored();
        other["attempts"] = serde_json::json!(1);
        let receipt = Receipt {
            task: serde_json::from_value(other)?,
            output: String::new(),
        };
        assert!(task.check(receipt).is_err());
        Ok(())
    }
}
