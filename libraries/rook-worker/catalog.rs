use super::*;
use rusqlite::{params, Connection, OpenFlags, TransactionBehavior};

fn open() -> Result<Connection> {
    let db = Connection::open_with_flags(PATH.get().unwrap(), OpenFlags::SQLITE_OPEN_READ_WRITE)?;
    db.busy_timeout(Duration::from_secs(5))?;
    db.pragma_update(None, "foreign_keys", "ON")?;
    Ok(db)
}

#[derive(Clone, Copy)]
pub(super) enum Engine {
    Dbos,
    Temporal,
}

impl Engine {
    fn name(self) -> &'static str {
        match self {
            Self::Dbos => "dbos",
            Self::Temporal => "temporal",
        }
    }
}

pub(super) enum Status {
    Running,
    Completed,
    Failed,
}

fn receipt(db: &Connection, task: &Task, engine: Engine) -> Result<Option<String>> {
    Ok(db.query_row(
        "SELECT s.result FROM durable_steps s JOIN durable_runs r ON r.run=s.run
         WHERE s.id=? AND s.run=? AND s.stage=? AND r.engine=?",
        params![task.id, task.run, task.stage, engine.name()],
        |r| r.get(0),
    )?)
}

fn poll(task: &Task, engine: Engine) -> Result<Option<String>> {
    let mut db = open()?;
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let owner: String = tx.query_row(
        "SELECT engine FROM durable_runs WHERE run=?",
        [&task.run],
        |r| r.get(0),
    )?;
    ensure!(owner == engine.name(), "wrong engine");
    let inserted = tx.execute(
        "INSERT INTO durable_steps(id,run,stage,created,updated)
         VALUES(?1,?2,?3,unixepoch('subsec')*1000,unixepoch('subsec')*1000)
         ON CONFLICT(id) DO NOTHING",
        params![task.id, task.run, task.stage],
    )?;
    if inserted == 1 {
        tx.execute(
            "INSERT INTO rook_jobs(id,trace,stage,input,available,created,updated)
             VALUES(?1,lower(hex(randomblob(16))),?3,?2,unixepoch('subsec')*1000,
                    unixepoch('subsec')*1000,unixepoch('subsec')*1000)",
            params![task.id, task.run, task.stage],
        )?;
    }
    let value = receipt(&tx, task, engine)?;
    tx.commit()?;
    Ok(value)
}

pub async fn execute(task: Task, engine: Engine) -> Result<Receipt> {
    let copy = task.clone();
    let mut value = tokio::task::spawn_blocking(move || poll(&copy, engine)).await??;
    for tick in 0..=240 {
        if let Some(output) = value {
            return Ok(Receipt { task, output });
        }
        if tick == 240 {
            break;
        }
        tokio::time::sleep(Duration::from_millis(200)).await;
        let copy = task.clone();
        value = tokio::task::spawn_blocking(move || receipt(&open()?, &copy, engine)).await??;
    }
    anyhow::bail!("reader activity still pending")
}

pub struct Run {
    engine: Engine,
    pub id: String,
    pub direct: bool,
    state: String,
    signal: String,
    sent: String,
}

impl Run {
    pub fn workflow_id(&self) -> String {
        format!("{}/{}", if self.direct { DIRECT } else { NAME }, self.id)
    }

    pub fn needs_start(&self) -> bool {
        self.state == "pending"
    }

    pub fn pending_signal(&self) -> Result<Option<String>> {
        if self.direct || self.signal == self.sent {
            return Ok(None);
        }
        ensure!(APP.signal.is_some(), "unexpected signal");
        Ok(Some(self.signal.clone()))
    }
}

pub async fn relay(engine: Engine, sync: impl AsyncFn(&Run) -> Result<Status>) -> Result<()> {
    loop {
        for row in pending(engine).await? {
            let result = sync(&row).await;
            save(row, result).await?;
        }
        tokio::time::sleep(Duration::from_millis(500)).await;
    }
}

