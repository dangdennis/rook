import pf.Background
import pf.Cmd
import pf.Server
import pf.Sleep
import pf.Sqlite
import rook.Codec
import rook.Duration
import rook.Instant
import rook.Req
import rook.Res
import rook.Route
import rook.Slug
import sql.SQLite
import Jobs
import Queue

ScheduleFields : { name : Slug, every : Duration, stage : Jobs.Stage, input : Str }

Options : {
	concurrency : Runner.Concurrency,
	every : Duration,
	lease : Duration,
	budget : Duration,
	retry : Jobs.Policy,
	keep : Duration,
	schedules : List(ScheduleFields),
}

CallError : [NotAllowed, Invalid, Busy, Storage(Str)]

StepFn : Jobs.Job => Jobs.Step

Clock : () => Instant

## Run jobs in the web server. The host posts to `Runner.path` over loopback at the
## configured interval and after `Jobs.wake!`, and each call schedules, runs and prunes
## jobs.
##
## ```roc
## init!: || {
##     runner = Runner.start!(Runner.defaults) ? |_| Exit(1.I64)
##     Ok({ db: db, runner: runner })
## }
##
## Runner.action(step!)
## ```
## Keep the route outside login and CSRF layers: the host sends no cookie, and `work!`
## authenticates its call. A call occupies one handler slot.
Runner :: { secret : Str, config : Options }.{
	to_inspect : Runner -> Str
	to_inspect = |_| "Runner(<redacted>)"

	## How many workers run at once; one by default. A pool reserves one handler for
	## dispatch and leaves capacity for web requests.
	Concurrency :: { count : U64 }.{
		new : U64 -> Try(Concurrency, Str)
		new = |count| {
			if count < 1 or count > 16 or count + 1 >= Server.default_max_handlers.to_u64() {
				return Err("worker count must be between 1 and 16")
			}
			Ok(Concurrency.{ count })
		}
	}

	Stepped : [Ran(Jobs.Job, Jobs.Outcome), Idle]

	## - `every`: time between the host's calls, 100 ms to one day.
	## - `lease`: how long a step may run before its job is claimed again. Choose more
	##   than the slowest step.
	## - `budget`: how long one call keeps starting steps. Zero permits one. A running
	##   step is not interrupted.
	## - `retry`: attempts and backoff, for `Retry` and for lost leases.
	## - `keep`: how long complete and cancelled jobs are kept.
	## - `schedules`: recurring jobs.
	Config : Options

	## A job added once per `every`, with id `schedule/<name>/<slot>`. Each period gets
	## one job, however many servers share the database, and periods missed while no
	## server ran are skipped. `every` is at least one second, and names are unique.
	Schedule : ScheduleFields

	## A call every second, a one-minute lease, a two-second budget,
	## `Jobs.default_policy`, finished jobs kept for seven days, and no schedules.
	defaults : Config
	defaults = {
		concurrency: Concurrency.{ count: 1 },
		every: Duration.seconds(1),
		lease: Duration.minutes(1),
		budget: Duration.seconds(2),
		retry: Jobs.default_policy,
		keep: Duration.days(7),
		schedules: [],
	}

	## What one call did. `more` is true when the budget ran out before the jobs did.
	Report : { ran : U64, scheduled : U64, pruned : U64, more : Bool }

	## The route to handle. It answers POST only.
	route = Route.post("/_rook/jobs")

	## Mount outside login and CSRF layers. The context supplies `runner` and `db`. When
	## you need the report, use `route.handle` and `work!`.
	action = |run!| route.handle(
		|i| {
			ctx = i.context
			result = serve!(ctx.runner, i.request, ctx.db, |job| run!(ctx, job))
			reply(result)
		},
	)

	## Read an optional interval, where zero means never. Name the setting, so that the
	## error tells an operator what to change.
	interval : Str, Duration -> Try([Never, Every(Duration)], Str)
	interval = |name, duration|
		if duration == Duration.zero {
			Ok(Never)
		} else if duration < minimum_interval {
			Err("${name} must be 0 (never) or at least ${minimum_interval.to_millis().to_str()}")
		} else {
			Ok(Every(duration))
		}

	Recurring : { name : Slug, stage : Jobs.Stage, input : Str }

	## The `schedules` of one recurring job, or none.
	recurring : [Never, Every(Duration)], Recurring -> List(Schedule)
	recurring = |when, job| match when {
		Never => []
		Every(every) => [{ name: job.name, every, stage: job.stage, input: job.input }]
	}

	## A startup message for an error of `start!`.
	start_error : [InvalidConfig(Str), AlreadyStarted, Unavailable] -> Str
	start_error = |err| match err {
		InvalidConfig(message) => "the background jobs cannot start: ${message}"
		AlreadyStarted => "the background jobs were started twice"
		Unavailable => "the web host cannot run background jobs"
	}

	path : Str
	path = route.href({})

	## Ask the host to call `route`. Call once, from `init!`, and keep the result in the
	## context. The message of `InvalidConfig` names the field and what it needs.
	start! : Config => Try(Runner, [InvalidConfig(Str), AlreadyStarted, Unavailable])
	start! = |config| {
		valid(config) ? InvalidConfig
		every_ms = config.every.to_millis()
		secret = Background.start!({ path, every_ms: every_ms.to_u64_wrap() }) ? |err| match err {
			Invalid => InvalidConfig("the web host refused every (${every_ms.to_str()} ms) or the path ${path}")
			AlreadyStarted => AlreadyStarted
			Unavailable => Unavailable
		}
		Ok(Runner.{ secret, config })
	}

	## Whether a request is the host's own call. Its secret, 256 random bits made at
	## startup, leaves the process only on that loopback call.
	allows : Runner, Req -> Bool
	allows = |runner, request| match request.header(Background.header) {
		Ok(value) => Codec.sha256(value.to_utf8()) == Codec.sha256(runner.secret.to_utf8())
		Err(_) => False
	}

	## Do one call's work with the real clock. If jobs are still due when the budget
	## runs out, wake the host again. A request that is not the host's own is
	## `NotAllowed`; answer it with 404.
	work! : Runner, Req, Sqlite.Db, StepFn => Try(Report, CallError)
	work! = |runner, request, db, run!| {
		if !runner.allows(request) {
			return Err(NotAllowed)
		}
		report = Runner.work_with!(runner.config, db, Jobs.now!, run!) ? |e| match e {
			Invalid => Invalid
			Busy => Busy
			Storage(message) => Storage(message)
		}
		if report.more {
			Jobs.wake!()
		}
		Ok(report)
	}

	## `work!` with your own configuration and clock. It does not check a request, so do
	## not call it from a route.
	work_with! : Config, Sqlite.Db, Clock, StepFn => Try(Report, Jobs.Error)
	work_with! = |config, db, clock!, run!| {
		started = clock!()
		scheduled = Runner.schedule!(config, db, started)?
		progress = drain!(config, db, clock!, run!)?
		pruned = Jobs.prune!(db, clock!().minus(kept(config)))?
		Ok({ ..progress, scheduled, pruned })
	}

	## Add this period's job for each schedule, and return how many were new.
	schedule! : Config, Sqlite.Db, Instant => Try(U64, Jobs.Error)
	schedule! = |config, db, now| {
		valid(config) ? |_| Invalid
		if config.schedules.is_empty() {
			return Ok(0)
		}
		SQLite.transaction_with!(
			db,
			Jobs.sqlite_error,
			|tx| {
				var $added = 0.U64
				for s in config.schedules {
					slot = now.to_unix_millis() // s.every.to_millis()
					id = Jobs.Id.parse("schedule/${s.name.to_str()}/${slot.to_str()}") ? |_| Invalid
					match Jobs.enqueue!(tx, { id, stage: s.stage, input: s.input }, now)? {
						Added => {
							$added = $added + 1
						}
						Exists => {}
					}
				}
				Ok($added)
			},
		)
	}

	## Claim one due job, run its step and commit the result. A job that lost its lease
	## more often than the policy allows fails without running. A failed commit counts
	## as a `Retry`.
	step! : Config, Sqlite.Db, Clock, StepFn => Try(Stepped, Jobs.Error)
	step! = |config, db, clock!, run!| {
		lease = match Jobs.claim!(db, clock!(), config.lease)? {
			Claimed(claimed) => claimed
			Idle => return Ok(Idle)
		}
		job = lease.details()
		if job.attempt > config.retry.max_attempts() {
			gave_up = { next: Fail("the lease ran out ${(job.attempt - 1).to_str()} times"), writes: [] }
			outcome = commit_retrying!(db, lease, gave_up, clock!, config.retry)?
			return Ok(Ran(job, outcome))
		}
		decided = run!(job)
		retry! : Str => Try(Jobs.Outcome, Jobs.Error)
		retry! = |reason| commit_retrying!(db, lease, { next: Retry(reason), writes: [] }, clock!, config.retry)
		outcome = match commit_retrying!(db, lease, decided, clock!, config.retry) {
			Ok(done) => done
			Err(Busy) => return Err(Busy)
			Err(Invalid) => retry!("the step's decision or writes were invalid")?
			Err(Storage(message)) => retry!(message)?
		}
		Ok(Ran(job, outcome))
	}
}

