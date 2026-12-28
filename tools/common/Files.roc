import pf.Env
import pf.Path

Files :: [].{
	order = |a, b| byte_order(Str.to_utf8(a), Str.to_utf8(b))

	cwd! : () => Try(Str, Str)
	cwd! = || {
		path = Env.cwd!() ? |_| "Cannot locate the current directory"
		path.to_str().map_err(|_| "The working directory must be UTF-8")
	}

	# Resolve lexically, including paths for outputs that do not exist yet.
	resolve : Str, Str -> Str
	resolve = |dir, path| {
		full = if (path.starts_with("/")) path else "${dir}/${path}"
		parts = full.split_on("/").fold(
			[],
			|stack, part| match part {
				"" | "." => stack
				".." => stack.drop_last(1)
				_ => stack.append(part)
			},
		)
		"/".concat(Str.join_with(parts, "/"))
	}

	# The installed executable lives in bin/ beside its verified source/.
	# A source run uses the templates in the checkout instead.
	root! : Str => Try(Str, Str)
	root! = |origin| {
		exe = Env.exe_path!() ? |_| "Cannot locate the installed app"
		bin = exe.parent() ? |_| "Cannot locate the install directory"
		entry = bin.parent() ? |_| "Cannot locate the install directory"
		source = entry.join("source")
		if (source.join("tools/templates/simple.roc").is_file!() ?? False) return source.to_str().map_err(|_| "Invalid install path")
		checkout!(origin)
	}

	checkout! : Str => Try(Str, Str)
	checkout! = |origin| {
		cwd = if (origin == ".") Path.unix(cwd!()?) else Path.unix(origin)
		var $dir = Ok(cwd)
		while $dir.is_ok() {
			path = $dir ?? cwd
			if (path.join("tools/cli/main.roc").is_file!() ?? False) return path.to_str().map_err(|_| "Invalid checkout path")
			$dir = path.parent()
		}
		Err("This operation needs a Rook checkout.")
	}

	read! : Str, U64 => Try(Str, Str)
	read! = |name, max| {
		path = Path.unix(name)
		size = path.size_in_bytes!() ? |_| "Cannot read ${name}"
		if (size > max) return Err("${name} exceeds ${max.to_str()} bytes")
		data = path.read_bytes!() ? |_| "Cannot read ${name}"
		Str.from_utf8(data).map_err(|_| "Invalid UTF-8 in ${name}")
	}

	write! : Str, Str => Try({}, Str)
	write! = |path, text| Path.unix(path).write_bytes!(text.to_utf8()).map_err(|_| "Cannot write ${path}")

	# Recursive walks skip symlinks. Explicit file arguments are accepted regardless of suffix.
	walk! : Str, List(Str) => Try(List(Str), Str)
	walk! = |name, suffixes| walk_except!(name, suffixes, |_| False)

	walk_except! : Str, List(Str), (Str -> Bool) => Try(List(Str), Str)
	walk_except! = |name, suffixes, skip| {
		root = Path.unix(name)
		if !(root.is_dir!() ? |_| "Cannot read ${name}") {
			if (!(root.exists!() ?? False)) return Err("Cannot read ${name}")
			return Ok([name])
		}
		var $dirs = [root]
		var $files = []
		while !$dirs.is_empty() {
			dir = $dirs.last() ?? root
			$dirs = $dirs.drop_last(1)
			children = dir.list!() ? |_| "Cannot read ${dir.display()}"
			for child in children {
				if !skip((child.filename() ?? child).display()) {
					kind = child.type!() ? |_| "Cannot read ${child.display()}"
					path = child.to_str() ? |_| "Invalid UTF-8 path under ${name}"
					if kind == IsDir {
						$dirs = $dirs.append(child)
					} else if kind == IsFile and suffixes.any(|suffix| path.ends_with(suffix)) {
						$files = $files.append(path)
					}
				}
			}
		}
		Ok($files)
	}
}

expect Files.resolve("/a/b", "../c/./d") == "/a/c/d"
expect Files.resolve("/a/b", "/../../x") == "/x"

byte_order : List(U8), List(U8) -> [Before, Same, After]
byte_order = |left, right| {
	var $at = 0.U64
	while $at < left.len() and $at < right.len() {
		a = left.get($at) ?? 0
		b = right.get($at) ?? 0
		if a < b {
			return Before
		}
		if a > b {
			return After
		}
		$at = $at + 1
	}
	if (left.len() < right.len()) Before else if (left.len() > right.len()) After else Same
}
