import pf.Cmd
import pf.Duration
import pf.OsStr
import pf.Path
import common.Compiler
import common.Files
import Settings

Project := { dir : Str, settings : Settings, entry : Str, inspect_target : Str, dev_target : Str }.{
	load! : () => Try(Project, Str)
	load! = || {
		dir = Files.cwd!()?
		config = "${dir}/rook.toml"
		exists = Path.unix(config).exists!() ? |_| "Cannot inspect ${config}"
		settings = if (exists) Settings.parse(Files.read!(config, 1048576)?)? else Settings.defaults
		entry = Files.resolve(dir, settings.entry)
		inspect_target = Files.resolve(dir, ".rook/inspect")
		dev_target = Files.resolve(dir, ".rook/dev")
		if (!(Path.unix(entry).is_file!() ?? False)) return Err("No ${entry}. Set [app].entry in rook.toml or use -C DIR.")
		if (inspect_target == entry or dev_target == entry) return Err("rook.toml: output would overwrite the entry point")
		Ok(Project.{ dir, settings, entry, inspect_target, dev_target })
	}

	build! : Project, [Inspection, Development] => Try(Str, Str)
	build! = |app, mode| {
		(target, options) = match mode {
			Inspection => (app.inspect_target, app.settings.options)
			Development => (app.dev_target, app.settings.dev_options)
		}
		Compiler.compile!(app.entry, target, options)?
		Ok(target)
	}

	inspect! : Project, [Routes, Doctor, Migrate(Str)] => Try(Str, Str)
	inspect! = |app, hook| {
		(capability, key) = match hook {
			Routes => (Routes, "routes")
			Doctor => (Doctor, "doctor")
			Migrate(_) => (Migrate, "migrate")
		}
		if (!app.settings.hooks.contains(capability)) return Err("Declare ${key} in [app].inspect in rook.toml and implement that inspection hook")
		binary = app.build!(Inspection)?
		cmd = Cmd.new(OsStr.from_str(binary)).cwd(Path.unix(app.dir)).env("ROOK_INSPECT", OsStr.from_str(key))
		run = match hook {
			Migrate(database) => cmd.env("ROOK_SQL_PATH", OsStr.from_str(database))
			_ => cmd
		}
		output = run.timeout(Duration.seconds(15)).run!() ? |err| "Cannot inspect ${binary}: ${Str.inspect(err)}"
		if (output.status != Exited(0)) return Err("${binary} failed: ${Str.from_utf8_lossy(output.stderr_bytes)}")
		data = Str.from_utf8(output.stdout_bytes) ? |_| "Invalid UTF-8 from ${binary}"
		text = data.trim()
		if (text.is_empty() or (capability != Routes and text != "[]")) return Err("Invalid ${key} response from ${app.entry}")
		Ok(text)
	}
}
