import pf.Cmd
import pf.Duration
import pf.Env
import pf.Monotonic
import pf.OsStr
import pf.Path
import pf.Random
import pf.Sleep
import pf.Stdout
import Check

DbosVerify :: [].{
	run! : Str, Str => Try({}, Str)
	run! = |probe, worker| {
		dbos = { probe: absolute!(probe)?, worker: absolute!(worker)?, env: environment!()? }
		command(dbos, dbos.worker, ["init"]).timeout(Duration.seconds(30)).stdout(Inherit).call!() ? |err| "The worker's init failed: ${Str.inspect(err)}"
		id = "rook-${random_id!()?}"
		Check.that!("an unknown workflow is Missing", probe!(dbos, "status", id, 7, "received")? == "Missing", id)?
		for _ in 0.U64..<2 {
			Check.that!("enqueue answers enqueued", probe!(dbos, "enqueue", id, 7, "received")? == "enqueued", id)?
			Check.that!("send answers sent", probe!(dbos, "send", id, 7, "received")? == "sent", id)?
		}
		Check.that!("the workflow waits Enqueued for a worker", probe!(dbos, "status", id, 7, "received")? == "Enqueued", id)?
		child = start_worker!(dbos)?
		completed = complete!(dbos, child, id)
		both(completed, stop_worker!(child))?
		recover!(dbos)
	}
}

Dbos : { probe : Str, worker : Str, env : List((Str, Str)) }

complete! : Dbos, Cmd.Child, Str => Try({}, Str)
complete! = |dbos, child, id| {
	started = Monotonic.now!()
	var $status = probe!(dbos, "status", id, 7, "received")?
	while $status != "Succeeded" {
		if child.poll!() != Ok(Running) or Monotonic.elapsed!(started).is_gt(Duration.seconds(30)) {
			return Err("Rust SDK worker did not complete the workflow (last status ${$status})")
		}
		Sleep.millis!(100) ? |_| "Interrupted"
		$status = probe!(dbos, "status", id, 7, "received")?
	}
	Check.that!("the worker completes the workflow", True, "")?
	counts = psql!(dbos, [("id", id)], "SELECT count(*), count(*) FILTER (WHERE consumed) FROM dbos.notifications WHERE destination_uuid = :'id';")?
	Check.that!("the workflow kept one message and consumed it", counts == "1\t1", counts)
}

Workflow : { id : Str, value : U64, ack : Str }

Checkpoint : { id : Str, status : Str, attempt : U64, output : Str }

recover! : Dbos => Try({}, Str)
recover! = |dbos| {
	prefix = "recover-${random_id!()?}"
	var $workflows = []
	for n in 0.U64..<24 {
		id = "${prefix}-${n.to_str()}"
		$workflows = $workflows.append({ id, value: n + 101, ack: "accepted-${id}" })
	}
	workflows = $workflows
	first_two = workflows.take_first(2)
	for w in first_two {
		Check.that!("enqueue ${w.id}", probe!(dbos, "enqueue", w.id, w.value, "received")? == "enqueued", w.id)?
	}
	worker = start_worker!(dbos)?
	parked = park!(dbos, worker, workflows, first_two)
	(before, initial_threads, parked_threads) = both(parked, stop_worker!(worker))?

	later = workflows.drop_first(1)
	for w in later.fold([], |reversed, w| [w].concat(reversed)) {
		Check.that!("send ${w.id}", probe!(dbos, "send", w.id, 7, w.ack)? == "sent", w.id)?
	}
	restarted = start_worker!(dbos)?
	finished = finish!(dbos, restarted, workflows, later)
	after = both(finished, stop_worker!(restarted))?
	for w in workflows {
		was = before.find_first(|c| c.id == w.id) ? |_| "No checkpoint for ${w.id} before the crash"
		now = after.find_first(|c| c.id == w.id) ? |_| "No checkpoint for ${w.id} after recovery"
		Check.that!("${w.id} was recovered", now.attempt > was.attempt, "${Str.inspect(was)} then ${Str.inspect(now)}")?
		Check.that!("${w.id} returned its value and message", now.output == "[${w.value.to_str()}, \"${w.ack}\"]", Str.inspect(now))?
	}
	Stdout.line!("Recovered ${workflows.len().to_str()} independent workflows with distinct outputs. Worker threads grew from ${initial_threads.to_str()} to ${parked_threads.to_str()} while waiting.") ? |_| "Cannot write to stdout"
	Ok({})
}

