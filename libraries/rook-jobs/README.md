# Rook Jobs

Durable background jobs in the app's own SQLite database, worked inside the web server. The default runner needs no separate worker, broker or cron. Optional concurrency uses a helper process.

Keep `rook` and `rook-sql` alongside `rook-jobs` when copying the package.

```roc
init!: || {
    db = SQLite.open!("app.sqlite", Wal) ? |_| Exit(1.I64)
    Migrate.apply!(db, [{ version: 1, statements: Jobs.schema }]) ? |_| Exit(2.I64)
    runner = Runner.start!(Runner.defaults) ? |_| Exit(3.I64)
    Ok({ db, runner })
}

# Add a job beside the write that asks for it, or on its own with `add!`.
id = Jobs.Id.parse("welcome/${user}")?
Jobs.add!(db, { id, stage: "send", input: Json.to_str({ user }) })

# Mount this in the public action list, outside login and CSRF layers.
Runner.action(step!)
```

`step!` receives the application context and a `Jobs.Job` and returns a `Jobs.Step`. The context must have `runner : Runner` and `db : Sqlite.Db`. An app can mount `Runner.action(Ingest.step!)`, so its step can also use the app's other settings. The action returns 404 for calls without the host secret, 204 on success, and 503 on worker failure. Use `Runner.route.handle` with `work!` if you need the report or keep the database under another field.

`Runner.interval("SYNC_MS", duration)` returns `Ok(Never)` for zero and `Ok(Every(duration))` for at least one second. Other durations produce an error naming the setting. For a startup log, `Runner.start_error` turns a `start!` error into a message.

`examples/jobs` is a complete app, and its `Probe.roc` checks each behaviour below on a test clock.

## Modules

| Module | What it does |
| --- | --- |
| Jobs | The table, `enqueue!` inside your transaction, `add!`, `signal!`, `nudge!`, `claim!`, `commit!`, and operator calls: `find!`, `list!`, `counts!`, `retry!`, `cancel!`, `prune!`. |
| Runner | The web host's call: `start!`, `work!` (which refuses every request except the host's own call, then adds recurring jobs, runs due steps within a time budget and prunes), `allows`, and `step!`, `schedule!` and `work_with!` with your own clock. |
| Workflow | Typed stages: decode the stored stage once, match on a tag union, encode the next one as a `Jobs.Stage`. `knows` tells which of several workflows a job belongs to. |
| Ledger | Run a transactional SQL step once per key and replay its recorded result. Add `Ledger.schema`, a `List(Str)` like `Jobs.schema`, to your migrations. |

## Jobs

A job has an id, a stage that names its next step and an input that stays the same for its whole life. The id is the idempotency key: adding an id that exists changes nothing. Once the job is pruned, its id can be used again. Keep jobs at least as long as callers might replay an enqueue. An id is a `Jobs.Id` of 1 to 256 bytes: the compiler checks a string literal, and `Jobs.Id.parse` (`Err(InvalidId)`) checks one built at run time. A step gets the job and returns what happens next, with SQL writes that commit together with that decision:

| Next | Meaning |
| --- | --- |
| `Continue(stage)` | Run `stage` now. |
| `SleepUntil(stage, at)` | Run `stage` at `at`, an `Instant`. |
| `SleepFor(stage, wait)` | Run `stage` when `wait`, a `Duration`, has passed: `SleepFor("poll", Duration.minutes(5))`. |
| `WaitFor({ signal, then })` | Run stage `then` once `Jobs.signal!(db, { job, signal })` has named this job and signal. A signal sent before the wait counts. |
| `Retry(error)` | Run the same stage again after a backoff, and fail with `error` once the policy's attempts are used up. |
| `Complete`, `Fail(error)` | Finish. |

A stage is a `Jobs.Stage` and a signal name is a `Jobs.Signal`: each has 1 to 128 bytes. The compiler checks a stage or signal that is a string literal, so `Continue("")` and `WaitFor({ signal: "", then: "ship" })` do not compile. For a name known only at run time, use `Jobs.Stage.parse` (`Err(InvalidStage)`) or `Jobs.Signal.parse` (`Err(InvalidSignal)`). The stage that a step sees, `job.stage`, and the stages of `Jobs.Info` and `counts!` are `Jobs.Stage` values read from the database; match them with string patterns (`match job.stage { "send" => ... }`) and print them with `to_str`. `claim!` fails a job whose stored stage is not valid (written by hand, for example): the job's stage becomes `invalid` and its error names the stored stage.

Writes are trusted application SQL and new jobs, all in the same commit: `Sql(query)` binds nothing, `Exec(|tx| tx.execute!({ query, params }))` runs a statement with named parameters (`:run`, `:now`) inside the commit's transaction, and `Enqueue(job)` adds a job.

The tables live in the `tables` package (`libraries/rook-jobs/tables`), which has no dependencies, so a migrations module can list `JobTables.schema` without importing the jobs package. `Jobs.schema` is the same list.

The rules that need no database live in the `plan` package (`libraries/rook-jobs/plan`), which has no platform: `JobPlan` holds the checked names (`Id`, `Stage`, `Signal`), `Decision`, `Policy` and `target`, the function that turns a step's decision into the job's next state. `Jobs.Id`, `Jobs.Stage`, `Jobs.Decision`, `Jobs.Policy` and the rest are the same types under their usual names, so nothing changes for an app. A tool or test that only needs the rules imports `JobPlan` and runs anywhere (`zig build test` checks it without the web platform).