## Run due jobs until none is due or the budget runs out, but at least one.
drain! : Runner.Config, Sqlite.Db, Clock, StepFn => Try(Runner.Report, Jobs.Error)
drain! = |config, db, clock!, run!| {
	started = clock!()
	var $ran = 0.U64
	var $more = True
	while $more and ($ran == 0 or clock!().since(started) < config.budget) {
		match Runner.step!(config, db, clock!, run!)? {
			Ran(_, _) => {
				$ran = $ran + 1
			}
			Idle => {
				$more = False
			}
		}
	}
	Ok({ ran: $ran, scheduled: 0.U64, pruned: 0.U64, more: $more })
}

## Answer a host call. With one worker this is `work!`. With a pool, the first call
## schedules and dispatches `./build/rook-workers`, which calls back once per worker
## with `X-Rook-Worker: 1`.
serve! : Runner, Req, Sqlite.Db, StepFn => Try({}, CallError)
serve! = |runner, request, db, run!| {
	config = runner.config
	pool = config.concurrency
	if pool.count == 1 {
		return Runner.work!(runner, request, db, run!).map_ok(|_| {})
	}
	if !runner.allows(request) {
		return Err(NotAllowed)
	}
	if request.header("X-Rook-Worker") == Ok("1") {
		progress = drain!(config, db, Jobs.now!, run!)?
		if progress.more {
			Jobs.wake!()
		}
		return Ok({})
	}
	started = Jobs.now!()
	_ = Runner.schedule!(config, db, started)?
	due = Queue.returned_id!(SQLite.pool(db), Queue.due, { now: started.to_unix_millis() }) ? Jobs.sqlite_error
	if due {
		day = 86_400_000
		timeout = config.lease.to_millis().min(day).to_u64_wrap() + config.budget.to_millis().min(day).to_u64_wrap() + 10_000
		_ = Cmd.new_str("./build/rook-workers")
			.clear_envs()
			.env_str("ROOK_WORKER_TOKEN", runner.secret)
			.args_str([request.header("Host") ?? (return Err(Invalid)), pool.count.to_str()])
			.with_timeout_millis(timeout)
			.exec_output_bytes!() ? |_| Storage("cannot dispatch background workers")
	}
	_ = Jobs.prune!(db, Jobs.now!().minus(kept(config)))?
	Ok({})
}

