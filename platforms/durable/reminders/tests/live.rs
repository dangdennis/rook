//! The reminders example against a real engine: a worker killed after the
//! first step resumes with the second, and each step's job runs once.
//! Needs DBOS's PostgreSQL or a Temporal server, so `tests/live.sh` runs it:
//!
//!     ROOK_ENGINE=dbos|temporal cargo test -p rook-reminders --test live -- --ignored
#[path = "../../tests/common/mod.rs"]
mod common;

use common::Worker;
use rusqlite::Connection;
use std::time::Duration;

#[test]
#[ignore = "needs a DBOS database or Temporal server; tests/live.sh runs it"]
fn reminder_recovery() {
    let engine = common::engine();
    let run = format!("reminder-{}", common::random_hex());
    let temp = common::Scratch::new(&std::env::temp_dir());
    let path = temp.0.join("reminders.db");
    let db = Connection::open(&path).unwrap();
    db.pragma_update(None, "journal_mode", "WAL").unwrap();
    db.execute_batch(include_str!("../schema.sql")).unwrap();
    db.execute(
        "INSERT INTO durable_runs(run,engine) VALUES(?,?)",
        [&run, &engine],
    )
    .unwrap();
    let mut worker = Worker::start(
        env!("CARGO_BIN_EXE_rook-reminders"),
        &engine,
        &path,
        &[("ROOK_EXECUTOR_ID", "reminder-test")],
    );
    for (index, stage) in ["prepare", "notify"].into_iter().enumerate() {
        let key: String = worker.wait_for(
            &db,
            "SELECT id FROM rook_jobs WHERE input=? AND stage=? AND state='pending'",
            [&run, stage],
            Duration::from_secs(60),
        );
        assert_eq!(key, format!("durable/{run}/{index}/0"));
        db.execute_batch("BEGIN IMMEDIATE").unwrap();
        db.execute("UPDATE rook_jobs SET state='complete' WHERE id=?", [&key])
            .unwrap();
        assert_eq!(
            db.execute(
                "UPDATE durable_steps SET result='true' WHERE id=? AND result IS NULL",
                [&key]
            )
            .unwrap(),
            1
        );
        db.execute_batch("COMMIT").unwrap();
        if index == 0 {
            worker.restart();
        }
    }
    let _: String = worker.wait_for(
        &db,
        "SELECT run FROM durable_runs WHERE run=? AND state='completed'",
        [&run],
        Duration::from_secs(60),
    );
    let count = |sql: &str| -> i64 { db.query_row(sql, [], |r| r.get(0)).unwrap() };
    assert_eq!(count("SELECT count(*) FROM rook_jobs"), 2);
    assert_eq!(
        count("SELECT count(*) FROM durable_steps WHERE result='true'"),
        2
    );
    println!("{engine} reminder recovery passed");
}
