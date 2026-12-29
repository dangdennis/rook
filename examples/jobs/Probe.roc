app [Context, program] {
	host: "../../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	jobs: "../../libraries/rook-jobs/main.roc",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-cfa387f/AUKfpQLC1CmpNwnQKjJtKHzD6igpXhAKKEhWNC6K1R2y.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
	sql: "../../libraries/rook-sql/main.roc",
}

import pf.Env
import pf.Server
import pf.Sqlite
import pf.Stdout
import rook.Duration
import rook.Instant
import rook.Res
import sql.Migrate
import sql.SQLite
import jobs.Jobs
import jobs.Runner

Context : {}

program = { init!, respond!, shutdown! }

respond! = |_req, _ctx| Ok(Server.respond(Res.new(404).to_response()))

shutdown! = |_reason, _ctx| Ok({})

policy = Jobs.Policy.new({ max_attempts: 3, backoff: Duration.millis(100), max_backoff: Duration.millis(150) }) ?? crash "valid retry policy"

config = { ..Runner.defaults, lease: Duration.millis(10), retry: policy }

init! = || {
	db = SQLite.open!(Env.var_str!("ROOK_DB") ?? "jobs-probe.sqlite", Wal) ? |_| Exit(1.I64)
	Migrate.apply!(db, [{ version: 1, statements: Jobs.schema.append("CREATE TABLE seen (job TEXT NOT NULL, attempt INTEGER NOT NULL)") }]) ? |_| Exit(2.I64)
	t0 = Jobs.now!().plus(Duration.millis(1_000_000))
	after = |offset| t0.plus(Duration.millis(offset))
	at = |offset| || after(offset)

	invalid = { ..config, schedules: [{ name: "bad", every: Duration.zero, stage: "beat", input: "" }] }
	check!(Runner.schedule!(invalid, db, t0) == Err(Invalid), 6)?
	check!(Runner.work_with!(invalid, db, at(0), step!) == Err(Invalid), 7)?
	duplicate = { ..config, schedules: [{ name: "beat", every: Duration.seconds(1), stage: "beat", input: "" }, { name: "beat", every: Duration.seconds(2), stage: "beat", input: "" }] }
	check!(Runner.schedule!(duplicate, db, t0) == Err(Invalid), 8)?
	rejected : Try({}, Jobs.Error)
	rejected = Jobs.transaction!(
		db,
		|tx| {
			_ = Jobs.enqueue!(tx, { id: "discard", stage: "fetch", input: "" }, t0)?
			Err(Invalid)
		},
	)
	check!(rejected == Err(Invalid), 81)?
	check!(Jobs.list!(db, All, 10) == Ok([]), 9)?

	add!(db, "retry", t0)?
	check!(ran!(db, at(0)) == Ok(Ran("retry", Committed)), 10)?
	check!(ran!(db, at(99)) == Ok(Idle), 11)?
	check!(ran!(db, at(100)) == Ok(Ran("retry", Committed)), 12)?
	check!(ran!(db, at(249)) == Ok(Idle), 13)?
	check!(ran!(db, at(250)) == Ok(Ran("retry", Committed)), 14)?
	retried = info!(db, "retry")?
	check!(retried.state == Failed and retried.error == Some("boom 3") and retried.attempt == 3, 15)?
	check!(seen!(db, "retry")? == [1, 2, 3], 16)?
	failed = Jobs.list!(db, Only(Failed), 100) ? |_| Exit(17.I64)
	waiting = Jobs.list!(db, Only(Pending), 100) ? |_| Exit(17.I64)
	check!(failed.map(|j| j.id) == ["retry"] and waiting.is_empty(), 17)?

	add!(db, "lost", after(1000))?
	for offset in [1000, 1010, 1020] {
		_ = Jobs.claim!(db, after(offset), Duration.millis(10)) ? |_| Exit(20.I64)
	}
	check!(ran!(db, at(1030)) == Ok(Ran("lost", Committed)), 21)?
	lost = info!(db, "lost")?
	check!(lost.state == Failed and lost.error == Some("the lease ran out 3 times"), 22)?
	check!(seen!(db, "lost")?.is_empty(), 23)?

	add!(db, "bad-sql", after(2000))?
	check!(ran!(db, at(2000)) == Ok(Ran("bad-sql", Committed)), 30)?
	bad = info!(db, "bad-sql")?
	missing_table = match bad.error {
		Some(text) => text.contains("no such table")
		None => False
	}
	check!(bad.state == Pending and missing_table and bad.available == after(2100), 31)?
	check!(seen!(db, "bad-sql")?.is_empty(), 32)?
	check!(Jobs.cancel!(db, "bad-sql") == Ok(True), 33)?

	add!(db, "parent", after(3000))?
	check!(ran!(db, at(3000)) == Ok(Ran("parent", Committed)), 40)?
	child = info!(db, "child")?
	check!(child.state == Pending and child.stage == "fetch" and child.input == "{\"from\":\"parent\"}", 41)?
	check!(ran!(db, at(3001)) == Ok(Ran("child", Committed)), 42)?
	check!(info!(db, "child")?.state == Complete and info!(db, "parent")?.state == Complete, 43)?

	add!(db, "victim", after(4000))?
	held = match Jobs.claim!(db, after(4000), Duration.millis(10)) ? |_| Exit(60.I64) {
		Claimed(lease) if lease.details().id == "victim" => lease
		_ => return Err(Exit(61.I64))
	}
	check!(Jobs.cancel!(db, "victim") == Ok(True), 62)?
	check!(Jobs.cancel!(db, "victim") == Ok(False), 63)?
	check!(Jobs.commit!(db, held, { next: Complete, writes: [] }, after(4001), policy) == Ok(LostLease), 64)?
	check!(Jobs.retry!(db, "victim") == Ok(True) and Jobs.retry!(db, "victim") == Ok(False), 65)?
	check!(Jobs.retry!(db, "retry") == Ok(True), 66)?
	check!(info!(db, "retry")?.attempt == 0 and info!(db, "retry")?.error == Some("boom 3"), 67)?
	check!(Jobs.cancel!(db, "retry") == Ok(True) and Jobs.cancel!(db, "lost") == Ok(True), 68)?

	schedules = { ..config, schedules: [{ name: "nightly", every: Duration.seconds(1), stage: "beat", input: "" }] }
	check!(Runner.schedule!(schedules, db, Instant.from_unix_millis(5500)) == Ok(1), 50)?
	check!(Runner.schedule!(schedules, db, Instant.from_unix_millis(5999)) == Ok(0), 51)?
	check!(Runner.schedule!(schedules, db, Instant.from_unix_millis(6000)) == Ok(1), 52)?
	check!(info!(db, "schedule/nightly/5")?.stage == "beat" and info!(db, "schedule/nightly/6")?.state == Pending, 53)?

	once = Runner.work_with!({ ..config, budget: Duration.zero, keep: Duration.zero }, db, at(5000), step!) ? |_| Exit(70.I64)
	check!(once.ran == 1 and once.more, 71)?
	drained = Runner.work_with!({ ..config, keep: Duration.millis(1_000_000_000) }, db, at(5000), step!) ? |_| Exit(72.I64)
	check!(drained.ran >= 1 and !drained.more and drained.pruned == 0, 73)?
	counts = Jobs.counts!(db) ? |_| Exit(74.I64)
	check!(!counts.any(|c| c.state == Pending or c.state == Running), 74)?
	pruned = Jobs.prune!(db, after(1_000_000_000)) ? |_| Exit(75.I64)
	left = Jobs.list!(db, All, 100) ? |_| Exit(76.I64)
	check!(pruned > 0 and left.all(|j| j.state == Failed or j.state == Pending or j.state == Running), 76)?

	Sqlite.execute!({ db, query: "INSERT INTO rook_jobs(id,trace,stage,input,available,created,updated) VALUES('a-bad-stage','t','','',:at,:at,:at)", params: { at: after(8000).to_unix_millis() } }) ? |_| Exit(80.I64)
	add!(db, "b-next", after(8000))?
	check!(ran!(db, at(8000)) == Ok(Ran("b-next", Committed)), 81)?
	bad_stage = info!(db, "a-bad-stage")?
	check!(bad_stage.state == Failed and bad_stage.stage == "invalid" and bad_stage.error == Some("the stored stage \"\" is not 1 to 128 bytes"), 82)?

	Stdout.line!("rook-jobs probe passed") ? |_| Exit(99.I64)
	Err(Exit(0.I64))
}

