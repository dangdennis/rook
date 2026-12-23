import pf.Cmd
import pf.Monotonic
import pf.Duration
import pf.OsStr
import pf.Sleep
import Check
import Client
import Server
import Tool

Jobs :: [].{
	run! : Str, Str => Try({}, Str)
	run! = |binary, probe| Tool.scratch!(
		|dir| {
			output = Server.run!(probe, [], [("ROOK_DB", "${dir}/probe.sqlite")], 60)?
			Check.that!("the rook-jobs probe passes", output.status == Exited(0), "${Str.inspect(output.status)}\n${Str.from_utf8_lossy(output.stdout_bytes)}${Str.from_utf8_lossy(output.stderr_bytes)}")?
			db = "${dir}/jobs.sqlite"
			Server.with!(binary, [("ROOK_DB", db), ("ROOK_JOBS_MS", "60000"), ("ROOK_STEP_MS", "350")], woken!)?
			cases!(binary, db)
		},
	)
}

Status : { state : Str, stage : Str, attempt : I64, error : Str, steps : List(Str), calls : List({ total : I64, overlaps : I64 }) }

status! : U16, Str => Try(Status, Str)
status! = |port, name| {
	reply = Client.get!(port, "/jobs/${name}")?
	parsed : Try(Status, _)
	parsed = Json.parse(reply.body)
	parsed.map_err(|_| "GET /jobs/${name}: HTTP ${reply.status.to_str()} ${reply.body}")
}

until! : U16, Str, U64, (Status -> Bool) => Try(Status, Str)
until! = |port, name, seconds, done| {
	started = Monotonic.now!()
	var $seen = status!(port, name)?
	while !done($seen) {
		if Monotonic.elapsed!(started).is_gt(Duration.seconds(seconds)) {
			return Err("Job ${name} did not get there within ${seconds.to_str()} s: ${Str.inspect($seen)}")
		}
		Sleep.millis!(50) ? |_| "Interrupted"
		$seen = status!(port, name)?
	}
	Ok($seen)
}

calls : Status -> { total : I64, overlaps : I64 }
calls = |job| job.calls.first() ?? { total: 0, overlaps: -1 }

post! : U16, Str => Try(U16, Str)
post! = |port, path| Client.status!(port, "POST", path, "", [])

woken! : U16 => Try({}, Str)
woken! = |port| {
	route = "/_rook/jobs"
	Check.that!("the runner's route without the secret is 404", Client.status!(port, "POST", route, "", [])? == 404, "")?
	Check.that!("the runner's route with a wrong secret is 404", Client.status!(port, "POST", route, "", [("X-Rook-Background", Str.repeat("0", 64))])? == 404, "")?
	Check.that!("the runner's route answers POST only", Client.status!(port, "GET", route, "", [])? == 405, "")?
	Check.that!("POST /jobs/one adds a job", post!(port, "/jobs/one")? == 202, "")?
	Check.that!("POST /jobs/two adds a job", post!(port, "/jobs/two")? == 202, "")?
	Check.that!("adding /jobs/one again finds it", post!(port, "/jobs/one")? == 200, "")?
	one = until!(port, "one", 20, |job| job.state == "complete")?
	two = until!(port, "two", 20, |job| job.state == "complete")?
	Check.say!("ok - wakes finished both jobs long before the one-minute interval")?
	Check.that!("each job's steps committed once", one.steps == ["fetch", "store"] and two.steps == ["fetch", "store"], Str.inspect((one, two)))?
	Check.that!("calls never overlap", calls(two).overlaps == 0, Str.inspect(calls(two)))?
	health = Client.get!(port, "/health")?
	Check.that!("the server still answers", health.body == "ok", Str.inspect(health))
}

cases! : Str, Str => Try({}, Str)
cases! = |binary, db| {
	env = [("ROOK_DB", db), ("ROOK_JOBS_MS", "100"), ("ROOK_BACKOFF_MS", "100"), ("ROOK_BEAT_MS", "1000")]
	server = Server.start!(binary, env)?
	match operate!(server.port) {
		Ok({}) => {
			(ended, log) = exit!(server.child)
			Check.that!("the host drains and exits with 143 on SIGTERM", ended == Ended(Exited(143)), "${Str.inspect(ended)}\n${log}")?
			Check.say!("Passed rook-jobs: probe, wakes, retries, failures, operator retry, signals, cancel, schedules and a clean shutdown.")
		}
		Err(message) => {
			log = Server.stop!(server)
			Err("${message}\n--- ${binary} printed:\n${log}")
		}
	}
}

