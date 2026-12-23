import pf.Cmd
import pf.Duration
import pf.OsStr
import Check
import Client
import Server
import Tool
import Value

Orders :: [].{

	sqlite! : Str, Str, Str => Try({}, Str)
	sqlite! = |worker, probe, services|
		Tool.scratch!(
			|dir| {
				file = |name| [("ROOK_DB", "${dir}/${name}")]
				lease!(probe, file("order-probe.sqlite"))?
				crash!(probe, file("order-crash.sqlite"), dir)?
				optional!(services, file("services.sqlite"))?
				smoke!(worker, file("test.db"), dir)
			},
		)

	ssr! : Str, Str => Try({}, Str)
	ssr! = |worker, client|
		Tool.scratch!(
			|dir| {
				token = Tool.random_hex!(4)?
				mine = [("Authorization", "Bearer ${token}")]
				env = [
					("ROOK_DB", "${dir}/orders.sqlite"),
					("ROOK_WRITE_TOKEN", token),
					("ROOK_VIEW", "inertia"),
					("ROOK_REACT_SSR", "1"),
					("ROOK_ASSETS", "${client}/public"),
				]
				log = "${dir}/renderer.log"
				renderer =
					Server.command!("node", [".ssr.mjs"], [])
						.cwd(Tool.path(client))
						.stdout(File(Tool.path(log), Truncate, {}))
						.stderr(MergeWithStdout)
						.manage_tree(True)
						.spawn!() ? |err| "Cannot start the SSR renderer: ${Str.inspect(err)}"
				result = rendered!(worker, env, mine, renderer, log)
				_ = Server.halt!(renderer, 5)
				result
			},
		)
}

rendered! = |worker, env, mine, renderer, log| {
	Server.wait_for!(
		10,
		"the SSR renderer",
		|| {
			if renderer.poll!() != Ok(Running) {
				return Err("The SSR renderer exited: ${Tool.read!(log) ?? ""}")
			}
			Ok((Client.status!(13714, "GET", "/", "", []) ?? 0) == 404)
		},
	)?
	Server.with!(
		worker,
		env,
		|port| {
			Check.that!("an order is accepted", Client.status!(port, "POST", "/orders/ssr", "", mine)? == 202, "")?
			page = Client.request!(port, "GET", "/orders/ssr", "", mine)?
			Check.that!("the renderer renders the page", page.status == 200 and page.body.contains("<div id=app><main>") and page.body.contains("Refresh status"), page.body)?
			Check.that!("the page needs a principal", Client.status!(port, "GET", "/orders/ssr", "", [])? == 401, "")?
			stopped = Server.halt!(renderer, 5)
			fallback = Client.request!(port, "GET", "/orders/ssr", "", mine)?
			Check.that!("without the renderer the page is the empty shell", fallback.body.contains("<div id=app></div>"), "${fallback.body}\n--- the renderer printed:\n${stopped}")?
			Check.say!("Rendered the order page through the SSR renderer and fell back without it.")
		},
	)
}

passes! = |name, program, env| {
	output = Server.run!(program, [], env, 300)?
	Check.that!(name, output.status == Exited(0), "${Str.inspect(output.status)}\n${Str.from_utf8_lossy(output.stdout_bytes)}${Str.from_utf8_lossy(output.stderr_bytes)}")
}

lease! = |probe, env| passes!("the lease probe passes", probe, env)

optional! = |services, env| passes!("the optional services example passes", services, env)

crash! = |probe, env, dir| {
	log = "${dir}/abandon.log"
	child =
		Server.command!(probe, [], env.append(("ROOK_PROBE", "abandon")))
			.stdout(File(Tool.path(log), Truncate, {}))
			.stderr(Inherit)
			.spawn!() ? |err| "Cannot start ${probe}: ${Str.inspect(err)}"
	waited = Server.wait_for!(10, "the probe's claim", || Ok((Tool.read!(log) ?? "").contains("\n") or child.poll!() != Ok(Running)))
	_ = child.kill!()
	_ = child.wait!()
	waited?
	printed = Tool.read!(log)?
	first = match printed.split_first("\n") {
		Ok({ before, after: _ }) => before.trim()
		Err(_) => ""
	}
	Check.that!("the probe claims a job and prints so", first == "claimed", printed)?
	passes!("a fresh process recovers the claim of the killed one", probe, env.append(("ROOK_PROBE", "recover")))?
	Check.say!("Recovered committed claim after SIGKILL")
}