step! : Jobs.Job => Jobs.Step
step! = |job| {
	seen = Exec(|tx| tx.execute!({ query: "INSERT INTO seen VALUES(:job,:attempt)", params: { job: job.id.to_str(), attempt: job.attempt } }))
	match job.id.to_str() {
		"retry" => { next: Retry("boom ${job.attempt.to_str()}"), writes: [seen] }
		"bad-sql" => { next: Complete, writes: [seen, Sql("INSERT INTO missing VALUES (1)")] }
		"parent" => { next: Complete, writes: [seen, Enqueue({ id: "child", stage: "fetch", input: "{\"from\":\"parent\"}" })] }
		_ => { next: Complete, writes: [seen] }
	}
}

ran! : Sqlite.Db, (() => Instant) => Try([Ran(Str, Jobs.Outcome), Idle], Jobs.Error)
ran! = |db, clock!| match Runner.step!(config, db, clock!, step!)? {
	Ran(job, outcome) => Ok(Ran(job.id.to_str(), outcome))
	Idle => Ok(Idle)
}

add! : Sqlite.Db, Str, Instant => Try({}, [Exit(I64)])
add! = |db, id, now| {
	job = Jobs.Id.parse(id) ? |_| Exit(3.I64)
	_ = Jobs.transaction!(db, |tx| Jobs.enqueue!(tx, { id: job, stage: "fetch", input: "" }, now)) ? |_| Exit(3.I64)
	Ok({})
}

info! : Sqlite.Db, Str => Try(Jobs.Info, [Exit(I64)])
info! = |db, id| match Jobs.find!(db, Jobs.Id.parse(id) ? |_| Exit(4.I64)) ? |_| Exit(4.I64) {
	Found(row) => Ok(row)
	Missing => Err(Exit(4.I64))
}

seen! : Sqlite.Db, Str => Try(List(I64), [Exit(I64)])
seen! = |db, id| {
	rows : List({ attempt : I64 })
	rows = Sqlite.query_many!({ db, query: "SELECT attempt FROM seen WHERE job=:id ORDER BY rowid", params: { id: id }, limits: Sqlite.default_query_limits }) ? |_| Exit(5.I64)
	Ok(rows.map(|r| r.attempt))
}

check! : Bool, I64 => Try({}, [Exit(I64)])
check! = |ok, code| if (ok) Ok({}) else {
	_ = Stdout.line!("rook-jobs probe: check ${code.to_str()} failed")
	Err(Exit(code))
}
