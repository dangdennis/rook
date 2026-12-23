import pf.Cmd
import pf.Duration
import pf.Env
import pf.Monotonic
import pf.OsStr
import pf.Sleep
import Check
import Psql
import Tool
import Value
import Verify

Postgres :: [].{
	run! : Str, Str => Try({}, Str)
	run! = |counter, probe| {
		Verify.counter!(counter, [("ROOK_BACKEND", "postgres")])?
		probe!(probe)
	}
}

Call : { mode : Str, name : Str, key : Str, value : Str, success : Bool }

call : Str -> Call
call = |mode| { mode, name: "O'Brien \\ and 测试", key: "a", value: "2", success: Bool.True }

probe! = |relative| {
	cwd = Env.cwd!() ? |_| "No working directory"
	program = if (relative.starts_with("/")) relative else "${cwd.display()}/${relative}"
	schema = "rook_test_${Tool.random_hex!(2)?}"
	sql! = |text| Psql.query!([("PGOPTIONS", "-c search_path=${schema}")], text)
	_ = sql!("CREATE SCHEMA ${schema}")?
	result = checks!(program, schema, sql!)
	dropped = sql!("DROP SCHEMA ${schema} CASCADE")
	match (result, dropped) {
		(Err(message), _) => Err(message)
		(Ok(_), Err(message)) => Err(message)
		(Ok(_), Ok(_)) => Ok({})
	}
}

checks! = |program, schema, sql!| {
	command! = |given| probe_command!(program, schema, given)
	invoke! = |given| finish(given, command!(given).timeout(Duration.seconds(15)).run!())
	all! = |calls, width| {
		var $replies = []
		for group in calls.chunks_of(width) {
			var $children = []
			for given in group {
				child = command!(given).timeout(Duration.seconds(15)).spawn!() ? |err| "Cannot start the probe: ${Str.inspect(err)}"
				$children = $children.append((given, child))
			}
			for (given, child) in $children {
				$replies = $replies.append(finish(given, child.wait!())?)
			}
		}
		Ok($replies)
	}

	migrated = all!(List.repeat(call("migrate"), 8), 8)?
	Check.that!("eight concurrent migrations all succeed", migrated == List.repeat("migrated", 8), Str.inspect(migrated))?
	Check.that!("typed columns survive delimiters, newlines, and field reordering", invoke!(call("typed"))? == "typed", "")?
	Check.that!("a decoder failure after RETURNING reports commit", invoke!({ ..call("committed"), success: Bool.False })? == "Committed(UnexpectedOutput)", "")?
	Check.that!("the implicit insert committed", sql!("SELECT value FROM counters WHERE name = 'committed'")? == "9", "")?
	Check.that!("a native output error before explicit commit reports the limit", invoke!({ ..call("rollback-limit"), success: Bool.False })? == "OutputLimit", "")?
	Check.that!("the explicit insert rolled back", sql!("SELECT count(*) FROM counters WHERE name = 'limited'")? == "0", "")?
	replies = all!(List.repeat(call("apply"), 12), 8)?
	Check.that!("of twelve concurrent applies one applies and eleven replay", replies.count_if(|r| r == "applied:2") == 1 and replies.count_if(|r| r == "replayed:2") == 11, Str.inspect(replies))?
	Check.that!("a reused key with another value conflicts", invoke!({ ..call("apply"), value: "8" })? == "conflict", "")?
	Check.that!("the value reads back as a typed row", json_is(invoke!(call("read"))?, "[{\"value\": 2}]"), "")?
	Check.that!("a second key adds", invoke!({ ..call("apply"), key: "b", value: "5" })? == "applied:7", "")?
	Check.that!("the first key replays", invoke!(call("apply"))? == "replayed:2", "")?
	for (mode, expected) in [
		("deferred", "Database(\"23505\")"),
		("custom-error", "Database(\"X9001\")"),
		("control", "InvalidInput"),
		("oversized", "InvalidInput"),
		("unknown-commit", "CommitUnknown"),
	] {
		Check.that!("${mode} fails with ${expected}", invoke!({ ..call(mode), success: Bool.False })? == expected, "")?
	}
	Check.that!("a failing transaction rolls back with 22012", invoke!({ ..call("fail"), name: "rollback", success: Bool.False })? == "Database(\"22012\")", "")?
	Check.that!("and leaves nothing", json_is(invoke!({ ..call("read"), name: "rollback" })?, "[]"), "")?
	interrupted!(program, schema, sql!)?
	Check.that!("the interrupted transaction left nothing", json_is(invoke!({ ..call("read"), name: "interrupted" })?, "[]"), "")?
	for (mode, expected) in [("row-limit", "Committed(OutputLimit)"), ("missing", "Database(\"P0001\")"), ("drift", "Database(\"P0001\")")] {
		Check.that!("${mode} fails with ${expected}", invoke!({ ..call(mode), success: Bool.False })? == expected, "")?
	}
	Check.that!("migrating again is a no-op", invoke!(call("migrate"))? == "migrated", "")?
	largest = "9223372036854775807"
	Check.that!("the largest I64 round-trips", invoke!({ ..call("apply"), name: "limit", value: largest })? == "applied:${largest}", "")?
	Check.that!("adding to it overflows with 22003", invoke!({ ..call("apply"), name: "limit", key: "overflow", success: Bool.False })? == "Database(\"22003\")", "")?
	Check.that!("the overflow recorded no step", sql!("SELECT count(*) FROM rook_steps WHERE step = 'overflow'")? == "0", "")?
	Check.that!("the limit reads back", json_is(invoke!({ ..call("read"), name: "limit" })?, "[{\"value\": ${largest}}]"), "")?
	Check.that!("two migrations are recorded", sql!("SELECT count(*) FROM rook_migrations")? == "2", "")?
	Check.that!("a failing large migration fails with 22012", invoke!({ ..call("large-fail"), success: Bool.False })? == "Database(\"22012\")", "")?
	Check.that!("and creates no table", sql!("SELECT to_regclass('large_test') IS NULL")? == "t", "")?
	Check.that!("or migration", sql!("SELECT count(*) FROM rook_migrations")? == "2", "")?
	_ = sql!("UPDATE rook_migration_uploads SET created_at=now() - interval '2 days'")?
	large = all!(List.repeat(call("large"), 2), 2)?
	Check.that!("two concurrent large migrations succeed", large == ["migrated", "migrated"], Str.inspect(large))?
	Check.that!("stale uploads are removed", sql!("SELECT count(*) FROM rook_migration_uploads")? == "0", "")?
	Check.that!("four migrations are recorded", sql!("SELECT count(*) FROM rook_migrations")? == "4", "")?
	Check.say!("PASS native PostgreSQL without a CLI on PATH, migration locking, replay race, conflict, parameter round trip, typed rows, interrupted transaction, rollback, overflow, missing and changed migration")
}

