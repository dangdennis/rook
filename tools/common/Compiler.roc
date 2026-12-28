import pf.Cmd
import pf.Env
import pf.OsStr
import pf.Path
import pf.Stderr

Compiler :: [].{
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
}