smoke! = |worker, base, dir| {
	assets = "${dir}/assets"
	Tool.mkdir!(assets)?
	Tool.write!("${assets}/app.js", "void 0;")?
	token = Tool.random_hex!(4)?
	other = Tool.random_hex!(4)?
	principals = ("ROOK_PRINCIPALS", "[{\"owner\":\"a\",\"token\":\"${token}\"},{\"owner\":\"b\",\"token\":\"${other}\"}]")
	env = base.concat([principals, ("ROOK_RUNNER", "off")])
	mine = [("Authorization", "Bearer ${token}")]
	theirs = [("Authorization", "Bearer ${other}")]
	Server.with!(worker, env, |port| web!(worker, env, port, mine, theirs))?
	inertia = env.concat([("ROOK_VIEW", "inertia"), ("ROOK_ASSETS", assets)])
	Server.with!(worker, inertia, |port| views!(port, mine, theirs))?
	Server.with!(worker, inertia.append(("ROOK_DEFER_EVENTS", "1")), |port| deferred!(port, mine, theirs))?
	Server.with!(worker, base.append(principals), |port| inline!(port, mine))
}

inline! = |port, mine| {
	Check.that!("an order is accepted", Client.status!(port, "POST", "/orders/inline", "", mine)? == 202, "")?
	Server.wait_for!(
		20,
		"the server's runner to finish the order",
		|| {
			page = Client.request!(port, "GET", "/orders/inline", "", mine)?
			Ok(page.body.contains("<li>complete</li>"))
		},
	)?
	Check.say!("ok - the server's own runner finished an order")
}

