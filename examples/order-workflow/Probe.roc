app [Context, program] {
	host: "../../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	jobs: "../../libraries/rook-jobs/main.roc",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-6969628/8ebn7wDj6rXGL2K5JKSVKrzzy1h5VNMAj94YECNjKfHu.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
	sql: "../../libraries/rook-sql/main.roc",
}

import jobs.Jobs
import jobs.Runner
import jobs.Workflow
import pf.Sqlite
import sql.SQLite
import Store
import pf.Server
import pf.Env
import pf.Stdout
import pf.Sleep
import rook.Duration
import rook.Instant
import rook.Res

Context : {}

program = { init!, respond!, shutdown! }

init! = || {
	db = SQLite.open!(Env.var_str!("ROOK_DB") ?? "probe.sqlite", Wal) ? |_| Exit(1.I64)
	Store.migrate!(db) ? |_| Exit(2.I64)
	mode = Env.var_str!("ROOK_PROBE") ?? "clock"
	if mode == "abandon" {
		_ = Store.submit!(db, { owner: "default", order: "killed" }, at(1)) ? |_| Exit(30.I64)
		match Jobs.claim!(db, at(1), Duration.millis(30)) ? |_| Exit(31.I64) {
			Claimed(_) => {}
			Idle => return Err(Exit(32.I64))
		}
		Stdout.line!("claimed") ? |_| Exit(33.I64)
		Sleep.millis!(60000)
		return Err(Exit(34.I64))
	}
	if mode == "recover" {
		recovered = match Jobs.claim!(db, at(31), Duration.millis(30)) ? |_| Exit(35.I64) {
			Claimed(lease) if lease.details().id == "killed" and lease.details().attempt == 2 => Store.advance!(db, lease, Complete, at(32)) ? |_| Exit(36.I64)
			_ => return Err(Exit(37.I64))
		}
		if recovered != Committed {
			return Err(Exit(39.I64))
		}
		return Err(Exit(0.I64))
	}
	_ = Store.submit!(db, { owner: "default", order: "fence" }, at(10)) ? |_| Exit(3.I64)
	a = claimed!(db, 10, 40, 4)?
	if !idle!(db, 39, 69, 5)? {
		return Err(Exit(6.I64))
	}
	c = claimed!(db, 40, 70, 7)?
	if a.details().generation >= c.details().generation or c.details().attempt != 2 {
		return Err(Exit(10.I64))
	}
	if (Store.advance!(db, a, Fail("stale"), at(41)) ? |_| Exit(8.I64)) != LostLease {
		return Err(Exit(38.I64))
	}
	if (Store.advance!(db, c, SleepUntil("confirm", at(60)), at(41)) ? |_| Exit(9.I64)) != Committed {
		return Err(Exit(39.I64))
	}
	if (Store.advance!(db, c, SleepUntil("confirm", at(60)), at(42)) ? |_| Exit(43.I64)) != LostLease {
		return Err(Exit(45.I64))
	}
	events = Store.events!(db, { owner: "default", order: "fence" }) ? |_| Exit(11.I64)
	if events.map(|e| e.stage) != ["submitted", "confirm"] {
		return Err(Exit(12.I64))
	}
	if !idle!(db, 59, 89, 16)? {
		return Err(Exit(17.I64))
	}
	last = claimed!(db, 60, 90, 13)?
	broken = Jobs.commit!(db, last, { next: Complete, writes: [Sql("INSERT INTO confirmations VALUES('fence')"), Sql("INSERT INTO missing_table VALUES('{}')")] }, at(61), Jobs.default_policy)
	match broken {
		Err(Storage(_)) => {}
		_ => return Err(Exit(46.I64))
	}
	if (Store.advance!(db, last, WaitFor({ signal: "approval", then: "pack" }), at(61)) ? |_| Exit(14.I64)) != Committed {
		return Err(Exit(39.I64))
	}
	if !idle!(db, 1000, 1030, 18)? {
		return Err(Exit(19.I64))
	}
	for signal in ["approval", "approval", "received"] {
		if (Jobs.signal!(db, { job: "fence", signal }) ? |_| Exit(20.I64)) != Sent {
			return Err(Exit(20.I64))
		}
	}
	if (Jobs.signal!(db, { job: "nobody", signal: "approval" }) ? |_| Exit(20.I64)) != Missing {
		return Err(Exit(48.I64))
	}
	after = claimed!(db, 1001, 1031, 21)?
	if after.details().stage != "pack" {
		return Err(Exit(23.I64))
	}
	if (Store.advance!(db, after, WaitFor({ signal: "received", then: "archive" }), at(1002)) ? |_| Exit(22.I64)) != Committed {
		return Err(Exit(39.I64))
	}
	early_signal = claimed!(db, 1003, 1033, 24)?
	if early_signal.details().stage != "archive" {
		return Err(Exit(26.I64))
	}
	archived = Jobs.commit!(db, early_signal, { next: Complete, writes: [Sql("INSERT INTO confirmations VALUES('fence')")] }, at(1004), Jobs.default_policy) ? |_| Exit(25.I64)
	if archived != Committed {
		return Err(Exit(39.I64))
	}
	_ = Jobs.add!(db, Workflow.new(access, { id: "access", stage: Review, input: "" })) ? |_| Exit(51.I64)
	run_once!(db, Jobs.now!())?
	failed = info!(db, "access")?
	if failed.state != Failed or failed.error != Some("not approved") {
		return Err(Exit(55.I64))
	}
	Sqlite.execute!({ db, query: "CREATE TABLE approvals (id TEXT PRIMARY KEY)", params: {} }) ? |_| Exit(56.I64)
	Sqlite.execute!({ db, query: "INSERT INTO approvals VALUES ('access')", params: {} }) ? |_| Exit(56.I64)
	first = Jobs.retry!(db, "access") ? |_| Exit(56.I64)
	duplicate = Jobs.retry!(db, "access") ? |_| Exit(57.I64)
	if !first or duplicate {
		return Err(Exit(58.I64))
	}
	run_once!(db, Jobs.now!())?
	run_once!(db, Jobs.now!())?
	done = info!(db, "access")?
	if done.state != Complete or done.stage != "approved" {
		return Err(Exit(60.I64))
	}
	Err(Exit(0.I64))
}

