import pf.Duration
import pf.Env
import pf.Monotonic
import pf.Sleep
import pf.Stderr
import Check
import Server
import Tool
import Value

TemporalTls :: [].{
	run! : Str => Try({}, Str)
	run! = |worker| {
		token = Str.from_utf8_lossy(Tool.random_hex!(1)?.to_utf8().sublist({ start: 0, len: 10 }))
		if Env.var_str!("ROCKY_TEMPORAL_TLS") == Ok("local") {
			return Tool.scratch!(|files| local!(worker, files, "approval-${token}"))
		}
		network = "rook-tls-${token}"
		names = {
			network,
			server: "${network}-temporal",
			worker: "${network}-worker",
			cli: "${network}-cli",
			rejected: "${network}-reject",
			image: "rook-temporal-tls-worker:${token}",
			workflow: "approval-${token}",
		}
		Tool.scratch!(
			|files| {
				result = verify!(worker, files, names)
				match result {
					Ok(_) => {}
					Err(_) => {
						for name in [names.worker, names.server] {
							_ = Stderr.line!(docker!(["logs", "--tail", "20", name], 60).output)
						}
					}
				}
				for args in [
					["rm", "-fv", names.worker],
					["rm", "-fv", names.rejected],
					["rm", "-fv", names.cli],
					["rm", "-fv", names.server],
					["network", "rm", network],
					["image", "rm", names.image],
				] {
					_ = docker!(args, 60)
				}
				result?
				Check.say!("Verified workflow completion in one native worker, plus rejection of an untrusted CA and a wrong hostname.")
			},
		)
	}
}

server_image = "temporalio/server:1.32.2"

cli_image = "temporalio/temporal:1.10.1"

verify! = |worker, files, names| {
	certificates!(files, "temporal")?
	Tool.write!("${files}/server.yaml", Tool.read!("tests/temporal_tls/server.yaml")?)?
	context = "${files}/worker"
	Tool.mkdir!(context)?
	Tool.call!("cp", [worker, "${context}/worker"])?
	Tool.call!("chmod", ["644", "${files}/server.yaml", "${files}/ca.pem", "${files}/untrusted.pem", "${files}/server.pem", "${files}/server.key"])?
	Tool.write!("${context}/Dockerfile", "FROM scratch\nCOPY worker /worker\nENTRYPOINT [\"/worker\"]\n")?
	checked!(["build", "-q", "-t", names.image, context], 120)?
	checked!(["network", "create", "--internal", names.network], 60)?
	checked!(
		["run", "-d", "--name", names.server, "--network", names.network, "--network-alias", "temporal", "--network-alias", "wrong-name"]
			.concat(mount("${files}/server.yaml", "/server.yaml"))
			.concat(mount("${files}/ca.pem", "/tls/ca.pem"))
			.concat(mount("${files}/server.pem", "/tls/server.pem"))
			.concat(mount("${files}/server.key", "/tls/server.key"))
			.concat(["--entrypoint", "temporal-server", server_image, "--allow-no-auth", "--config-file", "/server.yaml", "start"]),
		180,
	)?
	cli! = |args| docker!(["run", "--rm", "--name", names.cli, "--network", names.network].concat(mount("${files}/ca.pem", "/ca.pem")).concat([cli_image]).concat(args).concat(["--address", "temporal:7233", "--tls-ca-path", "/ca.pem", "--command-timeout", "5s"]), 30)
	cli_ok! = |args| {
		ran = cli!(args)
		if (ran.ok) Ok(ran.output) else Err("temporal ${Str.join_with(args, " ")} failed: ${ran.output}")
	}
	worker_args = |name, host, ca, action|
		["--name", name, "--network", names.network]
			.concat(mount("${files}/${ca}", "/ca.pem"))
			.concat(["-e", "ROOK_TEMPORAL_ENDPOINT=https://${host}:7233", "-e", "ROOK_TEMPORAL_CA_FILE=/ca.pem", "-e", "ROOK_TEMPORAL_ACTION=${action}", names.image])

	eventually!(
		"Temporal frontend never accepted a verified TLS connection",
		|| {
			if !running!(names.server) {
				logs = docker!(["logs", names.server], 60).output
				return Err(tail(logs, 3000))
			}
			Ok(cli!(["operator", "cluster", "health"]).ok)
		},
	)?
	_ = cli_ok!(["operator", "namespace", "create", "--namespace", "default"])?
	for (host, ca) in [("temporal", "untrusted.pem"), ("wrong-name", "ca.pem")] {
		refused = docker!(["run", "--rm"].concat(worker_args(names.rejected, host, ca, "work")), 20)
		Check.that!("a worker that trusts ${ca} cannot reach ${host}", refused.code == Ok(1) and refused.output.contains("Transport"), "${Str.inspect(refused.code)} ${refused.output}")?
	}
	run_approval! = |signal!| {
		checked!(["run", "-d"].concat(worker_args(names.worker, "temporal", "ca.pem", "serve-approval")), 60)?
		eventually!(
			"worker never reached the approval wait",
			|| {
				if !running!(names.worker) {
					return Err("worker exited before waiting for approval")
				}
				Ok(lines(docker!(["logs", names.worker], 60).output).contains("Waiting"))
			},
		)?
		signal!()?
		status = docker!(["wait", names.worker], 75).output.trim()
		printed = lines(docker!(["logs", names.worker], 60).output)
		Ok((status, printed))
	}
	approval!(names.workflow, cli_ok!, run_approval!)
}