web! = |worker, env, port, mine, theirs| {
	status! = |method, path, headers| Client.status!(port, method, path, "", headers)
	Check.that!("a submission needs a principal", status!("POST", "/orders/denied", [])? == 401, "")?
	Check.that!("an order nobody submitted is 404", status!("GET", "/orders/denied", mine)? == 404, "")?
	submit = |id| { method: "POST", path: "/orders/${id}", body: "", headers: mine }
	replay = Client.all!(port, List.repeat(submit("one"), 4), 4)?.map_try(accepted)?
	var $loads = []
	var $n = 0.U64
	while $n < 20 {
		$loads = $loads.append(submit("load-${$n.to_str()}"))
		$n = $n + 1
	}
	samples = Client.all!(port, $loads, 4)?
	traces = samples.map_try(accepted)?
	Check.that!("four concurrent submissions of one order share one trace", distinct(replay).len() == 1, Str.inspect(replay))?
	Check.that!("twenty orders get twenty traces", distinct(traces).len() == 20, Str.inspect(traces))?
	latencies = samples.map(|reply| reply.micros).sort()
	Check.say!("20 accepted writes / concurrency 4: p50 ${hundredths(latencies.get(9) ?? 0)} ms, p95 ${hundredths(latencies.get(18) ?? 0)} ms")?
	Check.that!("another owner cannot read the order", status!("GET", "/orders/one", theirs)? == 404, "")?
	Check.that!("or visit it with Inertia", status!("GET", "/orders/one", merged(theirs, [("X-Inertia", "true")]))? == 404, "")?
	Check.that!("or resubmit it", status!("POST", "/orders/one", theirs)? == 404, "")?
	Check.that!("the owner reads it in its shop", status!("GET", "/shops/a/orders/one", mine)? == 200, "")?
	Check.that!("but not in another shop", status!("GET", "/shops/b/orders/one", mine)? == 404, "")?
	Check.that!("another owner does not find it in its shop", status!("GET", "/shops/b/orders/one", theirs)? == 404, "")?
	Check.that!("a shop's order needs a principal", status!("GET", "/shops/a/orders/one", [])? == 401, "")?

	outputs = workers!(worker, env)?
	events = outputs.join_map(|output| output.split_on("\n")).keep_if(|line| line.starts_with("{")).map_try(Value.parse)?
	claims = events.keep_if(|event| Value.text_at(event, ["event"]) == "claimed").map(step)
	checkpoints = events.keep_if(|event| Value.text_at(event, ["event"]) == "checkpoint").map(step)
	Check.that!("every claim has its checkpoint", same_multiset(claims, checkpoints), Str.inspect((claims, checkpoints)))?
	Check.that!("46 workers make 42 claims", claims.len() == 42, Str.inspect(claims))?
	first = replay.first() ?? ""
	Check.that!("the repeated order is claimed for its two steps", claims.count_if(|(trace, _)| trace == first) == 2, Str.inspect(claims))?
	page = Client.request!(port, "GET", "/orders/one", "", mine)?
	Check.that!("the page shows the order complete", page.body.contains("<li>complete</li>"), page.body)?
	traced = Client.request!(port, "GET", "/orders/one", "", merged(mine, [("X-Request-Id", "orders-trace-1")]))?
	Check.that!("the page sends the request id back", Client.header(traced, "x-request-id") == Ok("orders-trace-1"), Str.inspect(traced.headers))?
	Check.that!("and the edge's headers", Client.header(page, "x-content-type-options") == Ok("nosniff"), Str.inspect(page.headers))?

	endpoint = "/orders/one/events"
	stream = Client.request!(port, "GET", endpoint, "", mine)?
	Check.that!("the order's events stream", stream.status == 200 and (Client.header(stream, "content-type") ?? "").contains("text/event-stream"), Str.inspect((stream.status, stream.headers)))?
	stages = stream.body.split_on("\n").map(Str.trim_end).keep_if(|line| line.starts_with("data: ")).map_try(|line| Value.parse(line.drop_prefix("data: ")))?
	Check.that!("through its three stages", stages.map(|s| Value.text_at(s, ["stage"])) == ["submitted", "confirm", "complete"], stream.body)?
	second = stages.get(1) ? |_| "No second stage"
	cursor = Str.inspect(Value.at(second, ["generation"])?)
	resumed = Client.request!(port, "GET", endpoint, "", merged(mine, [("Last-Event-ID", cursor)]))?
	Check.that!("Last-Event-ID resumes after its event", resumed.body.split_on("event: order").len() == 2, resumed.body)?
	Check.that!("another owner cannot follow the order", status!("GET", endpoint, theirs)? == 404, "")?
	Check.that!("following needs a principal", status!("GET", endpoint, [])? == 401, "")
}

workers! = |worker, env| {
	var $outputs = []
	for group in List.repeat("once", 46).chunks_of(3) {
		var $children = []
		for mode in group {
			child =
				Server.command!(worker, [], env.append(("ROOK_MODE", mode)))
					.stdout(Capture)
					.stderr(Inherit)
					.timeout(Duration.seconds(20))
					.spawn!() ? |err| "Cannot start a worker: ${Str.inspect(err)}"
			$children = $children.append(child)
		}
		for child in $children {
			output = child.wait!() ? |err| "A worker failed: ${Str.inspect(err)}"
			printed = Str.from_utf8_lossy(output.stdout_bytes)
			if output.status != Exited(0) {
				return Err("not ok - a worker exits 0: ${Str.inspect(output.status)}\n${printed}")
			}
			$outputs = $outputs.append(printed)
		}
	}
	Ok($outputs)
}