park! : Dbos, Cmd.Child, List(Workflow), List(Workflow) => Try((List(Checkpoint), U64, U64), Str)
park! = |dbos, worker, workflows, first_two| {
	_ = wait_for!(worker, first_two, "PENDING")?
	initial_threads = thread_count!(worker)?
	for w in workflows.drop_first(2) {
		Check.that!("enqueue ${w.id}", probe!(dbos, "enqueue", w.id, w.value, "received")? == "enqueued", w.id)?
	}
	before = wait_for!(worker, workflows, "PENDING")?
	parked_threads = thread_count!(worker)?
	Check.that!("parked workflows hold no thread apiece", parked_threads <= initial_threads + 8, "${initial_threads.to_str()} threads, then ${parked_threads.to_str()}")?
	worker.kill!() ? |err| "Cannot kill the worker: ${Str.inspect(err)}"
	_ = worker.wait!()
	Ok((before, initial_threads, parked_threads))
}

finish! : Dbos, Cmd.Child, List(Workflow), List(Workflow) => Try(List(Checkpoint), Str)
finish! = |dbos, worker, workflows, later| {
	done = wait_for!(worker, later, "SUCCESS")?
	withheld = workflows.first() ? |_| "No workflows"
	Check.that!("the withheld workflow is still Pending", probe!(dbos, "status", withheld.id, 7, "received")? == "Pending", withheld.id)?
	Check.that!("send ${withheld.id}", probe!(dbos, "send", withheld.id, 7, withheld.ack)? == "sent", withheld.id)?
	last = wait_for!(worker, [withheld], "SUCCESS")?
	Ok(done.concat(last))
}

wait_for! : Cmd.Child, List(Workflow), Str => Try(List(Checkpoint), Str)
wait_for! = |worker, workflows, status| {
	started = Monotonic.now!()
	var $rows = []
	while Monotonic.elapsed!(started).is_lt(Duration.seconds(45)) {
		if worker.poll!() != Ok(Running) {
			return Err("Worker stopped before ${status}")
		}
		$rows = checkpoints!(workflows.map(|w| w.id))?
		if $rows.len() == workflows.len() and $rows.all(|row| row.status == status) {
			return Ok($rows)
		}
		Sleep.millis!(100) ? |_| "Interrupted"
	}
	Err("Expected ${status} for ${Str.inspect(workflows.map(|w| w.id))}, saw ${Str.inspect($rows)}")
}

checkpoints! : List(Str) => Try(List(Checkpoint), Str)
checkpoints! = |ids| {
	text = psql!(
		{ probe: "", worker: "", env: [] },
		[("ids", Str.join_with(ids, ","))],
		\\SELECT w.workflow_uuid, w.status, w.recovery_attempts, coalesce(result.output::jsonb::text, 'null')
		\\FROM dbos.workflow_status w JOIN dbos.workflow_events e USING (workflow_uuid)
		\\LEFT JOIN dbos.workflow_output result USING (workflow_uuid)
		\\WHERE w.workflow_uuid = ANY (string_to_array(:'ids', ',')) AND e.key = 'ready';
	)?
	var $rows = []
	for line in text.split_on("\n") {
		if !line.is_empty() {
			match line.split_on("\t") {
				[id, status, attempts, output] => {
					attempt = U64.from_str(attempts) ? |_| "Bad recovery_attempts in ${line}"
					$rows = $rows.append({ id, status, attempt, output })
				}
				_ => return Err("Unexpected checkpoint row: ${line}")
			}
		}
	}
	Ok($rows)
}

psql! : Dbos, List((Str, Str)), Str => Try(Str, Str)
psql! = |dbos, variables, sql| {
	program = Env.var_str!("PSQL") ?? "psql"
	args = variables.fold(["-XqAt", "-F", "\t", "-v", "ON_ERROR_STOP=1"], |acc, (name, value)| acc.concat(["-v", "${name}=${value}"]))
	output = command(dbos, program, args).stdin(Bytes(sql.to_utf8())).timeout(Duration.seconds(5)).capture!() ? |err| "psql failed: ${Str.inspect(err)}"
	Ok(output.trim())
}

probe! : Dbos, Str, Str, U64, Str => Try(Str, Str)
probe! = |dbos, mode, id, value, ack| {
	output =
		command(dbos, dbos.probe, [])
			.envs([("ROOK_DBOS_PROBE", mode), ("ROOK_DBOS_ID", id), ("ROOK_DBOS_VALUE", value.to_str()), ("ROOK_DBOS_ACK", ack)].map(os_pair))
			.timeout(Duration.seconds(20))
			.capture!() ? |err| "The probe (${mode} ${id}) failed: ${Str.inspect(err)}"
	Ok(output.trim())
}

