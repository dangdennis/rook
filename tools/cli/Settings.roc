import rook.JsonValue

Hook : [Routes, Doctor, Migrate]

parse_hook : Str -> Try(Hook, Str)
parse_hook = |name| match name {
	"routes" => Ok(Routes)
	"doctor" => Ok(Doctor)
	"migrate" => Ok(Migrate)
	_ => Err("app.inspect takes routes, doctor and migrate")
}

## The supported rook.toml subset. All paths are relative to the app unless absolute.
Settings := {
	entry : Str,
	options : List(Str),
	hooks : List(Hook),
	dev_options : List(Str),
	watch : List(Str),
	queries : Str,
	port : Try(U16, [Unset]),
	port_env : Str,
}.{
	is_eq : _

	defaults : Settings
	defaults = Settings.{
		entry: "main.roc",
		options: ["--opt=dev"],
		hooks: [Routes],
		dev_options: ["--opt=dev"],
		watch: ["."],
		queries: "queries",
		port: Err(Unset),
		port_env: "ROOK_PORT",
	}

	parse : Str -> Try(Settings, Str)
	parse = |source| {
		var $settings = defaults
		var $tables = []
		var $table = ""
		var $keys = []
		for (at, item) in statements(source)? {
			if item.starts_with("[") {
				if (!item.ends_with("]")) return Err("${at}: expected ]")
				name = item.drop_prefix("[").drop_suffix("]").trim()
				if (!["app", "development", "server", "database"].contains(name)) return Err("${at}: unknown table [${name}]")
				if ($tables.contains(name)) return Err("${at}: [${name}] appears twice")
				$tables = $tables.append(name)
				$table = name
			} else {
				if ($table == "") return Err("${at}: put settings under a [table]")
				parts = item.split_first("=") ? |_| "${at}: expected key = value"
				name = parts.before.trim()
				key = "${$table}.${name}"
				if ($keys.contains(key)) return Err("${at}: ${name} appears twice")
				$keys = $keys.append(key)
				$settings = apply($settings, key, parts.after.trim()) ? |problem| "${at}: ${problem}"
			}
		}
		Ok($settings)
	}
}

# Join multiline arrays and retain the starting line for diagnostics.
statements : Str -> Try(List((Str, Str)), Str)
statements = |source| {
	var $items = []
	var $line = 0.U64
	var $pending = []
	var $at = ""
	for raw in source.split_on("\n") {
		$line = $line + 1
		line = uncomment(raw).trim()
		if !line.is_empty() {
			if $pending.is_empty() {
				$at = "rook.toml:${$line.to_str()}"
			}
			$pending = $pending.append(line)
			if line.ends_with("]") or ($pending.len() == 1 and !starts_array(line)) {
				$items = $items.append(($at, Str.join_with($pending, "\n")))
				$pending = []
			}
		}
	}
	if (!$pending.is_empty()) return Err("${$at}: unterminated array")
	Ok($items)
}

# Comment markers inside quoted paths are ordinary characters.
uncomment : Str -> Str
uncomment = |line| {
	var $quoted = False
	var $escape = False
	var $index = 0.U64
	bytes = line.to_utf8()
	for c in bytes {
		if $escape {
			$escape = False
		} else if c == '\\' and $quoted {
			$escape = True
		} else if c == '"' {
			$quoted = !$quoted
		} else if c == '#' and !$quoted {
			return Str.from_utf8_lossy(bytes.take_first($index))
		}
		$index = $index + 1
	}
	line
}

starts_array = |line| match Str.split_first(line, "=") {
	Ok(pair) => pair.after.trim().starts_with("[")
	Err(_) => False
}

string : Str, Str -> Try(Str, Str)
string = |key, raw| {
	value : Str
	value = JsonValue.parse_typed(raw) ? |_| "${key} must be a string"
	if (value == "" or value.to_utf8().contains(0)) return Err("${key} must be a nonempty string without NUL")
	Ok(value)
}

strings : Str, Str -> Try(List(Str), Str)
strings = |key, raw| {
	body = raw.drop_suffix("]").trim_end()
	json = if (raw.ends_with("]") and body.ends_with(",") and body.drop_suffix(",").trim_end() != "[") body.drop_suffix(",").concat("]") else raw
	values : List(Str)
	values = JsonValue.parse_typed(json) ? |_| "${key} must be a list of strings"
	if (values.any(|v| v.to_utf8().contains(0))) return Err("${key} must not contain NUL")
	Ok(values)
}

apply : Settings, Str, Str -> Try(Settings, Str)
apply = |s, key, raw| match key {
	"app.entry" => Ok({ ..s, entry: string(key, raw)? })
	"app.output" => Err("Remove app.output. Rook reserves .rook/inspect for inspections. Use roc build --output for application builds.")
	"database.queries" => Ok({ ..s, queries: string(key, raw)? })
	"development.watch" => Ok({ ..s, watch: strings(key, raw)? })
	"app.options" | "development.options" => {
		options = strings(key, raw)?
		if (!options.all(|option| option.starts_with("--opt="))) return Err("${key} must contain only Roc optimization flags (--opt=...)")
		Ok(if (key == "app.options") { ..s, options } else { ..s, dev_options: options })
	}
	"app.inspect" => {
		hooks = strings(key, raw)?.map_try(parse_hook)?
		Ok({ ..s, hooks })
	}
	"server.port" => {
		problem = "server.port must be an integer from 1 to 65535"
		digits = raw.drop_prefix("+")
		if (!digits.to_utf8().all(|c| (c >= '0' and c <= '9') or c == '_') or digits.starts_with("_") or digits.ends_with("_") or digits.contains("__")) return Err(problem)
		port = U16.from_str(digits.replace_each("_", "")) ? |_| problem
		if (port == 0) return Err(problem)
		Ok({ ..s, port: Ok(port) })
	}
	"server.port_env" => {
		name = string(key, raw)?
		if (name.contains("=")) return Err("server.port_env must be an environment variable name")
		Ok({ ..s, port_env: name })
	}
	_ => Err("unknown setting ${key}")
}

expect Settings.parse("[app]\ninspect = [\"migrate\"]") == Ok({ ..Settings.defaults, hooks: [Migrate] })
expect Settings.parse("[app]\noutput = \"main\"").is_err()
expect Settings.parse("") == Ok(Settings.defaults)
expect Settings.parse("[app]\nentry = \"a#b.roc\" # test\ninspect = [\"routes\",\n \"doctor\", # c\n]\n[server]\nport = 3_000") == Ok({ ..Settings.defaults, entry: "a#b.roc", hooks: [Routes, Doctor], port: Ok(3000) })
expect Settings.parse("[app]\nentry = \"x\"\nentry = \"y\"") == Err("rook.toml:3: entry appears twice")
expect [
	"entry = \"x\"",
	"[app]\nentry = 'x'",
	"[app]\nentry = \"x",
	"[app]\n[app]",
	"[app]\ninspect = [1]",
	"[app]\ninspect = \"migrate\"",
	"[app]\ninspect = [\"deploy\"]",
	"[app]\noptions = [\"--emit=llvm\"]",
	"[development]\noptions = [\"--target=x64musl\"]",
	"[server]\nport = 0",
	"[server]\nport = \"80\"",
	"[server]\nport_env = \"A=B\"",
	"[app]\nentyr = \"main.roc\"",
	"[deploy]",
].all(|text| Settings.parse(text).is_err())
