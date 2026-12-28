# A durable order in Rook

One Roc binary serves HTTP and works its own jobs on SQLite with [rook-jobs](../../libraries/rook-jobs/README.md). The example owns its migration history; use a database of its own.

From the Rook root, run `zig build tools rook/setup`, then:

```sh
zig-out/bin/rook-helper build examples/order-workflow/main.roc /tmp/orders
export ROOK_DB="$PWD/orders.sqlite"
export ROOK_WRITE_TOKEN="$(openssl rand -hex 32)"
/tmp/orders                         # loopback port 8000
```

POST to `/orders/first` with `Authorization: Bearer <token>`. GET the same URL for the server-rendered history. The id is the idempotency key. The first successful submission writes the order, its job and its first event in one transaction and wakes the server's runner. Repeating the request returns the existing trace ID. The example deliberately accepts no mutable order payload. Reads and writes require the same principal. Browsers can use HTTP Basic with username `default` and the token as password. For multiple owners set `ROOK_PRINCIPALS` to a JSON array of records with distinct `owner` and `token` strings. Cross-owner reads and duplicate writes return 404.

## Working the jobs

By default the server works its jobs itself: the web host calls `Runner.path` over loopback, and each call runs due steps. To work them in other processes instead, start the server with `ROOK_RUNNER=off` and run workers with the same `ROOK_DB`:

```sh
ROOK_MODE=work /tmp/orders          # until stopped, polling every ROOK_POLL_MS (default 250)
ROOK_MODE=once /tmp/orders          # at most one step, then exit
```

Either way a job is leased for 30 seconds at a time. Each claim advances a generation counter. Step writes, history and the next stage commit together, conditional on the generation, so a worker that lost its lease changes nothing. The two steps insert a reservation and a confirmation in SQL. A job whose lease ran out five times fails without running again.

Follow the response's `X-Trace-Id` into the JSON logs. Claim and checkpoint lines carry the run, step, attempt and generation. A stale checkpoint logs `lost_lease`. These are correlation logs, without an OpenTelemetry exporter.

For operator inspection use `ROOK_MODE=status` with `ROOK_RUN` set to the order id. `ROOK_MODE=retry` with `ROOK_RUN` runs a failed or cancelled job again from the stage it stopped at.

## Optional Inertia page

The default page uses a typed Roc HTML template. To run the React alternative, build the optional client and restart the web process with:

```sh
cd examples/order-workflow/client
npm ci && npm run build
ROOK_ASSETS="$PWD/public" ROOK_VIEW=inertia /tmp/orders
```

The adapter supports a v3 HTML shell, full page-prop visits and asset-version reloads. Refresh status on the page exercises client navigation. Change the version in Views.roc and its corresponding request check when deploying new assets. Set ROOK_DEFER_EVENTS=1 to fetch history on a subsequent authorized partial visit. For an initial React render, run npm run build:ssr and npm run ssr in the client directory and start the Roc app with ROOK_REACT_SSR=1. The optional Node renderer binds 127.0.0.1:13714. If it stops responding, the browser still renders the page. `zig build rook/orders-ssr` builds the client and checks both cases. The default Roc HTML view needs neither Node nor JavaScript.

## Verify

Build Probe.roc alongside main.roc, then run the probe against an empty database. It drives a test clock through an abandoned lease and checks that the previous owner cannot commit, that a failed write rolls back the whole commit, that signals count whether they arrive before or after the wait, and that an operator can retry a failed typed workflow. It also sends SIGKILL to a probe after it has claimed a job, then reclaims the job in a fresh process. `zig build rook/orders-sqlite` runs the probe, then checks duplicate POSTs, concurrent writes, workers in other processes, the server's own runner and both view modes. `zig build rook/jobs` runs it with the rook-jobs suite, the React SSR check and the generated-feature tests, as CI does.

## Guarantees and limits

rook-jobs supplies transactional enqueue, leased claims and fenced commits. Store.roc supplies trusted SQL statements and bound JSON inputs to `Jobs.commit!`. External side effects can repeat after a crash. A future email or payment step must pass a stable provider idempotency key derived from the run and step.

A step returns `Continue(next)`, `SleepUntil(next, instant)`, `SleepFor(next, duration)`, `WaitFor({ signal, then: next })`, `Retry(error)`, `Complete` or `Fail(error)`. A delayed step becomes due at its stored time even if every worker was offline. Use `Jobs.signal!(db, { job: run, signal: name })` only after authorizing the caller. Named signals stay recorded for the run, so early and duplicate deliveries are safe. Use distinct signal names for distinct waits. The sample exposes no public signal endpoint.

## Reuse the parts

Identity authenticates a configured credential and returns an opaque principal. The nested JSON route at /shops/:shop/orders/:order treats each owner as a shop and scopes the SQL read accordingly.

`Workflow.Definition` lets a growing feature use a Roc tag union for its stages. Persisted stage names are decoded once. The approval flow in Probe.roc matches exhaustively on Review and Approved.

Views.roc defines the Inertia app one time with `Inertia.App.new` (the asset version, the title and the script URL), and the order page one time with `Inertia.page` (the component name and the URL). Thus, the version and the component name cannot be different between calls. `Inertia.mode(app, req)` selects the protocol response and compares header names without case. Inertia.shell, visit and reload are independent of the order domain. The script URL must be a trusted application module URL. `Inertia.wants(req, page, prop)` tells whether a partial visit asked for a prop. Markup from the server-side renderer is `Html`: the example wraps the output of its trusted renderer in `Html.unsafe_raw`. Authorize the page before you evaluate optional props.

Follow live opens an authenticated server-sent event stream at /orders/:id/events. A reconnect uses Last-Event-ID to resume after the last committed generation. Each SQL read checks ownership and returns at most one event. Terminal steps end the stream. Idle connections close after 30 polls and the browser may reconnect. No broker is required.