start_worker! : Dbos => Try(Cmd.Child, Str)
start_worker! = |dbos| command(dbos, dbos.worker, ["run"]).stdout(Inherit).spawn!().map_err(|err| "Cannot start the worker: ${Str.inspect(err)}")

stop_worker! : Cmd.Child => Try({}, Str)
stop_worker! = |child| {
	if child.poll!() != Ok(Running) {
		return Ok({})
	}
	_ = Cmd.new("kill").args(["-TERM", OsStr.from_str(child.pid().to_str())]).stdout(Null).stderr(Null).run!()
	started = Monotonic.now!()
	while child.poll!() == Ok(Running) {
		if Monotonic.elapsed!(started).is_gt(Duration.seconds(10)) {
			_ = child.kill!()
			_ = child.wait!()
			return Err("The worker did not stop within 10 seconds of SIGTERM")
		}
		Sleep.millis!(50) ? |_| "Interrupted"
	}
	Ok({})
}

thread_count! : Cmd.Child => Try(U64, Str)
thread_count! = |child| {
	pid = child.pid().to_str()
	match Path.list!(Path.unix("/proc/${pid}/task")) {
		Ok(tasks) => Ok(tasks.len())
		Err(_) => {
			lines = Cmd.new("ps").args(["-M", "-p", OsStr.from_str(pid)]).capture!() ? |err| "Cannot count the worker's threads: ${Str.inspect(err)}"
			Ok(lines.trim().split_on("\n").len() - 1)
		}
	}
}

command = |dbos, program, args|
	Cmd.new(OsStr.from_str(program)).args(args.map(OsStr.from_str)).envs(dbos.env.map(os_pair))

os_pair : (Str, Str) -> (OsStr, OsStr)
os_pair = |(name, value)| (OsStr.from_str(name), OsStr.from_str(value))

environment! : () => Try(List((Str, Str)), Str)
environment! = || {
	user = pg_var!("PGUSER")?
	password = pg_var!("PGPASSWORD")?
	host = pg_var!("PGHOST")?
	port = pg_var!("PGPORT")?
	database = pg_var!("PGDATABASE")?
	tls = "sslmode=${encode(pg_var!("PGSSLMODE")?, True)}&sslrootcert=${encode(pg_var!("PGSSLROOTCERT")?, True)}"
	url = "postgres://${encode(user, False)}:${encode(password, False)}@${host}:${port}/${database}?${tls}"
	version = Env.var_str!("DBOS__APPVERSION") ?? "rook-probe-v1"
	Ok([("DBOS__APPVERSION", version), ("DBOS_SYSTEM_DATABASE_URL", url)])
}

pg_var! : Str => Try(Str, Str)
pg_var! = |name| Env.var_str!(OsStr.from_str(name)).map_err(|_| "Set ${name}: run this under zig build repo -- pg-tls")

encode : Str, Bool -> Str
encode = |text, query| {
	hex = "0123456789ABCDEF".to_utf8()
	var $out = []
	for byte in text.to_utf8() {
		unreserved = (byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z') or (byte >= '0' and byte <= '9') or byte == '-' or byte == '.' or byte == '_' or byte == '~'
		if unreserved {
			$out = $out.append(byte)
		} else if query and byte == ' ' {
			$out = $out.append('+')
		} else {
			$out = $out.concat(['%', hex.get((byte // 16).to_u64()) ?? '0', hex.get((byte % 16).to_u64()) ?? '0'])
		}
	}
	Str.from_utf8_lossy($out)
}

random_id! : () => Try(Str, Str)
random_id! = || {
	high = Random.seed_u64!() ? |_| "No randomness"
	low = Random.seed_u64!() ? |_| "No randomness"
	Ok("${hex_u64(high)}${hex_u64(low)}")
}

hex_u64 : U64 -> Str
hex_u64 = |n| {
	digits = "0123456789abcdef".to_utf8()
	var $out = []
	var $rest = n
	for _ in 0.U64..<16 {
		$out = [digits.get($rest % 16) ?? '0'].concat($out)
		$rest = $rest // 16
	}
	Str.from_utf8_lossy($out)
}

both : Try(a, Str), Try({}, Str) -> Try(a, Str)
both = |a, b|
	match a {
		Err(message) => Err(message)
		Ok(value) => b.map_ok(|_| value)
	}

absolute! : Str => Try(Str, Str)
absolute! = |name| {
	path = Path.absolute!(Path.unix(name)) ? |_| "Cannot resolve ${name}"
	Ok(path.display())
}

expect encode("a b/c%", True) == "a+b%2Fc%25"
expect encode("a b", False) == "a%20b"
expect hex_u64(255) == "00000000000000ff"