local! = |worker, files, workflow| {
	certificates!(files, "localhost")?
	grpc = Server.free_port!()?.to_str()
	port = Server.free_port!()?.to_str()
	http = Server.free_port!()?.to_str()
	server = Server.launch!("temporal", ["server", "start-dev", "--headless", "--ip", "127.0.0.1", "--port", grpc, "--http-port", http], [], "${files}/server.log")?
	result = with_proxy!(worker, files, workflow, grpc, port)
	_ = Server.halt!(server, 10)
	result
}

with_proxy! = |worker, files, workflow, grpc, port| {
	cargo = ["--quiet", "--locked", "--manifest-path", "platforms/durable/Cargo.toml", "-p", "rook-tls-proxy"]
	built = Server.run!("cargo", ["build"].concat(cargo), [], 900)?
	if built.status != Exited(0) {
		return Err("Cannot build rook-tls-proxy:\n${Str.from_utf8_lossy(built.stderr_bytes)}")
	}
	proxy = Server.launch!("cargo", ["run"].concat(cargo).concat(["--", "${files}/server.pem", "${files}/server.key", grpc, port]), [], "${files}/proxy.log")?
	result = verify_local!(worker, files, workflow, port)
	_ = Server.halt!(proxy, 5)
	result
}

verify_local! = |worker, files, workflow, port| {
	cli_ok! = |args| {
		ran = Server.run!("temporal", args.concat(["--address", "localhost:${port}", "--tls-ca-path", "${files}/ca.pem", "--command-timeout", "5s"]), [], 30)?
		if (ran.status == Exited(0)) Ok(Str.from_utf8_lossy(ran.stdout_bytes)) else Err(Str.from_utf8_lossy(ran.stderr_bytes))
	}
	eventually!("Temporal did not accept TLS connections", || Ok(cli_ok!(["operator", "cluster", "health"]).is_ok()))?
	settings = |host, ca, action| [
		("ROOK_TEMPORAL_ENDPOINT", "https://${host}:${port}"),
		("ROOK_TEMPORAL_CA_FILE", "${files}/${ca}"),
		("ROOK_TEMPORAL_ACTION", action),
	]
	for (host, ca) in [("localhost", "untrusted.pem"), ("127.0.0.1", "ca.pem")] {
		refused = Server.run!(worker, [], settings(host, ca, "work"), 20)?
		output = Str.from_utf8_lossy(refused.stdout_bytes)
		Check.that!("a worker that trusts ${ca} cannot reach ${host}", refused.status == Exited(1) and output.contains("Transport"), output)?
	}
	run_approval! = |signal!| {
		log = "${files}/worker.log"
		child = Server.launch!(worker, [], settings("localhost", "ca.pem", "serve-approval"), log)?
		result = finish_local!(child, log, signal!)
		if result.is_err() {
			_ = Server.halt!(child, 1)
		}
		result
	}
	approval!(workflow, cli_ok!, run_approval!)
}

finish_local! = |child, log, signal!| {
	eventually!("worker never reached the approval wait", || Ok(lines(Tool.read!(log)?).contains("Waiting")))?
	signal!()?
	eventually!("worker did not finish", || Ok(child.poll!() != Ok(Running)))?
	output = child.wait!() ? |err| Str.inspect(err)
	Ok((if (output.status == Exited(0)) "0" else Str.inspect(output.status), lines(Tool.read!(log)?)))
}

