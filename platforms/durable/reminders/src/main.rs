#[path = "../../../../libraries/rook-worker/mod.rs"]
mod worker;
const APP: worker::Application = worker::Application {
    name: "reminders",
    workflow: "reminders.send.v1",
    phase: "reminders.notify.v1",
    stages: &["prepare", "notify"],
    signal: None,
    cursor: None,
    native: None,
};
#[tokio::main]
async fn main() -> anyhow::Result<()> {
    worker::serve().await
}

#[test]
fn reminder_uses_two_stages() -> anyhow::Result<()> {
    use worker::testing::{drive, Command};
    let mut stages = Vec::new();
    drive("reminder-1", |command| match command {
        Command::Batch { name, .. } => {
            stages.push(name.clone());
            Ok(Some(r#"["true"]"#.into()))
        }
        Command::Child { name, .. } => {
            stages.push(name.clone());
            Ok(Some("true".into()))
        }
        _ => anyhow::bail!("unexpected reminder command"),
    })?;
    assert_eq!(stages, ["prepare", "notify"]);
    Ok(())
}