## Wait 50, 100 and 200 ms while the database is busy.
commit_retrying! : Sqlite.Db, Jobs.Lease, Jobs.Step, Clock, Jobs.Policy => Try(Jobs.Outcome, Jobs.Error)
commit_retrying! = |db, lease, decided, clock!, policy| {
	for pause in [50.U64, 100, 200] {
		match Jobs.commit!(db, lease, decided, clock!(), policy) {
			Err(Busy) => Sleep.millis!(pause)
			other => return other
		}
	}
	Jobs.commit!(db, lease, decided, clock!(), policy)
}

## Finished jobs outlive their schedule's period, so they are not added again.
kept : Runner.Config -> Duration
kept = |config| config.schedules.fold(config.keep, |longest, s| longest.max(s.every))

minimum_interval = Duration.seconds(1)

reply : Try(a, CallError) -> Try(Res, [NotFound, ..err])
reply = |result| match result {
	Ok(_) => Ok(Res.no_content())
	Err(NotAllowed) => Err(NotFound)
	Err(_) => Ok(Res.unavailable())
}

valid : Runner.Config -> Try({}, Str)
valid = |config| {
	names = config.schedules.map(|s| s.name)
	every = config.every.to_millis()
	if every < 100 or every > 86_400_000 {
		return Err("every must be 100 ms to one day (86400000 ms), not ${every.to_str()} ms")
	}
	if !config.lease.is_positive() {
		return Err("lease must be longer than zero")
	}
	if config.budget.to_millis() < 0 {
		return Err("budget must not be negative")
	}
	if config.keep.to_millis() < 0 {
		return Err("keep must not be negative")
	}
	for s in config.schedules {
		if s.every < minimum_interval {
			name = s.name.to_str()
			every_ms = s.every.to_millis().to_str()
			minimum_ms = minimum_interval.to_millis().to_str()
			return Err("schedules: \"${name}\" has every ${every_ms} ms, and must have at least ${minimum_ms} ms")
		}
		if names.count_if(|other| other == s.name) != 1 {
			return Err("schedules: two schedules have the name \"${s.name.to_str()}\"")
		}
	}
	Ok({})
}

