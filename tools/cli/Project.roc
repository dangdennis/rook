import pf.Cmd
import pf.Duration
import pf.OsStr
import pf.Path
import Files
import Settings

Project := { dir : Str, settings : Settings, entry : Str, target : Str, dev_target : Str }.{
	load! : () => Try(Project, Str)
	load! = || {
		dir = Files.cwd!()?
		config = "${dir}/rook.toml"
		exists = Path.unix(config).exists!() ? |_| "Cannot inspect ${config}"
		settings = if (exists) Settings.parse(Files.read!(config, 1048576)?)? else Settings.defaults
		entry = Files.resolve(dir, settings.entry)
		target = Files.resolve(dir, settings.output)
		dev_target = Files.resolve(dir, ".rook/dev")
		if (!(Path.unix(entry).is_file!() ?? False)) return Err("No ${entry}. Set [app].entry in rook.toml or use -C DIR.")
		if (target == entry or dev_target == entry) return Err("rook.toml: output would overwrite the entry point")
		Ok(Project.{ dir, settings, entry, target, dev_target })
	}

	build! : Project, Path, [Release, Development] => Try(Str, Str)
	build! = |app, helper, mode| {
		(target, options) = match mode {
			Release => (app.target, app.settings.options)
			Development => (app.dev_target, app.settings.dev_options)
		}
		compile!(helper, app.entry, target, options)?
		Ok(target)
	}

	# The build helper also bootstraps this CLI. Use its dependency graph, build lock
	# and cache so CLI and repository builds agree on when an output is current.
	compile! : Path, Str, Str, List(Str) => Try({}, Str)
	compile! = |helper, entry, output, options| {
		args = ["build", entry, output].concat(options)
		Cmd.new(helper.to_os_str()).args(args.map(OsStr.from_str)).inherit_stdio().call!().map_err(|_| "Cannot build ${entry}")
	}

	inspect! : Project, Path, [Routes, Doctor, Migrate(Str)] => Try(Str, Str)
	inspect! = |app, helper, hook| {
		key = match hook {
			Routes => "routes"
			Doctor => "doctor"
			Migrate(_) => "migrate"
		}
		if (!app.settings.hooks.contains(key)) return Err("Declare ${key} in [app].inspect in rook.toml and implement that inspection hook")
		binary = app.build!(helper, Release)?
		cmd = Cmd.new(OsStr.from_str(binary)).cwd(Path.unix(app.dir)).env("ROOK_INSPECT", OsStr.from_str(key))
		run = match hook {
			Migrate(database) => cmd.env("ROOK_SQL_PATH", OsStr.from_str(database))
			_ => cmd
		}
		output = run.timeout(Duration.seconds(15)).run!() ? |err| "Cannot inspect ${binary}: ${Str.inspect(err)}"
		if (output.status != Exited(0)) return Err("${binary} failed: ${Str.from_utf8_lossy(output.stderr_bytes)}")
		data = Str.from_utf8(output.stdout_bytes) ? |_| "Invalid UTF-8 from ${binary}"
		text = data.trim()
		if (text.is_empty() or (key != "routes" and text != "[]")) return Err("Invalid ${key} response from ${app.entry}")
		Ok(text)
	}
}
