import pf.Env
import pf.Monotonic
import pf.OsStr
import pf.Path
import pf.Sleep
import pf.Sqlite
import Check
import Psql
import Server
import Tool

Dbos :: [].{
	run! : Str, Str, Str => Try({}, Str)
	run! = |worker, probe, counter| {
		live!(worker, probe)?
		recovery!(worker, probe, counter)
	}
}

live! = |worker, probe| {
	runs = (U64.from_str(Env.var_str!("ROOK_DBOS_PROBE_RUNS") ?? "2") ?? 2).max(2)
	id = "rook-${Tool.random_hex!(2)?}"
	env = [("ROOK_BACKEND", "sqlite"), ("ROOK_TEST_ID", id)]
	Tool.scratch!(
		|dir|
			with_worker!(
				worker,
				"run",
				env,
				"${dir}/worker.log",
				|_| {
					var $separate = []
					var $batched = []
					var $iteration = 0
					while $iteration < runs {
						order = if ($iteration % 2 == 0) ["separate", "batched"] else ["batched", "separate"]
						for mode in order {
							started = Monotonic.now!()
							output = Server.run!(probe, [], env.append(("ROOK_DBOS_BATCH", if (mode == "batched") "1" else "0")), 30)?
							nanos = Monotonic.elapsed!(started).to_nanos()
							printed = Str.from_utf8_lossy(output.stdout_bytes)
							if output.status != Exited(0) or !printed.contains("enqueued and signalled ${id}") {
								return Err("Roc probe failed: ${printed} ${Str.from_utf8_lossy(output.stderr_bytes)}")
							}
							if mode == "batched" {
								$batched = $batched.append(nanos)
							} else {
								$separate = $separate.append(nanos)
							}
						}
						$iteration = $iteration + 1
					}
					Check.that!("${(2 * runs).to_str()} Roc client invocations enqueue and signal one workflow", Bool.True, "")?
					Server.wait_for!(20, "workflow ${id} to finish", || Ok(["SUCCESS", "ERROR"].contains(status!(id)?)))?
					status = status!(id)?
					Check.that!("the workflow succeeds", status == "SUCCESS", status)?
					result = Tool.capture!(worker, ["result", id], "")?.trim()
					Check.that!("its result reads back through the DBOS client", result == "\"O'Brien: quoted ' value\"", result)?
					counts = system!("SELECT (SELECT COUNT(*) FROM dbos.workflow_status WHERE workflow_uuid = '${id}'), COUNT(*), COUNT(*) FILTER (WHERE consumed) FROM dbos.notifications WHERE destination_uuid = '${id}'")?
					Check.that!("one workflow row, one message sent and consumed", counts == "1|1|1", counts)?
					Check.say!("PASS ${(2 * runs).to_str()} Roc client invocations, one completed workflow, one consumed message")?
					Check.say!("{\"workload\": \"Fresh Roc process, enqueue + send with repeated IDs on loopback\", \"client\": {\"separate\": ${timings($separate)}, \"batched\": ${timings($batched)}}}")
				},
			),
	)
}

recovery! = |worker, probe, counter|
	Tool.scratch!(
		|dir| {
			id = "rook-${Tool.random_hex!(2)?}"
			attempts = "${dir}/deliveries"
			database = "${dir}/counter.sqlite"
			base = [("ROOK_BACKEND", "sqlite"), ("ROOK_DB", database), ("ROOK_TEST_ID", id), ("ROOK_TEST_WORKFLOW", "roc_increment"), ("ROOK_TEST_ARGS", "[7]"), ("ROOK_ATTEMPTS", attempts)]
			Server.with!(
				counter,
				base,
				|port| {
					env = base.append(("ROOK_PORT", port.to_str()))
					with_worker!(
						worker,
						"crash",
						env,
						"${dir}/first.log",
						|first| {
							output = Server.run!(probe, [], env, 30)?
							Check.that!("the Roc app enqueues roc_increment and signals it", output.status == Exited(0), Str.inspect(output))?
							exit = wait_exit!(first, 25)?
							Check.that!("the worker exits with 75 after the first delivery", exit == Exited(75), Str.inspect(exit))
						},
					)?
					with_worker!(
						worker,
						"run",
						env,
						"${dir}/second.log",
						|_| {
							Server.wait_for!(30, "workflow ${id} to succeed", || Ok(status!(id)? == "SUCCESS"))?
							result = Tool.capture!(worker, ["result", id], "")?.trim()
							Check.that!("a restarted worker recovers the workflow with result 7", result == "7", result)
						},
					)?
					deliveries = Tool.read!(attempts)?.split_on("\n").keep_if(|line| !line.is_empty())
					identical = match deliveries {
						[first, second] => first == second
						_ => Bool.False
					}
					Check.that!("the counter got two identical deliveries", identical, Str.inspect(deliveries))?
					total = number!(database, "SELECT value FROM counters WHERE name='dbos'")?
					Check.that!("and applied the increment once", total == 7, total.to_str())?
					steps = number!(database, "SELECT COUNT(*) FROM rook_steps")?
					Check.that!("in one recorded step", steps == 1, steps.to_str())
				},
			)?
			Check.say!("PASS killed and restarted official DBOS worker, two Roc deliveries, one committed increment of 7")
		},
	)

