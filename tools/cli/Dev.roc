import pf.Cmd
import pf.Env
import pf.OsStr
import pf.Path
import pf.Signal
import pf.Sleep
import pf.Stderr
import pf.Stdout
import pf.System
import common.Files
import Project

Dev :: [].{
	run! : Project, System.Unix => Try(I32, Str)
	run! = |app, unix| {
		Signal.catch!([Interrupt, Terminate(unix)]) ? |_| "Cannot catch shutdown signals"
		var $previous = Err(FirstBuild)
		var $server = Err(Stopped)
		while True {
			signals = Signal.poll!()
			if !signals.is_empty() {
				stop!($server)
				return Ok(if (signals.contains(Interrupt)) 130 else 0)
			}
			current = snapshot!(app)
			if Ok(current) != $previous {
				$previous = Ok(current)
				_ = Stdout.line!("Building ${app.entry}")
				match app.build!(Development) {
					Err(reason) => {
						_ = Stderr.line!("Build failed. ${reason} Waiting for edits.")
					}
					Ok(binary) => {
						stop!($server)
						$server = start!(app, binary)
					}
				}
			}
			if exited!($server) {
				$server = Err(Stopped)
				_ = Stderr.line!("Server exited. Waiting for edits.")
			}
			_ = Sleep.millis!(500)
		}
	}
}

extensions = [".roc", ".sql", ".css", ".js", ".html", ".svg"]

skipped = [".rook", ".git", "build", ".build", ".cache", ".zig-cache", "zig-out", "vendor"]

# Compare metadata only. Directory enumeration order may change between polls.
snapshot! : Project => List((Str, U64, I128))
snapshot! = |app| {
	var $entries = []
	for folder in app.settings.watch {
		paths = Files.walk!(Files.resolve(app.dir, folder), extensions, skipped) ?? []
		for path in paths {
			if extensions.any(|ext| path.ends_with(ext)) {
				file = Path.unix(path)
				when = file.time_modified!().map_ok(|stamp| stamp.to_nanos_since_epoch()) ?? 0
				size = file.size_in_bytes!() ?? 0
				$entries = $entries.append((path, size, when))
			}
		}
	}
	$entries.sort_with(|(a, _, _), (b, _, _)| Files.order(a, b))
}

Server : Try(Cmd.Child, [Stopped])

start! : Project, Str => Server
start! = |app, binary| {
	env = Env.dict!().keep_if(|(key, _)| key.display() != "ROOK_INSPECT")
	port_name = OsStr.from_str(app.settings.port_env)
	cmd = Cmd.new(OsStr.from_str(binary)).clear_envs().envs(env).inherit_stdio()
	server = match app.settings.port {
		Ok(port) if !env.any(|(key, _)| key == port_name) => cmd.env(port_name, OsStr.from_str(port.to_str()))
		_ => cmd
	}
	match server.spawn!() {
		Err(_) => {
			_ = Stderr.line!("Cannot start ${binary}. Waiting for edits.")
			Err(Stopped)
		}
		Ok(child) => {
			_ = Stdout.line!("Started ${binary} (pid ${child.pid().to_str()})")
			Ok(child)
		}
	}
}

exited! : Server => Bool
exited! = |server| match server {
	Err(_) => False
	Ok(child) => match child.poll!() {
		Ok(Running) => False
		_ => {
			_ = child.close!()
			True
		}
	}
}

# Child.kill! is forceful. Give the server five seconds to drain on SIGTERM
# before closing the handle, which kills and reaps a process still running.
stop! : Server => {}
stop! = |server| match server {
	Err(_) => {}
	Ok(child) => {
		if !exited!(server) {
			_ = Cmd.call!("/bin/kill", ["-TERM", OsStr.from_str(child.pid().to_str())])
			var $left = 100.U64
			while $left > 0 {
				if (exited!(server)) return {}
				_ = Sleep.millis!(50)
				$left = $left - 1
			}
			_ = child.close!()
		}
	}
}
