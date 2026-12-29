app [Context, program] {
	host: "../../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	jobs: "../../libraries/rook-jobs/main.roc",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-8f3ba9a/2QhQNqXrK8wxEEnxsGZ4aeu8xvYHjy7nh3hKm6K61z5P.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
	sql: "../../libraries/rook-sql/main.roc",
}

import pf.Env
import pf.Sleep
import pf.Sqlite
import rook.App
import rook.Schema
import rook.Duration
import rook.Layer
import rook.Res
import rook.Route
import rook.Slug
import host.Local
import host.Serve
import sql.Migrate
import sql.SQLite
import jobs.Jobs
import jobs.Runner

State : { db : Sqlite.Db, runner : Runner, step_ms : U64 }

Context : Serve.Running(State)

program = Serve.program({
	app_name: "jobs",
	web: || App.bind(routes),
	config!: Local.config!,
	init!: || {
		db = SQLite.open!(Env.var_str!("ROOK_DB") ?? "jobs.sqlite", Wal) ? |_| Exit(2.I64)
		Migrate.apply!(db, migrations) ? |_| Exit(3.I64)
		every_ms = number(Env.var_str!("ROOK_JOBS_MS"), 1000)?
		step_ms = number(Env.var_str!("ROOK_STEP_MS"), 0)?
		beat_ms = number(Env.var_str!("ROOK_BEAT_MS"), 0)?
		backoff_ms = number(Env.var_str!("ROOK_BACKOFF_MS"), 1000)?
		beat = Runner.interval("ROOK_BEAT_MS", Duration.millis(beat_ms.to_i64_wrap())) ? |_| Exit(5.I64)
		retry = Jobs.Policy.new({ max_attempts: 3, backoff: Duration.millis(backoff_ms.to_i64_wrap()), max_backoff: Duration.minutes(1) }) ? |_| Exit(5.I64)
		config = {
			..Runner.defaults,
			every: Duration.millis(every_ms.to_i64_wrap()),
			retry,
			schedules: Runner.recurring(beat, { name: "beat", stage: "beat", input: "" }),
		}
		runner = Runner.start!(config) ? |_| Exit(5.I64)
		Ok({ db, runner, step_ms })
	},
})

number : Try(Str, _), U64 -> Try(U64, [Exit(I64)])
number = |found, default| match found {
	Ok(text) => U64.from_str(text).map_err(|_| Exit(4.I64))
	Err(_) => Ok(default)
}

migrations = [
	{
		version: 1.I64,
		statements: Jobs.schema.concat([
			"CREATE TABLE steps (job TEXT NOT NULL, stage TEXT NOT NULL, PRIMARY KEY(job,stage))",
			"CREATE TABLE calls (id INTEGER PRIMARY KEY CHECK (id = 1), total INTEGER NOT NULL, running INTEGER NOT NULL, overlaps INTEGER NOT NULL)",
			"INSERT INTO calls VALUES (1, 0, 0, 0)",
		]),
	},
]

step! : U64 => (Jobs.Job => Jobs.Step)
step! = |step_ms| |job| {
	Sleep.millis!(step_ms)
	id = job.id.to_str()
	record = Exec(|tx| tx.execute!({ query: "INSERT INTO steps(job,stage) VALUES(:job,:stage)", params: { job: id, stage: job.stage.to_str() } }))
	if id.starts_with("doomed-") {
		return { next: Retry("doomed to fail, try ${job.attempt.to_str()}"), writes: [] }
	}
	if id.starts_with("flaky-") and job.attempt == 1 {
		return { next: Retry("flaky on its first try"), writes: [] }
	}
	match job.stage {
		"fetch" if id.starts_with("wait-") => { next: WaitFor({ signal: "go", then: "store" }), writes: [record] }
		"fetch" => { next: Continue("store"), writes: [record] }
		"store" | "beat" => { next: Complete, writes: [record] }
		_ => { next: Fail("unknown stage ${job.stage.to_str()}"), writes: [] }
	}
}

by_id : Route -> Route.Endpoint({ id : Str })
by_id = |route| route.params({ id: Schema.string })

