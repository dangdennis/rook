app [main!] {
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.29.0/9WyaGWRAjfxQYBS6Q1BkXR3F1mauDvLUzQDaQmLVAWWC.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
}

import pf.Cmd
import pf.Env
import pf.OsStr
import pf.Path
import pf.Stderr
import pf.Stdout
import pf.System
import Command
import Starter

main! = |args| match run!(args) {
	Ok({}) => Ok({})
	Err(message) => {
		_ = Stderr.line!("error: ${message}")
		Err(Exit(1.I32))
	}
}

run! : List(OsStr) => Try({}, Str)
run! = |args| {
	words = args.map_try(|arg| Str.from_utf8(arg.to_bytes()).map_err(|_| "Arguments must be valid UTF-8."))?
	command = match words {
		["-C", dir, .. as rest] | ["--directory", dir, .. as rest] => {
			Env.set_cwd!(Path.unix(dir)) ? |_| "Cannot enter ${dir}"
			rest
		}
		_ => words
	}
	action = Command.parse(command)?
	match action {
		Help(text) => Stdout.write!(text).map_err(|_| "Cannot write help")
		New(name) => Starter.create!(rocky!()?, name)
		Run(argv) => {
			unix = match System.target!().os() {
				Linux(os) => os.unix()
				MacOS(os) => os.unix()
				Windows(_) => {
					return Err("Rook supports Linux and macOS.")
				}
			}
			# Preserve the process ID, signals, stdin and exit status for dev and pipelines.
			helper = rocky!()?
			Cmd.exec!(unix, helper, argv.map(OsStr.from_str)).map_err(|_| "Cannot run ${helper.display()}. Keep rook and rocky together.")
		}
	}
}

# Never resolve the native helper from PATH or the app's working directory.
rocky! : () => Try(Path, Str)
rocky! = || {
	exe = Env.exe_path!() ? |_| "Cannot locate rook"
	bin = exe.parent() ? |_| "Cannot locate the Rook bin directory"
	Ok(bin.join("rocky"))
}
