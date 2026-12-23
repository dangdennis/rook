pub const APPLICATION: &str = "rook";
pub const QUEUES: &[&str] = &["jobs"];

extern "C" {
    fn rook_workflow_run() -> u8;
}

pub fn register(runtime: &dbos::DBOS) -> Result<(), dbos::Error> {
    runtime.register_workflow_with(
        "rook.echo",
        dbos::WorkflowOptions {
            serialization: dbos::SerializationFormat::Portable,
            ..Default::default()
        },
        |input: u64| {
            crate::run_workflow::<u64, serde_json::Value>(rook_workflow_run, "rook.echo", input)
        },
    )?;
    Ok(())
}