actions = Layer.public([
	Route.get("/health").handle(|_| Ok(Res.text("ok"))),
	by_id(Route.post("/jobs/:id")).handle(
		|i| {
			id = match Slug.parse(i.params.id) {
				Ok(slug) => Jobs.Id.parse(slug.to_str()) ?? (return Ok(Res.new(422)))
				Err(InvalidSlug) => return Ok(Res.new(422))
			}
			match Jobs.add!(i.context.db, { id, stage: "fetch", input: "" }) {
				Ok(Added) => Ok(Res.new(202))
				Ok(Exists) => Ok(Res.new(200))
				Err(_) => Err(Unavailable)
			}
		},
	),
	by_id(Route.get("/jobs/:id")).handle(
		|i| {
			id = i.params.id
			job_id = Jobs.Id.parse(id) ? |_| NotFound
			info = match Jobs.find!(i.context.db, job_id) ? |_| Unavailable {
				Found(found) => found
				Missing => return Err(NotFound)
			}
			steps : List({ stage : Str })
			steps = Sqlite.query_many!({ db: i.context.db, query: "SELECT stage FROM steps WHERE job=:id ORDER BY stage", params: { id }, limits: Sqlite.default_query_limits }) ? |_| Unavailable
			calls : List({ total : I64, overlaps : I64 })
			calls = Sqlite.query_many!({ db: i.context.db, query: "SELECT total,overlaps FROM calls", params: {}, limits: Sqlite.default_query_limits }) ? |_| Unavailable
			Ok(Res.json({ state: Jobs.state_name(info.state), stage: info.stage.to_str(), attempt: info.attempt, error: error_text(info.error), steps: steps.map(|s| s.stage), calls }))
		},
	),
	by_id(Route.post("/signal/:id")).handle(
		|i| match Jobs.signal!(i.context.db, { job: Jobs.Id.parse(i.params.id) ? |_| NotFound, signal: "go" }) ? |_| Unavailable {
			Sent => Ok(Res.no_content())
			Missing => Err(NotFound)
		},
	),
	by_id(Route.post("/retry/:id")).handle(
		|i| {
			retried = Jobs.retry!(i.context.db, Jobs.Id.parse(i.params.id) ? |_| NotFound) ? |_| Unavailable
			Ok(Res.new(if (retried) 204 else 409))
		},
	),
	by_id(Route.post("/cancel/:id")).handle(
		|i| {
			cancelled = Jobs.cancel!(i.context.db, Jobs.Id.parse(i.params.id) ? |_| NotFound) ? |_| Unavailable
			Ok(Res.new(if (cancelled) 204 else 409))
		},
	),
	Route.get("/failed").handle(
		|i| {
			failed = Jobs.list!(i.context.db, Only(Failed), 100) ? |_| Unavailable
			Ok(Res.json(failed.map(|f| { id: f.id.to_str(), stage: f.stage.to_str(), attempt: f.attempt, error: error_text(f.error) })))
		},
	),
	Route.get("/counts").handle(
		|i| {
			counts = Jobs.counts!(i.context.db) ? |_| Unavailable
			Ok(Res.json(counts.map(|c| { state: Jobs.state_name(c.state), stage: c.stage.to_str(), total: c.total })))
		},
	),
	Runner.route.handle(
		|i| {
			if !i.context.runner.allows(i.request) {
				return Err(NotFound)
			}
			db = i.context.db
			Sqlite.execute!({ db, query: "UPDATE calls SET total=total+1, overlaps=overlaps+running, running=1", params: {} }) ? |_| Unavailable
			result = i.context.runner.work!(i.request, db, step!(i.context.step_ms))
			Sqlite.execute!({ db, query: "UPDATE calls SET running=0", params: {} }) ? |_| Unavailable
			match result {
				Ok(_) => Ok(Res.no_content())
				Err(NotAllowed) => Err(NotFound)
				Err(_) => Ok(Res.new(503))
			}
		},
	),
])

routes = Route.registry(actions)

catalog = routes.entries()

## The error for the JSON views, which show no error as `""`.
error_text : [None, Some(Str)] -> Str
error_text = |error| match error {
	Some(text) => text
	None => ""
}
