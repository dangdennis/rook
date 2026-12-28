# DBOS workflows

Use DBOS when you want to queue a workflow in PostgreSQL, run it in a separate worker and resume it after a crash. If the work can stay in your app process, start with [Rook jobs](durability.md).

## Enqueue a workflow

Point a PostgreSQL pool at a running DBOS system database before you enqueue anything. Use the connection settings in the [SQL guide](sql.md) and verified TLS for a remote database. To see the job actually run, start a registered worker on the same queue. To run both from this checkout, jump to [Verify recovery](#verify-recovery), which starts its own throwaway database.

You can submit and signal work directly through that pool:

```roc
pg = Postgres.open(Duration.seconds(5))?
id = Dbos.enqueue!(pg, {
    name: "roc_increment", queue: "jobs", id: workflow_id,
    application: Named("rook-test"), args: [7],
})?
Dbos.send!(pg, { workflow_id: id, id: message_id, topic: "ack", payload: "received" })?
```

The client calls DBOS's own PostgreSQL functions, with every value bound. `args` is a list of JSON-encodable Roc values and `payload` is one, and the client does the encoding, so a malformed argument list can't sneak through. `application: Default` lets DBOS pick the application version.

Use `Dbos.enqueue_and_send!` to enqueue a workflow and send a message in one round trip. Use `Dbos.enqueue_statement(work)?` when the enqueue needs to commit with your own write in a transaction on that same database. Reuse workflow and message IDs when you retry.

## Use the native Rust SDK

Use `pf.Dbos` to run a worker through the official DBOS Rust SDK. The integration pins SDK 0.6.0, a pre-production release. Pick it with `zig build web/native-dbos`, or `zig build repo -- web-prepare --dbos ../rook-native`, as the [platform guide](../../platforms/web/README.md) explains. Apps that don't choose it don't carry its dependencies.

```roc
import Jobs
import pf.Dbos

id = Jobs.echo!(request_id, 7.U64)?
Dbos.send!({ workflow_id: id, id: acknowledgement_id, topic: "ack" }, "received")?
state = Dbos.status!(id)?
```

The example keeps its wire format in `examples/dbos-sdk/workflows.toml`:

```toml
application = "rook"

[workflow.echo]
name = "rook.echo"
queue = "jobs"
input = "U64"
```

Then run `zig build rook/dbos-codegen -- examples/dbos-sdk/workflows.toml` from the repository root (add `--check` in CI). You get `Jobs.roc` for the client, `worker/Registered.roc` for your handlers and `jobs.rs` for the SDK, so both sides always agree on the shape. Register handlers with `workflows = Registered.workflows({ echo!: echo! })`.

A scalar input travels as one argument. For several fields, declare a record, such as `input = { chapter_id = "U64", size = "U32" }`, and both client and worker compile against it. Whatever you change, jobs already in the queue still have to decode.

Set `DBOS_SYSTEM_DATABASE_URL` for the client, with verified TLS for a remote database. It opens one shared pool on first use.

`Busy` means the pool was full; `TimedOut` means the deadline passed. For `OutcomeUnknown`, the write might have reached the database. If you retry a submission or signal, use the same workflow or message ID for that operation.

## Write a linear Roc worker

The web app enqueues the job and moves on; a separate Linux worker picks it up and runs your Roc handler.

```roc
echo! : U64 => Try((U64, Try(Str, [Null])), Workflow.Error)
echo! = |value| {
    Workflow.set_event!("ready", Bool.True)?
    ack = match Workflow.receive!("ack", 90)? {
        Received(message) => Ok(message)
        TimedOut => Err(Null)
    }
    Ok((value, ack))
}
```

Each durable call is a checkpoint. Reaching a new one hands control to the host, which awaits the SDK. When the answer comes back, the host runs your handler again from the top and replays the results it already has. DBOS keeps the checkpoints, so a restart picks up where you left off, and a waiting workflow holds no Roc stack at all.

That replay is why the code before a wait should be small and deterministic: it may run more than once. Keep the order of durable calls compatible with work already in flight. A receive that times out is different from a message that happens to be empty. Each run allows up to 256 durable calls and 1 MiB of history, and very long workflows spend more and more time replaying.

In the worktree prepared with `--dbos`, run `zig build rook/dbos-worker` from its root, or `zig build rook/dbos-worker-test` to include the protocol tests. The example uses a fixed executor identity for its crash tests; give each worker you deploy its own.

## Run a Roc step

The worker in `examples/dbos/worker` lets DBOS handle polling and recovery, and calls the Roc counter over HTTP with a stable operation key built from the workflow and step IDs. A crash between the response and DBOS's checkpoint can deliver the same request twice, which is exactly what the [durable step](durability.md) on the Roc side is for.

## Verify recovery

Run the crash recovery test from the repository root:

```sh
zig build rook/test-dbos
```

This builds the worker, starts a throwaway PostgreSQL cluster, enqueues and signals a workflow, then kills the worker right after Roc commits and starts it again. It passes when the request arrived twice, was checkpointed once, and the counter reads seven.