at : I64 -> Instant
at = |ms| Instant.from_unix_millis(ms)

claimed! : Sqlite.Db, I64, I64, I64 => Try(Jobs.Lease, [Exit(I64)])
claimed! = |db, now, until, code| match Jobs.claim!(db, at(now), Duration.millis(until - now)) ? |_| Exit(code) {
	Claimed(lease) => Ok(lease)
	Idle => Err(Exit(code + 100))
}

info! : Sqlite.Db, Str => Try(Jobs.Info, [Exit(I64)])
info! = |db, id| match Jobs.find!(db, Jobs.Id.parse(id) ? |_| Exit(54.I64)) ? |_| Exit(54.I64) {
	Found(row) => Ok(row)
	Missing => Err(Exit(54.I64))
}

run_once! : Sqlite.Db, Instant => Try({}, [Exit(I64)])
run_once! = |db, now| match Runner.step!(Runner.defaults, db, || now, |job| Workflow.run!(access, job, review!(db))) {
	Ok(Ran(_, Committed)) => Ok({})
	other => Err(Exit(if (other == Ok(Idle)) 52 else 53))
}

respond! = |_req, _ctx| Ok(Server.respond(Res.new(404).to_response()))

shutdown! = |_reason, _ctx| Ok({})

Phase : [Review, Approved]

access : Workflow.Definition(Phase)
access = {
	decode: |s| match s {
		"review" => Ok(Review)
		"approved" => Ok(Approved)
		_ => Err(UnknownStage)
	},
	encode: |phase| match phase {
		Review => "review"
		Approved => "approved"
	},
}

review! : Sqlite.Db => (Phase, Jobs.Job => Workflow.Step(Phase))
review! = |db| |phase, job| match phase {
	Approved => { next: Complete, writes: [] }
	Review => {
		rows : Try(List({ id : Str }), _)
		rows = Sqlite.query_many!({ db, query: "SELECT id FROM approvals WHERE id=:id", params: { id: job.id.to_str() }, limits: Sqlite.default_query_limits })
		match rows {
			Ok([_, ..]) => { next: Continue(Approved), writes: [] }
			_ => { next: Fail("not approved"), writes: [] }
		}
	}
}

idle! : Sqlite.Db, I64, I64, I64 => Try(Bool, [Exit(I64)])
idle! = |db, now, until, code| match Jobs.claim!(db, at(now), Duration.millis(until - now)) ? |_| Exit(code) {
	Claimed(_) => Ok(False)
	Idle => Ok(True)
}
