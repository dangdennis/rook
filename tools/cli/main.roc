app [main!] {
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.29.0/9WyaGWRAjfxQYBS6Q1BkXR3F1mauDvLUzQDaQmLVAWWC.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
}

import pf.Cmd
import pf.Env
import pf.OsStr
import pf.Path
import pf.Stderr
import pf.Stdin
import pf.Stdout
import pf.System
import Catalog
import Command
import Dev
import Examples
import Feature
import Files
import Manual
import Project
import Sql
import Starter

main! = |args| match run!(args) {
	Ok(0) => Ok({})
	Ok(code) => Err(Exit(code))
	Err(message) => {
		_ = Stderr.line!("error: ${message}")
		Err(Exit(1.I32))
	}
}

run! : List(OsStr) => Try(I32, Str)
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
	helper = helper_path!()?
	unix = match System.target!().os() {
		Linux(os) => os.unix()
		MacOS(os) => os.unix()
		Windows(_) => {
			return Err("Rook supports Linux and macOS.")
		}
	}
	match action {
		Help(text) => print!(text)?
		New(name) => Starter.create!(name)?
		Generate(options) => Feature.create!(helper, options)?
		Tool(argv) => return exec!(unix, helper, argv)
		Check | Test => {
			op = if (action == Check) "check" else "test"
			return exec!(unix, helper, ["roc", op, Project.load!()?.entry, "--no-cache"])
		}
		Build(mode) => {
			target = Project.load!()?.build!(helper, mode)?
			print!("${target}\n")?
		}
		Serve => return Dev.run!(Project.load!()?, helper, unix)
		Doctor(production) => {
			app = Project.load!()?
			Cmd.call!(helper.to_os_str(), ["roc", "version"]) ? |_| "Cannot run the compiler. Run rook setup."
			if (!production) return exec!(unix, helper, ["roc", "check", app.entry])
			_ = app.inspect!(helper, Doctor)?
			print!("Application settings validated\n")?
		}
		Routes(public) => {
			text = Project.load!()?.inspect!(helper, Routes)?
			print!(Catalog.table(text, public)?)?
		}
		OpenApi => {
			app = Project.load!()?
			title = app.dir.split_on("/").last() ?? "Rook"
			print!(Catalog.openapi(title, app.inspect!(helper, Routes)?)?)?
		}
		CatalogInput(title) => print!(Catalog.openapi(title, stdin!()?)?)?
		Migrate(file) => {
			app = Project.load!()?
			db = Files.resolve(app.dir, file)
			_ = app.inspect!(helper, Migrate(db))?
			print!("Applied migration plan to ${db}\n")?
		}
		SqlCheck(db, paths) => Sql.check!(helper, db, paths)?
		Manual => Manual.build!(helper)?
		Export(harness, manual) => Manual.export!(harness, manual)?
		Examples(paths) => Examples.check!(helper, paths)?
	}
	Ok(0)
}

print! = |text| Stdout.write!(text).map_err(|_| "Cannot write output")

stdin! : () => Try(Str, Str)
stdin! = || {
	var $bytes = []
	while True {
		match Stdin.bytes!() {
			Ok(chunk) => {
				$bytes = $bytes.concat(chunk)
				if ($bytes.len() > 16777216) return Err("Route catalog exceeds 16 MiB")
			}
			Err(EndOfInput) => return Str.from_utf8($bytes).map_err(|_| "Invalid UTF-8 in route catalog")
			Err(_) => return Err("Cannot read stdin")
		}
	}
}

exec! : System.Unix, Path, List(Str) => Try(I32, Str)
exec! = |unix, helper, argv| Cmd.exec!(unix, helper, argv.map(OsStr.from_str)).map_err(|_| "Cannot run ${helper.display()}. Keep rook and rook-helper together.")

# Never resolve the native helper from PATH or the app's working directory.
helper_path! : () => Try(Path, Str)
helper_path! = || {
	exe = Env.exe_path!() ? |_| "Cannot locate rook"
	bin = exe.parent() ? |_| "Cannot locate the Rook bin directory"
	Ok(bin.join("rook-helper"))
}