views! = |port, mine, theirs| {
	get! = |headers| Client.request!(port, "GET", "/orders/one", "", merged(mine, headers))
	visit = [("X-Inertia", "true")]
	Check.that!("another owner cannot read the Inertia page", get!(theirs)?.status == 404, "")?
	Check.that!("or visit it", get!(merged(visit, theirs))?.status == 404, "")?
	shell = get!([])?
	Check.that!("the first load is the HTML shell", shell.body.contains("data-page=app"), shell.body)?
	reply = get!(visit)?
	Check.that!("a visit is JSON and varies on X-Inertia", reply.status == 200 and Client.header(reply, "x-inertia") == Ok("true") and Client.header(reply, "vary") == Ok("X-Inertia"), Str.inspect((reply.status, reply.headers)))?
	events = Value.at(Value.parse(reply.body)?, ["props", "events"])?
	Check.that!("its props carry the three stages", Value.items(events).map(|s| Value.text_at(s, ["stage"])) == ["submitted", "confirm", "complete"], reply.body)?
	partial = visit.concat([("X-Inertia-Partial-Component", "Orders/Show"), ("X-Inertia-Partial-Data", "id")])
	only = get!(partial)?
	Check.that!("a partial reload sends only what it asked for", Value.parses_with(only.body, ["props"], "{\"id\": \"one\", \"errors\": {}}"), only.body)?
	Check.that!("another owner cannot reload it", get!(merged(partial, theirs))?.status == 404, "")?
	Check.that!("an old asset version is 409", get!(visit.append(("X-Inertia-Version", "old")))?.status == 409, "")?
	Check.that!("the assets are served", Client.status!(port, "GET", "/assets/app.js", "", [])? == 200, "")
}

deferred! = |port, mine, theirs| {
	visit = merged(mine, [("X-Inertia", "true")])
	page = Client.request!(port, "GET", "/orders/one", "", visit)?
	Check.that!("the history is deferred", page.status == 200 and Value.parses_with(page.body, ["deferredProps"], "{\"history\": [\"events\"]}"), page.body)?
	Check.that!("so the first visit has no events", !Value.keys(Value.at(Value.parse(page.body)?, ["props"])?).contains("events"), page.body)?
	partial = visit.concat([("X-Inertia-Partial-Component", "Orders/Show"), ("X-Inertia-Partial-Data", "events")])
	events = Client.request!(port, "GET", "/orders/one", "", partial)?
	Check.that!("a partial reload fetches the three events", Value.items(Value.at(Value.parse(events.body)?, ["props", "events"])?).len() == 3, events.body)?
	Check.that!("but not for another owner", Client.status!(port, "GET", "/orders/one", "", merged(partial, theirs))? == 404, "")
}

accepted : Client.Reply -> Try(Str, Str)
accepted = |reply| {
	trace = Client.header(reply, "x-trace-id") ?? ""
	if reply.status == 202 and !trace.is_empty() and Value.parses_with(reply.body, ["trace_id"], Json.to_str(trace)) {
		Ok(trace)
	} else {
		Err("not ok - a submission is accepted with its trace: ${reply.status.to_str()} ${Str.inspect(reply.headers)} ${reply.body}")
	}
}

step : Value -> (Str, Str)
step = |event| (Value.text_at(event, ["trace_id"]), Str.inspect(Value.at(event, ["generation"]) ?? event))

merged : List((Str, Str)), List((Str, Str)) -> List((Str, Str))
merged = |headers, extra| headers.keep_if(|(name, _)| !extra.any(|(given, _)| given.caseless_ascii_equals(name))).concat(extra)

distinct : List(Str) -> List(Str)
distinct = |items| items.fold([], |seen, item| if (seen.contains(item)) seen else seen.append(item))

same_multiset : List(a), List(a) -> Bool where [a.is_eq : a, a -> Bool]
same_multiset = |a, b| a.len() == b.len() and a.all(|x| a.count_if(|y| y == x) == b.count_if(|y| y == x))

hundredths : U64 -> Str
hundredths = |micros| {
	rounded = (micros + 5) // 10
	cents = rounded % 100
	"${(rounded // 100).to_str()}.${if (cents < 10) "0" else ""}${cents.to_str()}"
}

expect hundredths(1_234_567) == "1234.57"
expect hundredths(5_004) == "5.00"
expect hundredths(0) == "0.00"
expect merged([("Authorization", "a"), ("X", "1")], [("authorization", "b")]) == [("X", "1"), ("authorization", "b")]
expect same_multiset([("a", "1"), ("b", "2")], [("b", "2"), ("a", "1")])
expect !same_multiset([("a", "1"), ("a", "1")], [("a", "1"), ("b", "2")])
expect distinct(["a", "b", "a"]) == ["a", "b"]