probe_command! = |program, schema, given| {
	inherited = Env.dict!().keep_if(|(name, _)| !["PSQL", "PATH", "PGOPTIONS", "MODE", "NAME", "KEY", "VALUE"].contains(name.display()))
	set = [("PGOPTIONS", "-c search_path=${schema}"), ("PATH", "/dev/null"), ("MODE", given.mode), ("NAME", given.name), ("KEY", given.key), ("VALUE", given.value)]
	Cmd.new(OsStr.from_str(program))
		.clear_envs()
		.envs(inherited)
		.envs(set.map(|(name, value)| (OsStr.from_str(name), OsStr.from_str(value))))
		.stdout(Capture)
		.stderr(Capture)
}

finish = |given, ran|
	match ran {
		Ok(output) => {
			printed = Str.from_utf8_lossy(output.stdout_bytes).trim()
			if (output.status == Exited(0)) == given.success {
				Ok(printed)
			} else {
				Err("not ok - ${given.mode} exited ${Str.inspect(output.status)}: ${printed} ${Str.from_utf8_lossy(output.stderr_bytes)}")
			}
		}
		Err(err) => Err("The probe in mode ${given.mode} failed to run: ${Str.inspect(err)}")
	}

interrupted! = |program, schema, sql!| {
	application = "rook_interrupt_${Tool.random_hex!(2)?}"
	given = { ..call("interrupt"), name: "interrupted", key: "b", value: "5" }
	child = probe_command!(program, schema, given).envs([(OsStr.from_str("PGAPPNAME"), OsStr.from_str(application))]).spawn!() ? |err| "Cannot start the probe: ${Str.inspect(err)}"
	terminated = terminate!(application, sql!)
	if terminated.is_err() {
		_ = child.kill!()
	}
	started = Monotonic.now!()
	var $output = Err(Running)
	while $output == Err(Running) and Monotonic.elapsed!(started).is_lt(Duration.seconds(10)) {
		$output = match child.poll!() {
			Ok(Finished(output)) => Ok(output)
			Ok(Running) => Err(Running)
			Err(_) => Err(Gone)
		}
		if $output == Err(Running) {
			_ = Sleep.millis!(10)
		}
	}
	match $output {
		Ok(_) => {}
		Err(_) => {
			_ = child.kill!()
			_ = child.wait!()
		}
	}
	_ = terminated?
	match $output {
		Ok(output) => {
			printed = Str.from_utf8_lossy(output.stdout_bytes).trim()
			Check.that!("the interrupted transaction reports it", printed == "Database(\"57P01\")" or printed == "Unavailable", printed)?
			Check.that!("and exits with a failure", output.status != Exited(0), Str.inspect(output.status))
		}
		Err(_) => Err("not ok - the interrupted probe did not exit")
	}
}

terminate! = |application, sql!| {
	var $tries = 0
	while $tries < 80 {
		pid = sql!("SELECT pid FROM pg_stat_activity WHERE application_name = '${application}' AND state='active' AND query = 'SELECT pg_sleep(10)'")?
		if !pid.is_empty() {
			return Check.that!("the backend in its second statement is terminated", sql!("SELECT pg_terminate_backend(${pid})")? == "t", pid)
		}
		Sleep.millis!(25) ? |_| "Interrupted"
		$tries = $tries + 1
	}
	Err("not ok - the transaction did not reach its second statement")
}

json_is : Str, Str -> Bool
json_is = |text, expected| Value.parses_as(text, expected)
