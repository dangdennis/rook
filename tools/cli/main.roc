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
	(dir, command) = match words {
		["-C", path, .. as rest] | ["--directory", path, .. as rest] => (Ok(path), rest)
		_ => (Err(Current), words)
	}
	action = Command.parse(command)?
	# Find template sources before -C can take a source run outside the checkout.
	sources = Files.root!()
	match dir {
		Ok(path) => Env.set_cwd!(Path.unix(path)) ? |_| "Cannot enter ${path}"
		Err(Current) => {}
	}
	unix = match System.target!().os() {
		Linux(os) => os.unix()
		MacOS(os) => os.unix()
		Windows(_) => {
			return Err("Rook supports Linux and macOS.")
		}
	}
	match action {
		Help(text) => print!(text)?
		New(name) => Starter.create!(sources?, name)?
		Generate(options) => Feature.create!(sources?, options)?
		Serve => return Dev.run!(Project.load!()?, unix)
		Doctor(production) => {
			app = Project.load!()?
			if !production {
				Cmd.call!("roc", ["check", OsStr.from_str(app.entry)]) ? |_| "roc check failed. Check that roc is on PATH."
				return Ok(0)
			}
			_ = app.inspect!(Doctor)?
			print!("Application settings validated\n")?
		}
		Routes(public) => {
			text = Project.load!()?.inspect!(Routes)?
			print!(Catalog.table(text, public)?)?
		}
		OpenApi => {
			app = Project.load!()?
			title = app.dir.split_on("/").last() ?? "Rook"
			print!(Catalog.openapi(title, app.inspect!(Routes)?)?)?
		}
		CatalogInput(title) => print!(Catalog.openapi(title, stdin!()?)?)?
		Migrate(file) => {
			app = Project.load!()?
			db = Files.resolve(app.dir, file)
			_ = app.inspect!(Migrate(db))?
			print!("Applied migration plan to ${db}\n")?
		}
		SqlCheck(db, paths) => Sql.check!(db, paths)?
		Manual => Manual.build!()?
		Export(harness, manual) => Manual.export!(harness, manual)?
		Examples(paths) => Examples.check!(paths)?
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