`Jobs.State` is `Pending`, `Running` (leased), `Complete`, `Failed` or `Cancelled`; `Jobs.state_name` gives the name the database keeps. Every job records its last error, attempt and times (`Instant` values), so an admin page can list failed jobs with their errors (`Jobs.list!(db, Only(Failed), 50)`, or `All`), count jobs by state and stage (`Jobs.counts!`), and offer `retry!` and `cancel!` buttons. `retry!` runs a failed or cancelled job again from the stage it stopped at.

Times are `Instant` and `Duration` values from the rook package, so a length of time cannot go where a point in time goes: `Jobs.now!()` reads the clock, and `Runner.Config` and `Jobs.Policy` take durations such as `Duration.seconds(30)`. `Workflow.new(flow, { id, stage, input })` names each part of a typed job.

Custom retry settings go through `Jobs.Policy.new` before a runner or a manual commit can use them. Use `Jobs.default_policy` for five attempts with a one-second initial delay and a one-hour cap.

```roc
retry = Jobs.Policy.new({ max_attempts: 3, backoff: Duration.seconds(2), max_backoff: Duration.minutes(1) })?
config = { ..Runner.defaults, retry }
```

The constructor rejects fewer than one attempt, a negative delay or a cap below the initial delay. Zero backoff retries immediately. Direct calls to `Runner.schedule!` and `Runner.work_with!` return `Err(Invalid)` for an invalid configuration before writing jobs.

Use `Workflow.Step(Phase)` for a typed step and `Jobs.Step` for a stored stage. Both use `Jobs.Decision(stage)`. Replace older `Workflow.Next(Phase)` annotations with `Jobs.Decision(Phase)`.

## How it runs

- `Runner.start!` asks the web host to send `POST /_rook/jobs` to the server over loopback every `every`. It refuses a configuration with `InvalidConfig(message)`, where the message names the field and what it needs, for example `lease must be longer than zero`. It is an ordinary request: it takes a handler slot, appears in the access log and is drained at shutdown. Coordinator calls never overlap.
- `Jobs.nudge!(db, id)` makes a job that sleeps (`SleepFor`, `SleepUntil`) due now, for example when a webhook says that what it polls for has changed. A job that waits for a signal, runs or has finished is left as it is.
- `Jobs.add!`, `signal!` and `retry!` wake the host, so a new job starts at once rather than at the next interval. Call `Jobs.wake!()` after committing your own `enqueue!`. A call that used up its `budget` with jobs still due wakes the host again.
- The request carries a 256-bit secret made at start-up in `X-Rook-Background`. The route is reachable from the network like any other, so `work!` takes the request, compares the SHA-256 digests and returns `NotAllowed` for any other request; answer that with 404. Use `allows` to check the request before other work in the handler. Keep the route outside login and CSRF layers.
- Each call adds the current period's job for each recurring schedule (`schedule/<name>/<slot>`, one per period however many servers share the database), checks `budget` between steps, and prunes up to 1,000 complete or cancelled jobs. A zero budget allows one step if one is due. The budget does not interrupt a running step. Finished jobs are kept for at least `keep` or, if longer, the longest configured schedule period. A schedule is `{ name, every, stage, input }`. Its name is a rook `Slug` (1 to 64 bytes of `a`-`z`, `0`-`9` and `-`), so `name: "Nightly Digest"` does not compile, and each schedule needs its own name. `every` is at least one second.

## Bounded workers

`Runner.action` runs one worker by default. A standard server with 32 handlers can opt into 2 through 16 workers. The helper expects a numeric IPv4 or IPv6 loopback address with a port from the authenticated coordinator request’s `Host` header.

```roc
concurrency = Runner.Concurrency.new(4)?
runner = Runner.start!({ ..Runner.defaults, concurrency }) ? Runner.start_error
```

Compile `libraries/rook-jobs/workers.rs` with `rustc --edition=2021 -O` and install it as `./build/rook-workers` under the server's working directory, for example from the app's Zig or Docker build. No helper is required at concurrency one. The manual APIs `work!`, `work_with!` and `step!` remain synchronous.

One coordinator schedules and prunes. When work is due, the helper sends up to the configured number of authenticated loopback requests and joins them before exiting. Each worker leases one job at a time, executes it outside the transaction and commits its decision and writes together. The bound is per server. With custom server limits, leave room for the coordinator, every worker and interactive requests.

Use `DeferUntil(at)` when no work could start, for instance while a host is cooling down. The job keeps its stage and retries already used. A failed attempt should return `Retry(error)`.

## Writing steps

Delivery is at least once. A worker leases a job for `lease`; if the process stops mid-step or the step outlives its lease, the job is claimed again and the step repeats, and the late commit changes nothing. Write each step so that repeating it is harmless (a conditional upload, an `INSERT ... ON CONFLICT DO NOTHING`, a provider idempotency key derived from the job id and stage) and choose a lease longer than the slowest step. A job whose lease runs out more often than `retry.max_attempts` fails without running again.

Return `Retry(error)` for a failure that may pass: the stage runs again after `backoff`, doubling up to `max_backoff`. A non-busy commit error is recorded as a retry decision if the lease still holds. The runner retries busy commits briefly before returning `Busy`. Step failures and storage errors can be retained on the job. Keep secrets out of application failure messages, and restrict access to operator views.

A step holds a handler slot while it runs. For a wait longer than a few seconds, return `SleepFor` or `SleepUntil` and let a later call pick the job up.

## When a workflow needs a provider

Keep local steps on Jobs. For provider-managed history, timers or child
workflows, see the [durable worker](../rook-worker/README.md#activity-attempts).
A local job attempt and an SDK delivery attempt use separate budgets.

## Platform

Needs the Rook web platform pinned in `platforms/web/package.json` (`rook-web-0.1-3e7aeb1` or later), which provides `Background.start!` and `Background.wake!`.
