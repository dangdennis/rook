# Temporal workflows

A Temporal workflow can wait for something that happens outside your app. This example starts an approval workflow from Roc, signals it when someone approves, then records the result in an activity.

## Start and signal an approval

Use the Rook worker with a self-hosted Temporal server and workflows whose histories fit on one page. It doesn't support Temporal Cloud sign-in, sticky queues, paginated replay or SDK versioning. Before starting, choose a namespace and queue, point the client at the HTTP gateway, and point the worker at the Temporal gRPC endpoint.

```roc
run_id = Temporal.start!(io, client, {
    workflow_id: id,
    workflow_type: "AwaitApproval",
    queue,
    request_id: start_id,
    input: [{ document_id: id }],
})?
args : List(Str)
args = []
Temporal.signal!(io, client, {
    workflow_id: id,
    signal_name: "approve",
    request_id: signal_id,
    input: args,
})?
execution = Temporal.describe!(io, client, id)?
```

Give each start or signal a stable request ID, and an ambiguous timeout becomes something you can simply try again. Use a fresh ID for each distinct operation.

Configure the HTTP gateway URL and namespace at start-up. The client sends through the rook `Io` you supply, so you choose the HTTP client and its limits; the example allows 5 seconds and 1 MiB. Match on `execution.status` for `Running`, `Completed`, `Failed` and friends, and `Other(Str)` catches anything a newer server adds.

## Run the worker

Pass a pure function to `TemporalWorker.run_once!(config, decide)`:

```roc
decide : Str, Workflow -> Try(Workflow, Workflow.Error)
decide = |name, flow| match name {
    "AwaitApproval" =>
        flow.signal("approve")?.activity({ id: "receipt", name: "RecordApproval" })
    _ => Err(UnknownWorkflow)
}
```

On each task, the worker replays the history from the start. A signal that hasn't arrived makes the workflow wait; a new activity gets scheduled; a finished one lets the function carry on. Each signal satisfies one wait, and extras stay buffered until they're needed. End a workflow on purpose with `flow.fail(reason)`.

Activity IDs, names and their order must match what's already in flight. If a new handler disagrees with a recorded history, the worker reports a mismatch rather than finishing the run the wrong way. Activities do the I/O; use the run ID and activity ID to deduplicate anything they write outside.

Pass `{ namespace, queue }` to each worker call. The host opens one gRPC channel on first use and shares it across polls. Point it at your server with `ROOK_TEMPORAL_ENDPOINT` (for example `https://temporal:7233`), and add `ROOK_TEMPORAL_CA_FILE` for a private CA whose certificate covers that host. Without them, the worker talks to `http://127.0.0.1:7233`. Both the web host and the durable worker require HTTPS for remote origins. Plain HTTP is limited to loopback, and localhost is pinned to 127.0.0.1. A custom CA or a durable worker API key (`TEMPORAL_API_KEY`) always requires HTTPS. The client's HTTP gateway is configured separately, with `TEMPORAL_HTTP`.

## Run the integration

Build the worker host with the prerequisites in the [platform build guide](../../platforms/web/README.md):

```sh
zig build web/native-temporal
```

That stages the platform and runs two suites: one against a local Temporal dev server, and one with Temporal and the approval worker in separate Docker containers. The integration checks that approval resumes the waiting workflow and that its activity runs.
