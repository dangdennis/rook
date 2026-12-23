#[path = "../../../libraries/rook-worker/build.rs"]
mod worker;
fn main() {
    worker::link("../../..", "platforms/durable/reminders/workflow");
}
