import pf.Cmd
import pf.Env
import pf.Monotonic
import pf.OsStr
import pf.Stdout
import Client
import Format
import Server

Bench :: [].{
	run! = |args| {
		options = parse(args, { rounds: 3, seconds: 3, connections: 32 })?
		Stdout.line!("In-process, per request (100,000 requests each):") ? |_| "Cannot write to stdout"
		for (case, label) in [("find", "route lookup"), ("handle", "dispatch: request, router, handler, response"), ("all", "dispatch with the edge and etag")] {
			started = Monotonic.now!()
			Cmd.new("./.build/rook-bench").args([OsStr.utf8(case), "100000"]).stdout(Null).call!() ? |err| ".build/rook-bench ${case} failed: ${Str.inspect(err)}"
			hundredths = (Monotonic.elapsed!(started).to_nanos() + 500_000) // 1_000_000
			Stdout.line!("  ${Format.left(label, 55)} ${Format.right(Format.fixed(hundredths, 2), 6)} µs") ? |_| "Cannot write to stdout"
		}

		if !Cmd.check_available!("wrk") {
			return Err("wrk is not installed; skipping the HTTP measurements.")
		}
		Server.require_free!(8000)?
		measured = Env.with_temp_dir!(|dir| http!(options, OsStr.utf8(dir.join("bench.db").display())))
		best = match measured {
			Ok(numbers) => numbers
			Err(CallbackErr(message)) => return Err(message)
			Err(_) => return Err("Cannot create or remove the scratch directory")
		}
		Stdout.line!("Over HTTP, requests per second (best of ${options.rounds.to_str()}, ${options.connections.to_str()} connections):") ? |_| "Cannot write to stdout"
		for ((label, _, path), rate) in servers.map2(best, |server, rate| (server, rate)) {
			Stdout.line!("  ${Format.left(label, 55)} ${Format.right(Format.thousands(rate), 9)}  ${path}") ? |_| "Cannot write to stdout"
		}
		Ok({})
	}
}

servers = [
	("Plain basic-webserver (no framework)", "./.build/plain", "/"),
	("Rook hello: 5 middleware, text", "./.build/hello", "/"),
	("Rook todo: JSON list from SQLite", "./.build/todo", "/api/todos"),
	("Rook todo: HTML page, session, CSRF, SQLite", "./.build/todo", "/"),
]

http! = |options, database| {
	seed = Server.start!(serve(database, "./.build/todo"), "http://127.0.0.1:8000/api/todos")?
	seeded = seed_todos!()
	_ = Server.stop!(seed)
	seeded?
	var $best = servers.map(|_| 0.U64)
	var $round = 0
	while $round < options.rounds {
		var $rates = []
		for (_, binary, path) in servers {
			$rates = $rates.append(measure!(options, database, binary, path)?)
		}
		$best = $best.map2($rates, |best, rate| best.max(rate))
		$round = $round + 1
	}
	Ok($best)
}

seed_todos! = || {
	var $count = 0
	while $count < 10 {
		_ = Client.call!(POST, "/api/todos", "{\"title\": \"task ${$count.to_str()}\"}", [])?
		$count = $count + 1
	}
	Ok({})
}

serve = |database, binary|
	Cmd.new(OsStr.utf8(binary))
		.env("TODO_DB", database)
		.env("TODO_SECRET", OsStr.utf8(Str.repeat("ab", 32)))
		.stdout(Null)
		.stderr(Null)

measure! = |options, database, binary, path| {
	url = "http://127.0.0.1:8000${path}"
	server = Server.start!(serve(database, binary), url)?
	environment = Env.dict!().keep_if(|(name, _)| !name.display().with_ascii_lowercased().contains("proxy"))
	result = Cmd.new("wrk")
		.args(["-t2", OsStr.utf8("-c${options.connections.to_str()}"), OsStr.utf8("-d${options.seconds.to_str()}s"), OsStr.utf8(url)])
		.clear_envs()
		.envs(environment)
		.capture!()
	_ = Server.stop!(server)
	output = result ? |err| "wrk failed: ${Str.inspect(err)}"
	line = output.split_on("\n").find_first(|l| l.starts_with("Requests/sec")) ? |_| "wrk printed no Requests/sec:\n${output}"
	rate = line.drop_prefix("Requests/sec:").trim()
	(whole, fraction) = match rate.split_first(".") {
		Ok({ before, after }) => (before, after)
		Err(_) => (rate, "")
	}
	count = U64.from_str(whole) ? |_| "Cannot read ${rate}"
	Ok(if ((fraction.to_utf8().first() ?? '0') >= '5') count + 1 else count)
}

parse = |args, options|
	match args {
		[] => Ok(options)
		["--rounds", value, .. as rest] => parse(rest, { ..options, rounds: U64.from_str(value) ? |_| "--rounds takes a whole number" })
		["--seconds", value, .. as rest] => parse(rest, { ..options, seconds: U64.from_str(value) ? |_| "--seconds takes a whole number" })
		["--connections", value, .. as rest] => parse(rest, { ..options, connections: U64.from_str(value) ? |_| "--connections takes a whole number" })
		[other, ..] => Err("Unknown option ${other}")
	}