approval! = |workflow, cli_ok!, run_approval!| {
	_ = cli_ok!(["workflow", "start", "--workflow-id", workflow, "--type", "AwaitApproval", "--task-queue", "rook-approval", "--input", "{\"document_id\": ${Json.to_str(workflow)}}"])?
	(status, printed) = run_approval!(
		|| {
			_ = cli_ok!(["workflow", "signal", "--workflow-id", workflow, "--name", "approve"])?
			Ok({})
		},
	)?
	Check.that!("the worker completes the approval and exits 0", status == "0" and printed.contains("Scheduled") and printed.contains("ActivityCompleted") and printed.contains("Completed"), Str.inspect((status, printed)))?
	Check.that!("it records the approval's receipt", printed.any(|line| line.starts_with("record-approval ") and line.ends_with("/receipt")), Str.inspect(printed))?
	shown = cli_ok!(["workflow", "show", "--workflow-id", workflow, "--output", "json"])?
	events = Value.items(Value.at(Value.parse(shown)?, ["events"])?).map(|event| Value.text_at(event, ["eventType"]))
	Check.that!("three workflow tasks completed", events.count_if(|kind| kind == "EVENT_TYPE_WORKFLOW_TASK_COMPLETED") == 3, Str.inspect(events))?
	Check.that!("one activity completed", events.count_if(|kind| kind == "EVENT_TYPE_ACTIVITY_TASK_COMPLETED") == 1, Str.inspect(events))?
	Check.that!("the workflow completed last", events.last() == Ok("EVENT_TYPE_WORKFLOW_EXECUTION_COMPLETED"), Str.inspect(events))
}

certificates! = |dir, host| {
	for name in ["ca", "untrusted"] {
		openssl!(dir, ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-subj", "/CN=Rook test ${name}", "-keyout", "${name}.key", "-out", "${name}.pem", "-addext", "basicConstraints=critical,CA:TRUE"])?
	}
	openssl!(dir, ["req", "-new", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=temporal", "-keyout", "server.key", "-out", "server.csr"])?
	Tool.write!("${dir}/extensions", "subjectAltName=DNS:${host}\nextendedKeyUsage=serverAuth\n")?
	openssl!(dir, ["x509", "-req", "-in", "server.csr", "-CA", "ca.pem", "-CAkey", "ca.key", "-CAcreateserial", "-days", "1", "-extfile", "extensions", "-out", "server.pem"])
}

openssl! = |dir, args| {
	output =
		Server.command!("openssl", args, [])
			.cwd(Tool.path(dir))
			.stdout(Capture)
			.stderr(MergeWithStdout)
			.timeout(Duration.seconds(60))
			.run!() ? |err| "openssl ${Str.join_with(args, " ")}: ${Str.inspect(err)}"
	if (output.status == Exited(0)) Ok({}) else Err("openssl ${Str.join_with(args, " ")} failed: ${Str.from_utf8_lossy(output.stdout_bytes)}")
}

docker! = |args, seconds| {
	given = if (args.first() == Ok("run")) ["run", "-e", "NO_PROXY=*", "-e", "no_proxy=*"].concat(args.drop_first(1)) else args
	match Server.command!("docker", given, []).stdout(Capture).stderr(MergeWithStdout).timeout(Duration.seconds(seconds)).run!() {
		Ok(output) => {
			code = match output.status {
				Exited(n) => Ok(n)
				_ => Err(Signaled)
			}
			{ ok: output.status == Exited(0), code, output: Str.from_utf8_lossy(output.stdout_bytes) }
		}
		Err(err) => { ok: Bool.False, code: Err(Signaled), output: "docker ${Str.join_with(given, " ")}: ${Str.inspect(err)}" }
	}
}

checked! = |args, seconds| {
	ran = docker!(args, seconds)
	if (ran.ok) Ok({}) else Err("docker ${Str.join_with(args, " ")} failed: ${ran.output}")
}

running! = |container| docker!(["inspect", "-f", "{{.State.Running}}", container], 60).output.trim() == "true"

eventually! = |message, ready!| {
	started = Monotonic.now!()
	while Monotonic.elapsed!(started).is_lt(Duration.seconds(60)) {
		if ready!()? {
			return Ok({})
		}
		Sleep.millis!(500) ? |_| "Interrupted"
	}
	Err(message)
}

tail : Str, U64 -> Str
tail = |text, bytes| {
	all = text.to_utf8()
	Str.from_utf8_lossy(all.drop_first(all.len() - all.len().min(bytes)))
}

mount : Str, Str -> List(Str)
mount = |source, target| ["--mount", "type=bind,src=${source},dst=${target},readonly"]

lines : Str -> List(Str)
lines = |text| text.split_on("\n").map(Str.trim_end)

expect mount("/a", "/b") == ["--mount", "type=bind,src=/a,dst=/b,readonly"]
expect lines("a\r\nb\n") == ["a", "b", ""]
expect tail("abcdef", 2) == "ef"
expect tail("ab", 5) == "ab"