expect valid(Runner.defaults) == Ok({})
expect valid({ ..Runner.defaults, every: Duration.millis(99) }) == Err("every must be 100 ms to one day (86400000 ms), not 99 ms")
expect valid({ ..Runner.defaults, every: Duration.millis(100) }).is_ok()
expect valid({ ..Runner.defaults, every: Duration.days(1) }).is_ok()
expect valid({ ..Runner.defaults, every: Duration.millis(86_400_001) }).is_err()
expect valid({ ..Runner.defaults, lease: Duration.zero }) == Err("lease must be longer than zero")
expect valid({ ..Runner.defaults, budget: Duration.millis(-1) }) == Err("budget must not be negative")
expect valid({ ..Runner.defaults, budget: Duration.zero }).is_ok()
expect valid({ ..Runner.defaults, keep: Duration.millis(-1) }) == Err("keep must not be negative")
expect valid({ ..Runner.defaults, schedules: [{ name: "a", every: Duration.seconds(1), stage: "x", input: "" }, { name: "a", every: Duration.seconds(2), stage: "y", input: "" }] }) == Err("schedules: two schedules have the name \"a\"")
expect valid({ ..Runner.defaults, schedules: [{ name: "a", every: Duration.millis(999), stage: "x", input: "" }] }) == Err("schedules: \"a\" has every 999 ms, and must have at least 1000 ms")
expect valid({ ..Runner.defaults, schedules: [{ name: "a", every: Duration.seconds(1), stage: "x", input: "" }, { name: "b", every: Duration.seconds(1), stage: "x", input: "" }] }).is_ok()

expect Slug.parse("Bad Name") == Err(InvalidSlug) and Slug.parse("nightly-digest").is_ok()
expect kept({ ..Runner.defaults, keep: Duration.millis(10), schedules: [{ name: "daily", every: Duration.days(1), stage: "x", input: "" }] }) == Duration.days(1)

expect Runner.interval("SYNC_MS", Duration.zero) == Ok(Never)
expect Runner.interval("SYNC_MS", Duration.millis(-1)).is_err()
expect Runner.interval("SYNC_MS", Duration.millis(999)) == Err("SYNC_MS must be 0 (never) or at least 1000")
expect Runner.interval("SYNC_MS", Duration.seconds(1)) == Ok(Every(Duration.seconds(1)))
expect Runner.start_error(InvalidConfig("bad lease")) == "the background jobs cannot start: bad lease"
expect reply(Ok({ ran: 1, scheduled: 0, pruned: 0, more: False })).map_ok(Res.status) == Ok(204)
expect reply(Err(NotAllowed)).map_ok(Res.status) == Err(NotFound)
expect reply(Err(Busy)).map_ok(Res.status) == Ok(503)
expect reply(Err(Invalid)).map_ok(Res.status) == Ok(503)
expect reply(Err(Storage("private detail"))).map_ok(Res.body_text) == Ok("service unavailable")

expect {
	job = { name: "daily", stage: "refresh", input: "catalog" }
	Runner.recurring(Never, job).is_empty() and Runner.recurring(Every(Duration.days(1)), job) == [{ name: "daily", stage: "refresh", input: "catalog", every: Duration.days(1) }]
}

expect Runner.Concurrency.new(1).is_ok() and Runner.Concurrency.new(16).is_ok()
expect Runner.Concurrency.new(0).is_err() and Runner.Concurrency.new(17).is_err()

expect Str.inspect({ value: Runner.{ secret: "fixture", config: Runner.defaults } }) == "{ value: Runner(<redacted>) }"
