import pf.Cmd
import pf.Env
import pf.OsStr
import pf.Path
import pf.Stdout
import Files
import Project

Manual :: [].{
	build! : Path => Try({}, Str)
	build! = |helper| {
		root = Files.root!()?
		manual = "${root}/.build/manual"
		harness = "${root}/.build/rook-tests"
		Project.compile!(helper, "${root}/docs/main.roc", manual, ["--opt=speed"])?
		Project.compile!(helper, "${root}/tests/main.roc", harness, ["--opt=speed"])?
		export!(harness, manual)
	}

	export! : Str, Str => Try({}, Str)
	export! = |harness, manual| {
		root = Path.unix(Files.root!()?)
		cwd = Files.cwd!()?
		stage = Env.create_temp_dir_in!(root, ".scratch-") ? |_| "Cannot stage the manual"
		result = publish!(root, stage, Files.resolve(cwd, harness), Files.resolve(cwd, manual))
		stage.delete_all!() ? |_| "Cannot clean up ${stage.display()}"
		result
	}
}

publish! : Path, Path, Str, Str => Try({}, Str)
publish! = |root, stage, harness, manual| {
	cmd = Cmd.new(OsStr.from_str(harness)).cwd(root).args(["manual", manual, stage.display()].map(OsStr.from_str))
	output = cmd.run!() ? |_| "Cannot run ${harness}"
	text = Str.from_utf8_lossy(output.stdout_bytes)
	if (output.status != Exited(0)) return Err("The manual check failed:\n${text}${Str.from_utf8_lossy(output.stderr_bytes)}")
	last = text.trim_end().split_on("\n").last() ?? ""
	pages = last.drop_prefix("Checked ").drop_suffix(" manual pages.")
	if (last != "Checked ${pages} manual pages." or !U64.from_str(pages).is_ok()) return Err("Unexpected harness output: ${last}")

	dest = root.join("dist")
	files = Files.walk!(stage.display(), [""], [])?
	for file in files.sort_with(Files.order) {
		out = dest.join(file.drop_prefix("${stage.display()}/"))
		dir = out.parent() ? |_| "Missing output directory"
		dir.create_all!() ? |_| "Cannot create ${dir.display()}"
		Path.unix(file).rename!(out) ? |_| "Cannot publish ${file}"
	}
	guide = dest.join("guide")
	if guide.is_dir!() ?? False {
		entries = guide.list!() ? |_| "Cannot list guide pages"
		for page in entries {
			name = (page.filename() ?? page).display()
			if name.ends_with(".html") and (page.type!() ?? Unknown) == IsFile {
				source = root.join("docs/pages").join(name.drop_suffix(".html").concat(".md"))
				if !(source.exists!() ? |_| "Cannot inspect ${source.display()}") {
					page.delete!() ? |_| "Cannot remove ${name}"
				}
			}
		}
	}
	Stdout.line!("Exported and link-checked ${pages} pages to dist/").map_err(|_| "Cannot write output")
}
