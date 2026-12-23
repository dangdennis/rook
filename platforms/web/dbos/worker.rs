use dbos::{Config, QueueConflict, QueueOptions, DBOS};
#[path = "rook_dbos_worker/jobs.rs"]
mod jobs;
#[path = "rook_dbos_worker/replay.rs"]
mod replay;
use replay::run_workflow;

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mode = std::env::args().nth(1).ok_or("expected init or run")?;
    if mode != "init" && mode != "run" {
        return Err("expected init or run".into());
    }
    let runtime = DBOS::new(Config {
        app_version: std::env::var(dbos::APP_VERSION_ENV)
            .ok()
            .or_else(|| Some("rook-v1".to_owned())),
        executor_id: std::env::var(dbos::EXECUTOR_ID_ENV)
            .ok()
            .or_else(|| Some("rook-test-worker".to_owned())),
        ..Config::new(
            jobs::APPLICATION,
            std::env::var("DBOS_SYSTEM_DATABASE_URL")?,
        )
    });
    jobs::register(&runtime)?;
    runtime.launch().await?;
    for &queue in jobs::QUEUES {
        runtime
            .register_queue(
                queue,
                QueueOptions::default(),
                QueueConflict::UpdateIfLatestVersion,
            )
            .await?;
    }
    if mode == "run" {
        #[cfg(unix)]
        {
            let mut termination =
                tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())?;
            termination.recv().await;
        }
        #[cfg(not(unix))]
        tokio::signal::ctrl_c().await?;
    }
    runtime.shutdown().await;
    Ok(())
}

#[test]
fn linked_echo_preserves_payloads_and_timeout() {
    unsafe extern "C" {
        fn rook_workflow_run() -> u8;
    }
    use replay::{invoke, Effect, Event, Outcome, Receive, Replay};
    for ack in [Some("snow 雪 \"quoted\"\n"), Some(""), None] {
        let past = Replay::new("rook.echo", u64::MAX.to_string().into_bytes()).unwrap();
        let Ok(Outcome::Suspend(past, effect)) = invoke(past, rook_workflow_run) else {
            panic!("expected event")
        };
        assert_eq!(
            effect,
            Effect::Event(Event {
                key: "ready".into(),
                value: serde_json::Value::Bool(true)
            })
        );
        let past = past.resume(effect, None).unwrap();
        let Ok(Outcome::Suspend(past, effect)) = invoke(past, rook_workflow_run) else {
            panic!("expected receive")
        };
        assert_eq!(
            effect,
            Effect::Receive(Receive {
                topic: "ack".into(),
                timeout_seconds: 90
            })
        );
        let past = past.resume(effect, ack.map(str::to_owned)).unwrap();
        let Ok(Outcome::Complete(output)) = invoke(past, rook_workflow_run) else {
            panic!("expected completion")
        };
        let result: (u64, Option<String>) = serde_json::from_slice(&output).unwrap();
        assert_eq!(result, (u64::MAX, ack.map(str::to_owned)));
    }
}
