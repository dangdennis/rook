import pf.Cmd
import pf.Duration
import pf.Env
import pf.Monotonic
import pf.OsStr
import pf.Path
import pf.Sleep
import pf.Tcp

Server :: [].{

	free_port! : () => Try(U16, Str)
	free_port! = || {
		listener = Tcp.listen!("127.0.0.1", 0, Duration.seconds(5)) ? |err| "Cannot find a free port: ${Str.inspect(err)}"
		port = listener.local_port!() ? |err| "Cannot find a free port: ${Str.inspect(err)}"
		listener.close!() ? |_| "Cannot release the probe socket"
		Ok(port)
	}

	command! = |program, args, env| {
		inherited = Env.dict!().keep_if(|(name, _)| !name.display().starts_with("ROOK_") and !env.any(|(given, _)| given == name.display()))
		Cmd.new(OsStr.from_str(program))
			.args(args.map(OsStr.from_str))
			.clear_envs()
			.envs(inherited)
			.envs(env.map(|(name, value)| (OsStr.from_str(name), OsStr.from_str(value))))
	}

	run! = |program, args, env, seconds| {
		command!(program, args, env).timeout(Duration.seconds(seconds)).run!().map_err(|err| "${program} ${Str.join_with(args, " ")}: ${Str.inspect(err)}")
	}

	start! = |program, env| {
		port = free_port!()?
		child =
			command!(program, [], env.append(("ROOK_PORT", port.to_str())))
				.stdout(Capture)
				.stderr(MergeWithStdout)
				.manage_tree(True)
				.spawn!() ? |err| "Cannot start ${program}: ${Str.inspect(err)}"
		server = { child, port, program }
		started = Monotonic.now!()
		var $ready = False
		while !$ready {
			match child.poll!() {
				Ok(Finished(output)) => {
					return Err("${program} exited during startup (${Str.inspect(output.status)}):\n${Str.from_utf8_lossy(output.stdout_bytes)}")
				}
				Ok(Running) => {}
				Err(err) => {
					return Err("${program}: ${Str.inspect(err)}")
				}
			}
			$ready = Tcp.connect!("127.0.0.1", port, { connect_timeout: Duration.millis(100), io_timeout: Duration.millis(100) }).is_ok()
			if !$ready {
				if Monotonic.elapsed!(started).is_gt(Duration.seconds(10)) {
					log = stop!(server)
					return Err("${program} failed to start:\n${log}")
				}
				Sleep.millis!(25) ? |_| "Interrupted"
			}
		}
		Ok(server)
	}

	stop! = |server| halt!(server.child, 8)

	launch! = |program, args, env, log|
		command!(program, args, env)
			.stdout(File(Path.from_os_str(OsStr.from_str(log)), Truncate, {}))
			.stderr(MergeWithStdout)
			.manage_tree(True)
			.spawn!()
			.map_err(|err| "Cannot start ${program}: ${Str.inspect(err)}")

	halt! = |child, seconds| {
		_ = Cmd.new("kill").args(["-TERM", OsStr.from_str(child.pid().to_str())]).stdout(Null).stderr(Null).run!()
		started = Monotonic.now!()
		var $running = True
		while $running and Monotonic.elapsed!(started).is_lt(Duration.seconds(seconds)) {
			$running = child.poll!() == Ok(Running)
			if $running {
				_ = Sleep.millis!(10)
			}
		}
		_ = child.kill!()
		match child.wait!() {
			Ok(output) => Str.from_utf8_lossy(output.stdout_bytes)
			Err(_) => ""
		}
	}

	wait_for! = |seconds, what, test!| {
		started = Monotonic.now!()
		var $done = test!()?
		while !$done {
			if Monotonic.elapsed!(started).is_gt(Duration.seconds(seconds)) {
				return Err("Timed out after ${seconds.to_str()} s waiting for ${what}")
			}
			Sleep.millis!(50) ? |_| "Interrupted"
			$done = test!()?
		}
		Ok({})
	}

	with! = |program, env, checks!| {
		(value, _) = logged!(program, env, checks!)?
		Ok(value)
	}

	logged! = |program, env, checks!| {
		server = start!(program, env)?
		result = checks!(server.port)
		log = stop!(server)
		match result {
			Ok(value) => Ok((value, log))
			Err(message) => Err("${message}\n--- ${program} printed:\n${log}")
		}
	}
}
