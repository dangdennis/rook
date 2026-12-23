//! Helpers shared by the durable workers' integration tests.
#![allow(dead_code)]

use rusqlite::{types::FromSql, Connection, Params};
use std::hash::{BuildHasher, RandomState};
use std::path::{Path, PathBuf};
use std::process::{Child, Command};
use std::time::{Duration, Instant};

/// The Rook checkout, from a package `depth` directories below it.
pub fn repo(depth: usize) -> PathBuf {
    let mut root = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    for _ in 0..depth {
        root.pop();
    }
    root
}

/// The engine under test, from ROOK_ENGINE: `dbos` or `temporal`.
pub fn engine() -> String {
    let engine = std::env::var("ROOK_ENGINE").expect("set ROOK_ENGINE to dbos or temporal");
    assert!(
        engine == "dbos" || engine == "temporal",
        "ROOK_ENGINE={engine}"
    );
    engine
}

/// 16 random hex digits.
pub fn random_hex() -> String {
    format!("{:016x}", RandomState::new().hash_one(Instant::now()))
}

/// A directory removed with its contents when dropped.
pub struct Scratch(pub PathBuf);

impl Scratch {
    pub fn new(parent: &Path) -> Scratch {
        let path = parent.join(format!(".scratch-{}", random_hex()));
        std::fs::create_dir_all(&path).unwrap();
        Scratch(path)
    }
}

impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

/// Each `CREATE TABLE` string literal in the Roc `files` whose line starts with one of `prefixes`.
pub fn create_tables(db: &Connection, files: &[PathBuf], prefixes: &[&str]) {
    for file in files {
        let text = std::fs::read_to_string(file).unwrap();
        for line in text.lines().map(str::trim) {
            if prefixes.iter().any(|p| line.starts_with(p)) {
                let sql: String = serde_json::from_str(line.trim_end_matches(',')).unwrap();
                db.execute(&sql, []).unwrap();
            }
        }
    }
}

/// A worker process, killed when dropped.
pub struct Worker {
    pub child: Child,
    command: Vec<String>,
    env: Vec<(String, String)>,
}

impl Worker {
    pub fn start(binary: &str, engine: &str, db: &Path, env: &[(&str, &str)]) -> Worker {
        let command = vec![
            binary.to_string(),
            engine.to_string(),
            db.display().to_string(),
        ];
        let env: Vec<(String, String)> = env
            .iter()
            .map(|(k, v)| (k.to_string(), v.to_string()))
            .collect();
        let child = spawn(&command, &env);
        Worker {
            child,
            command,
            env,
        }
    }

    /// Kill the worker and start a fresh one on the same database.
    pub fn restart(&mut self) {
        self.stop();
        self.child = spawn(&self.command, &self.env);
    }

    pub fn stop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }

    pub fn assert_running(&mut self) {
        if let Some(status) = self.child.try_wait().unwrap() {
            panic!("worker exited: {status}");
        }
    }

    pub fn pid(&self) -> u32 {
        self.child.id()
    }

    /// The first column of `sql`'s first row, polling until there is one.
    pub fn wait_for<T: FromSql>(
        &mut self,
        db: &Connection,
        sql: &str,
        params: impl Params + Clone,
        timeout: Duration,
    ) -> T {
        let deadline = Instant::now() + timeout;
        while Instant::now() < deadline {
            self.assert_running();
            let mut statement = db.prepare(sql).unwrap();
            let mut rows = statement.query(params.clone()).unwrap();
            if let Some(row) = rows.next().unwrap() {
                return row.get(0).unwrap();
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        panic!("timed out waiting for {sql}: {}", dump(db));
    }
}

impl Drop for Worker {
    fn drop(&mut self) {
        self.stop();
    }
}

fn spawn(command: &[String], env: &[(String, String)]) -> Child {
    Command::new(&command[0])
        .args(&command[1..])
        .envs(env.iter().map(|(k, v)| (k, v)))
        .spawn()
        .unwrap_or_else(|e| panic!("cannot start {}: {e}", command[0]))
}

/// The durable tables, for a failure message.
fn dump(db: &Connection) -> String {
    let mut out = String::new();
    for table in ["durable_runs", "durable_steps"] {
        let Ok(mut statement) = db.prepare(&format!("SELECT * FROM {table}")) else {
            continue;
        };
        let columns = statement.column_count();
        let rows = statement
            .query_map([], |row| {
                Ok((0..columns)
                    .map(|i| format!("{:?}", row.get_ref(i).unwrap()))
                    .collect::<Vec<_>>()
                    .join(", "))
            })
            .unwrap();
        for row in rows {
            out.push_str(&format!("\n{table}: {}", row.unwrap()));
        }
    }
    out
}
