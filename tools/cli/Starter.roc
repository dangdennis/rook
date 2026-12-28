import common.Files
import pf.Env
import pf.Path
import pf.Stdout

Starter :: [].{
	create! : Str, Str => Try({}, Str)
	create! = |root, name| {
		if (!valid_name(name)) return Err("Supply an app name using lowercase letters, numbers, hyphens or underscores.")
		cwd = Env.cwd!() ? |_| "Cannot read the current directory"
		here = cwd.to_str() ? |_| "The current directory must be valid UTF-8"
		local = here == root or here.starts_with("${root}/")
		parent = if (local) Path.unix(root).join("apps") else cwd
		dir = parent.join(name)
		template = Path.unix(root).join("tools/templates/simple.roc")
		bytes = template.read_bytes!() ? |_| "Cannot read ${template.display()}"
		text = Str.from_utf8(bytes) ? |_| "Invalid starter template"
		named = Str.join_with(text.split_on("__APP__"), name)
		libraries = if (local) relative(dir.display(), "${root}/libraries") else "vendor/rook"
		main = Str.join_with(named.split_on("../../libraries"), libraries)
		parent.create_all!() ? |_| "Cannot create ${parent.display()}"
		# Only write inside a directory we created exclusively.
		dir.create_dir!() ? |_| "Cannot create ${dir.display()}. Check that it does not already exist."
		if !local {
			vendor!(root, dir.join(libraries))?
		}
		dir.join("main.roc").write_bytes!(main.to_utf8()) ? |_| "Cannot write main.roc"
		dir.join("rook.toml").write_bytes!(manifest.to_utf8()) ? |_| "Cannot write rook.toml"
		serve = if Path.unix(root).join("tools/cli/main.roc").is_file!() ?? False {
			"cd \"${root}\"\n  ./scripts/roc run tools/cli/main.roc -C \"${dir.display()}\" dev"
		} else {
			"cd \"${dir.display()}\"\n  roc run rook dev"
		}
		Stdout.write!("Created ${dir.display()}. Serve it with:\n\n  ${serve}\n\nThen open http://127.0.0.1:3000/hello/you\n").map_err(|_| "Cannot write starter instructions")
	}
}

# scripts/kit reads the same list. Exclude unrelated libraries and build outputs.
vendor! : Str, Path => Try({}, Str)
vendor! = |root, dest| {
	packages = Files.read!("${root}/tools/templates/packages", 4096)?
	dest.create_all!() ? |_| "Cannot create ${dest.display()}"
	Path.unix(root).join("LICENSE").copy!(dest.join("LICENSE")) ? |_| "Cannot copy the Rook license"
	for package in packages.trim().split_on("\n") {
		src = Path.unix(root).join("libraries").join(package)
		target = dest.join(package)
		target.create_all!() ? |_| "Cannot create ${target.display()}"
		entries = src.list!() ? |_| "Cannot read ${src.display()}"
		for file in entries {
			name = file.filename() ? |_| "Invalid source path"
			if name.display().ends_with(".roc") and (file.is_file!() ?? False) {
				file.copy!(target.join(name.display())) ? |_| "Cannot copy ${file.display()}"
			}
		}
	}
	Ok({})
}

manifest = "[app]\nentry = \"main.roc\"\n\n[server]\nport = 3000\n"

valid_name : Str -> Bool
valid_name = |name| match name.to_utf8() {
	[first, .. as tail] if first >= 'a' and first <= 'z' and tail.len() <= 62 =>
		tail.all(|c| (c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '-' or c == '_')
	_ => False
}

# Both paths are absolute and normalized by the OS.
relative : Str, Str -> Str
relative = |source, target| {
	left = source.split_on("/")
	right = target.split_on("/")
	var $common = 0.U64
	while $common < left.len().min(right.len()) and left.get($common) == right.get($common) {
		$common = $common + 1
	}
	Str.join_with(List.repeat("..", left.len() - $common).concat(right.drop_first($common)), "/")
}

expect valid_name("store-2_dev")
expect !valid_name("../foo")
expect !valid_name("1bad")
expect !valid_name(Str.repeat("a", 64))
expect relative("/rook/apps/shop", "/rook/libraries") == "../../libraries"
expect relative("/tmp/shop", "/tmp/vendor/rook/libraries") == "../vendor/rook/libraries"
