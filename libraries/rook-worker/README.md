# Rook durable worker

Use [SQLite Jobs](../rook-jobs/README.md) alone for a local queue. Add this
worker when DBOS or Temporal should own the workflow history, waits and
child workflows. The application still owns its SQLite database and runs
the activity jobs. The worker does not send notifications or scrape pages.

## Start with a second application

[Reminders](../../platforms/durable/reminders) links a small
[Roc workflow](../../platforms/durable/reminders/workflow/main.roc). It
prepares a reminder and asks a child workflow to notify the recipient.
The [live test](../../platforms/durable/reminders/tests/live.rs) supplies the
two activity receipts in a disposable database. No notification leaves the
test process.

Build only this application from the repository root after `zig build setup`
with the [worker prerequisites](../../platforms/durable/README.md).

```sh
cd platforms/durable
cargo build --locked -p rook-reminders
cargo test --locked -p rook-reminders
```

The linked Roc program exports one entrypoint per executable. Each
Cargo package that links a workflow uses the same Rust source module and
build helper, with its own archive in Cargo's output directory. Temporal
resolves names at compile time, so each app gets its own workflow names.

The reminders worker registers the following configuration.

```rust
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
```

For a new package in this workspace, start with the reminders manifest,
build script and entrypoint. Adjust relative paths for the package location.
Set the app name, versioned workflow and phase names and allowed stages.
Match the workflow name in `Workflow.define`. Keep the source module named
`worker` and the registration constant named `APP`. Use
`worker::link` in the build script with the repository root relative to the
manifest and the workflow directory relative to that root.

## Data contract

Use a dedicated catalog per application and an isolated provider database
or namespace. A worker polls one engine and one catalog per process.
Rows are partitioned by engine only. Pointing different applications at
the same catalog can route a run to the wrong workflow.

1. Install the Jobs schema and the two durable tables shown in the
   [fixture](../../platforms/durable/reminders/schema.sql). Run the
   application's job handler against the same local SQLite file.
2. In one transaction, persist the request and insert its unique run ID
   and engine (`dbos` or `temporal`) into `durable_runs`. Never reuse an
   ID. The worker starts the provider workflow with a stable ID.
3. By default, Roc receives the run ID as a string. Each activity takes
   that same ID. Load business data in the local job. The relay verifies
   the stage, run and engine before creating the job and receipt together.
4. Commit the local effect, job completion and JSON result in
   `durable_steps.result` under the job ID in one transaction. A SQL NULL
   means pending. A JSON Boolean true is the text `true`. Keep receipts
   available for replay even after job pruning. External effects need an
   idempotency key derived from the job ID.
5. A successful workflow marks the run completed. The default driver
   discards the Roc return value. Signal a failure with `Err(Failed)`
   and persist any business output in the application's own tables.

## Add capabilities as needed

- **Signals.** Configure a single topic for the SQLite outbox. Temporal
  uses the application's acceptance predicate for the buffered message.
  DBOS uses its native receive queue. This is a last-value outbox with a
  deduplication key per run and value. It cannot count repeated events.
- **Replay windows.** Supply a cursor to encode the initial input and
  decide whether a completed frame starts another one. Advancing a frame
  retains the operation index. Keep the cursor deterministic. This bounds
  local replay work, while provider history continues to grow.
- **Native execution.** An application
  supplies an optional native workflow name, a trusted SQL expression
  selecting direct runs, a stage selector, an attempt count and a result interpreter. Rook derives
  the task ID and input from the run and step, validates the delivery budget
  and matches each receipt to its task before passing the output to the app. The
  SDK adapters perform the steps and timers without entering Roc replay.
  Select the provider and native mode once per run. Keep the database,
  operation IDs and registered names stable across restarts.
- **Full SDK access.** For a workflow outside the relay contract, use a
  separate SDK registration with its own versioned names and queue.

## Activity attempts

Set the total number of deliveries, including the first, on the
[Roc activity](../../platforms/web/dbos/linear/Activity.roc).

```roc
prepare = Activity.define("prepare", { attempts: 3 })
```

The worker validates 1–20 attempts when creating or restoring a task.
[DBOS](postgres.rs) starts with a one-second retry interval.
[Temporal](temporal.rs) allows 70 seconds per attempt and requires a heartbeat
within six seconds. The worker sends one every two seconds.

Provider retries reuse the SQLite receipt and leave the local job's retry
budget unchanged. Use a stable idempotency key for external writes.

## Verify recovery

Run the [durable suite](../../platforms/durable/README.md) to exercise both
apps against disposable PostgreSQL and Temporal servers. The reminders
test stops a worker after the first receipt commits, restarts it with the
same identity and checks for exactly two jobs and two completed receipts.
This tests database recovery. It cannot establish exactly-once delivery
to an external notification service.
