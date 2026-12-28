import pf.Cmd
import pf.Env
import pf.Duration
import pf.OsStr
import pf.Path
import pf.Stderr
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

	build! : Project, [Inspection, Development] => Try(Str, Str)
	build! = |app, mode| {
		(target, options) = match mode {
			Inspection => (app.target, app.settings.options)
			Development => (app.dev_target, app.settings.dev_options)
		}
		compile!(app.entry, target, options)?
		Ok(target)
	}

	# Build beside the target. Even a compiler failure that leaves an executable
	# behind must never replace the last working server.
	compile! : Str, Str, List(Str) => Try({}, Str)
	compile! = |entry, output, options| {
		target = Path.unix(output)
		parent = target.parent() ? |_| "Invalid output path ${output}"
		parent.create_all!() ? |_| "Cannot create ${parent.display()}"
		stage = Env.create_temp_dir_in!(parent, ".scratch-") ? |_| "Cannot stage ${output}"
		binary = stage.join("server")
		args = ["build", entry, "--output=${binary.display()}"].concat(options)
		# Roc prints build progress on stdout. Keep it out of piped inspection data.
		result = match Cmd.new("roc").args(args.map(OsStr.from_str)).stderr(Inherit).run!() {
			Ok(build) => {
				_ = Stderr.write!(build.stdout_utf8_lossy())
				if (build.status == Exited(0)) binary.rename!(target).map_err(|_| "Cannot publish ${output}") else Err("Cannot build ${entry}.")
			}
			Err(_) => Err("Cannot run roc build. Check that roc is on PATH.")
		}
		stage.delete_all!() ? |_| "Cannot clean up ${stage.display()}"
		result
	}

	inspect! : Project, [Routes, Doctor, Migrate(Str)] => Try(Str, Str)
	inspect! = |app, hook| {
		key = match hook {
			Routes => "routes"
			Doctor => "doctor"
			Migrate(_) => "migrate"
		}
		if (!app.settings.hooks.contains(key)) return Err("Declare ${key} in [app].inspect in rook.toml and implement that inspection hook")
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
		if (text.is_empty() or (key != "routes" and text != "[]")) return Err("Invalid ${key} response from ${app.entry}")
		Ok(text)
	}
}