async fn pending(engine: Engine) -> Result<Vec<Run>> {
    tokio::task::spawn_blocking(move || -> Result<_> {
        let db = open()?;
        let direct = match APP.native {
            Some(native) => (native.selection)(&db)?,
            None => "0",
        };
        let mut stmt = db.prepare(&format!(
            "SELECT run,state,signal,sent,{direct} FROM durable_runs
             WHERE engine=? AND state IN ('pending','running')
             AND (state='pending' OR signal!=sent OR updated < unixepoch('subsec')*1000-3000)
             ORDER BY updated,run LIMIT 64"
        ))?;
        let rows = stmt.query_map([engine.name()], |r| {
            Ok(Run {
                engine,
                id: r.get(0)?,
                state: r.get(1)?,
                signal: r.get(2)?,
                sent: r.get(3)?,
                direct: r.get(4)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
    })
    .await?
}

async fn save(run: Run, result: Result<Status>) -> Result<()> {
    tokio::task::spawn_blocking(move || -> Result<()> {
        save_in(&open()?, &run, result)?;
        Ok(())
    })
    .await?
}

// Another sidecar can acknowledge a newer signal during provider I/O.
fn save_in(db: &Connection, run: &Run, result: Result<Status>) -> Result<usize> {
    let (state, sent, error) = match result {
        Ok(Status::Failed) => ("failed", &run.sent, "workflow failed"),
        Ok(Status::Running) => ("running", &run.signal, ""),
        Ok(Status::Completed) => ("completed", &run.signal, ""),
        Err(e) => {
            eprintln!("{}: {e:#}", run.id);
            (run.state.as_str(), &run.sent, "provider unavailable")
        }
    };
    Ok(db.execute(
        "UPDATE durable_runs SET state=?,sent=?,error=?,updated=unixepoch('subsec')*1000
         WHERE run=? AND engine=? AND state=? AND signal=? AND sent=?",
        params![
            state,
            sent,
            error,
            run.id,
            run.engine.name(),
            run.state,
            run.signal,
            run.sent
        ],
    )?)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn receipts_are_bound_to_engine_run_and_stage() -> Result<()> {
        let db = Connection::open_in_memory()?;
        db.execute_batch(
            "CREATE TABLE durable_steps(id TEXT,run TEXT,stage TEXT,result TEXT);
                          CREATE TABLE durable_runs(run TEXT,engine TEXT);
                          INSERT INTO durable_runs VALUES('a','dbos'),('b','dbos');",
        )?;
        let task = Task::new("a", Step::Portable(0, 0), APP.stages[0], r#""a""#.into(), 1)?;
        db.execute(
            "INSERT INTO durable_steps VALUES(?,'a',?,'true')",
            params![task.id, task.stage],
        )?;
        assert_eq!(receipt(&db, &task, Engine::Dbos)?.as_deref(), Some("true"));
        assert!(receipt(&db, &task, Engine::Temporal).is_err());
        db.execute("UPDATE durable_steps SET run='b'", [])?;
        assert!(receipt(&db, &task, Engine::Dbos).is_err());
        db.execute("UPDATE durable_steps SET run='a',stage='unknown'", [])?;
        assert!(receipt(&db, &task, Engine::Dbos).is_err());
        Ok(())
    }

    #[test]
    fn stale_responses_cannot_undo_cancellation_or_acknowledge_another_engine() -> Result<()> {
        let db = Connection::open_in_memory()?;
        db.execute_batch("CREATE TABLE durable_runs(run TEXT PRIMARY KEY,engine TEXT,state TEXT,signal TEXT,sent TEXT,error TEXT,updated INTEGER);")?;
        for (engine, other) in [
            (Engine::Dbos, Engine::Temporal),
            (Engine::Temporal, Engine::Dbos),
        ] {
            db.execute(
                "INSERT INTO durable_runs VALUES (?1,?1,'running','approved','','',0)",
                [engine.name()],
            )?;
            let snapshot = |signal: &str| Run {
                id: engine.name().into(),
                engine,
                direct: false,
                state: "running".into(),
                signal: signal.into(),
                sent: String::new(),
            };
            let stale = snapshot("approved");
            db.execute(
                "UPDATE durable_runs SET signal='cancelled' WHERE run=?",
                [engine.name()],
            )?;
            assert_eq!(save_in(&db, &stale, Ok(Status::Completed))?, 0);
            let current = snapshot("cancelled");
            let wrong = Run {
                engine: other,
                ..snapshot("cancelled")
            };
            assert_eq!(save_in(&db, &wrong, Ok(Status::Running))?, 0);
            assert_eq!(save_in(&db, &current, Ok(Status::Running))?, 1);
            assert_eq!(
                save_in(&db, &current, Err(anyhow::anyhow!("late failure")))?,
                0
            );
            assert_eq!(save_in(&db, &stale, Ok(Status::Running))?, 0);
            let ack: String = db.query_row(
                "SELECT sent || error FROM durable_runs WHERE run=?",
                [engine.name()],
                |r| r.get(0),
            )?;
            assert_eq!(ack, "cancelled");
        }
        Ok(())
    }
}