with_worker! = |worker, mode, env, log, work!| {
	child = Server.launch!(worker, [mode], env, log)?
	ready! = || {
		if (Tool.read!(log) ?? "").contains("Worker ready") {
			return Ok(Bool.True)
		}
		match child.poll!() {
			Ok(Running) => Ok(Bool.False)
			_ => Err("${worker} ${mode} exited before it was ready")
		}
	}
	result = match Server.wait_for!(30, "${worker} ${mode} to be ready", ready!) {
		Ok({}) => work!(child)
		Err(message) => Err(message)
	}
	_ = Server.halt!(child, 3)
	match result {
		Ok(value) => Ok(value)
		Err(message) => Err("${message}\n--- ${worker} ${mode} printed:\n${Tool.read!(log) ?? ""}")
	}
}

wait_exit! = |child, seconds| {
	started = Monotonic.now!()
	while Monotonic.elapsed!(started).to_nanos() <= seconds * 1_000_000_000 {
		match child.poll!() {
			Ok(Finished(output)) => {
				return Ok(output.status)
			}
			Ok(Running) => {}
			Err(err) => {
				return Err("The worker could not be watched: ${Str.inspect(err)}")
			}
		}
		Sleep.millis!(50) ? |_| "Interrupted"
	}
	Err("The worker was still running after ${seconds.to_str()} s")
}

status! = |id| system!("SELECT status FROM dbos.workflow_status WHERE workflow_uuid = '${id}'")

system! = |sql| {
	url = Env.var_str!("DBOS_SYSTEM_DATABASE_URL") ? |_| "Set DBOS_SYSTEM_DATABASE_URL, as zig build repo -- pg does"
	Psql.query_at!(url, sql)
}

number! : Str, Str => Try(I64, Str)
number! = |file, query| {
	db = Sqlite.open!(Path.from_os_str(OsStr.from_str(file)), {}) ? |err| "Cannot open ${file}: ${Str.inspect(err)}"
	value = db.query_one!(Sqlite.Query.new(query, []), Sqlite.Decoder.i64(0)) ? |err| "${query}: ${Str.inspect(err)}"
	db.close!() ? |err| "Cannot close ${file}: ${Str.inspect(err)}"
	Ok(value)
}

timings : List(U64) -> Str
timings = |samples| {
	sorted = samples.sort()
	n = sorted.len()
	percentiles = [50, 95, 99].map(|p| "\"p${p.to_str()}_ms\": ${millis(sorted.get(((n * p + 99) // 100).max(1) - 1) ?? 0)}")
	"{\"n\": ${n.to_str()}, ${Str.join_with(percentiles, ", ")}}"
}

millis : U64 -> Str
millis = |nanos| {
	micros = (nanos + 500) // 1000
	whole = micros // 1000
	fraction = micros % 1000
	digits = if (fraction < 10) "00${fraction.to_str()}" else if (fraction < 100) "0${fraction.to_str()}" else fraction.to_str()
	trimmed = Str.from_utf8_lossy(digits.to_utf8().drop_last(if (digits.ends_with("00")) 2 else if (digits.ends_with("0")) 1 else 0))
	"${whole.to_str()}.${if (trimmed.is_empty()) "0" else trimmed}"
}

expect millis(49_940_600) == "49.941"
expect millis(78_180_000) == "78.18"
expect millis(12_000_000) == "12.0"
expect millis(5_000) == "0.005"
expect timings([3_000_000, 1_000_000, 2_000_000]) == "{\"n\": 3, \"p50_ms\": 2.0, \"p95_ms\": 3.0, \"p99_ms\": 3.0}"
