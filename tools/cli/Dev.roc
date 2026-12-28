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
	run! = |initial, unix| {
		Signal.catch!([Interrupt, Terminate(unix)]) ? |_| "Cannot catch shutdown signals"
		var $app = initial
		var $previous = Err(FirstBuild)
		manifest = Path.unix(initial.dir).join("rook.toml")
		var $server = Err(Stopped)
		while True {
			signals = Signal.poll!()
			if !signals.is_empty() {
				stop!($server)
				return Ok(if (signals.contains(Interrupt)) 130 else 0)
			}
			current = (stamp!(manifest), snapshot!($app))
			if Ok(current) != $previous {
				$previous = Ok(current)
				match Project.load!() {
					Err(reason) => {
						_ = Stderr.line!("Cannot reload project. ${reason} Waiting for edits.")
					}
					Ok(app) => {
						# Take the baseline for new watch roots before starting a slow build.
						if app.settings.watch != $app.settings.watch {
							$previous = Ok((current.0, snapshot!(app)))
						}
						$app = app
						$server = rebuild!(app, $server)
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

ignore = |name| skipped.contains(name) or name.starts_with(".scratch-") or name == ".rook-generate.lock"

Stamp : Try((U64, I128), [Unavailable])

stamp! : Path => Stamp
stamp! = |file| {
	when = file.time_modified!() ? |_| Unavailable
	size = file.size_in_bytes!() ? |_| Unavailable
	Ok((size, when.to_nanos_since_epoch()))
}

# A file can appear in several watch roots. Compare by path so enumeration
# order doesn't matter and each file's metadata is read only once.
snapshot! : Project => Dict(Str, Stamp)
snapshot! = |app| {
	var $entries = Dict.empty()
	for folder in app.settings.watch {
		paths = Files.walk_except!(Files.resolve(app.dir, folder), extensions, ignore) ?? []
		for path in paths {
			if !$entries.contains(path) {
				$entries = $entries.insert(path, stamp!(Path.unix(path)))
			}
		}
	}
	$entries
}

expect ignore(".scratch-a7") and ignore(".rook-generate.lock") and ignore("vendor")
expect !ignore("src") and !ignore(".scratchpad")

Server : Try(Cmd.Child, [Stopped])

rebuild! : Project, Server => Server
rebuild! = |app, server| {
	_ = Stdout.line!("Building ${app.entry}")
	match app.build!(Development) {
		Err(reason) => {
			_ = Stderr.line!("Build failed. ${reason} Waiting for edits.")
			server
		}
		Ok(binary) => {
			stop!(server)
			start!(app, binary)
		}
	}
}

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