operate! : U16 => Try({}, Str)
operate! = |port| {
	for name in ["flaky-a", "doomed-a", "wait-a", "doomed-b"] {
		Check.that!("POST /jobs/${name} adds a job", post!(port, "/jobs/${name}")? == 202, "")?
	}
	flaky = until!(port, "flaky-a", 10, |job| job.state == "complete")?
	Check.that!("a flaky job completes on its second try", flaky.steps == ["fetch", "store"] and flaky.error == "", Str.inspect(flaky))?

	doomed = until!(port, "doomed-a", 10, |job| job.state == "failed")?
	Check.that!("a doomed job fails after three tries with its error", doomed.attempt == 3 and doomed.error == "doomed to fail, try 3", Str.inspect(doomed))?
	failed = Client.get!(port, "/failed")?
	Check.that!("the failed list shows it with its error", failed.body.contains("\"id\":\"doomed-a\"") and failed.body.contains("doomed to fail, try 3"), failed.body)?
	Check.that!("an operator retries it", post!(port, "/retry/doomed-a")? == 204, "")?
	again = until!(port, "doomed-a", 10, |job| job.state == "failed")?
	Check.that!("and it runs its three tries again", again.attempt == 3, Str.inspect(again))?
	Check.that!("a job that has not failed cannot be retried", post!(port, "/retry/flaky-a")? == 409, "")?

	Check.that!("cancelling a job stops it", post!(port, "/cancel/doomed-b")? == 204, "")?
	Sleep.millis!(400) ? |_| "Interrupted"
	cancelled = status!(port, "doomed-b")?
	Check.that!("and it stays cancelled", cancelled.state == "cancelled", Str.inspect(cancelled))?

	waiting = until!(port, "wait-a", 10, |job| job.stage == "store")?
	Sleep.millis!(400) ? |_| "Interrupted"
	still = status!(port, "wait-a")?
	Check.that!("a waiting job does not run before its signal", waiting.state == "pending" and still.state == "pending" and still.steps == ["fetch"], Str.inspect(still))?
	Check.that!("a signal to a missing job is 404", post!(port, "/signal/nobody")? == 404, "")?
	Check.that!("the signal is accepted", post!(port, "/signal/wait-a")? == 204, "")?
	signalled = until!(port, "wait-a", 10, |job| job.state == "complete")?
	Check.that!("and the job finishes", signalled.steps == ["fetch", "store"], Str.inspect(signalled))?

	Server.wait_for!(
		10,
		"a scheduled beat job",
		|| {
			reply = Client.get!(port, "/counts")?
			counts : Try(List({ state : Str, stage : Str, total : I64 }), _)
			counts = Json.parse(reply.body)
			match counts {
				Ok(rows) => Ok(rows.any(|row| row.state == "complete" and row.stage == "beat" and row.total >= 1))
				Err(_) => Err("GET /counts: HTTP ${reply.status.to_str()} ${reply.body}")
			}
		},
	)?
	Check.say!("ok - the schedule added and ran its job")
}

exit! : Cmd.Child => ([Ended(Cmd.ExitStatus), Unwatched(Str), StillRunning], Str)
exit! = |child| {
	_ = Cmd.new("kill").args(["-TERM", OsStr.from_str(child.pid().to_str())]).stdout(Null).stderr(Null).run!()
	started = Monotonic.now!()
	while Monotonic.elapsed!(started).is_lt(Duration.seconds(8)) {
		match child.poll!() {
			Ok(Finished(output)) => {
				return (Ended(output.status), Str.from_utf8_lossy(output.stdout_bytes))
			}
			Ok(Running) => {}
			Err(err) => {
				return (Unwatched(Str.inspect(err)), "")
			}
		}
		_ = Sleep.millis!(10)
	}
	(StillRunning, Server.halt!(child, 0))
}
