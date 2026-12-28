## Restrict edits to whole starter declarations or explicit insertion markers.
## Never substitute a substring in a comment, string or custom initializer.
Edit :: [].{
	register : Str, Str, Str, Bool -> Try(Str, Str)
	register = |source, template, name, owner| {
		lines = source.split_on("\n")
		stock = template.split_on("\n")
		needs_sql = lines.contains("import host.Starter") and !lines.any(|line| declares(line, "migrations", "=") or line.trim() == "# rook: migrations")
		stored = if (needs_sql) promote(lines, stock)? else lines
		ready = if (owner and !has_registry(stored)) add_registry(stored, stock)? else stored
		var $out = ready
		for (key, line) in [
			("imports", "import ${name}"),
			("features", "    .concat(${name}.actions)"),
			("migrations", "    .append(${name}.migration)"),
		] {
			$out = insert($out, key, line)?
		}
		Ok(Str.join_with($out, "\n"))
	}
}

Lines : List(Str)

Block : { before : Lines, text : Str, after : Lines }

declares = |line, name, separator| line.starts_with(name) and line.drop_prefix(name).trim_start().starts_with(separator)

comment = |line| line.trim().is_empty() or line.trim_start().starts_with("#")

continued = |line| line.trim_start() != line or line.starts_with(".") or line.starts_with("|>")

# Include all indented continuations, even those following blank lines or comments.
block : Lines, Str, Str, Str -> Try(Block, Str)
block = |lines, name, separator, problem| {
	var $from = lines.len()
	var $to = 0.U64
	var $i = 0.U64
	var $active = False
	for line in lines {
		found = if (separator == "") line.trim_end() == name else declares(line, name, separator)
		if found {
			if ($from != lines.len()) return Err(problem)
			$from = $i
			$active = True
		} else if $active and !comment(line) and !continued(line) and !line.starts_with("}") and !line.starts_with("]") {
			$active = False
		}
		if $active and !comment(line) {
			$to = $i + 1
		}
		$i = $i + 1
	}
	if ($from == lines.len()) return Err(problem)
	text = Str.join_with(lines.take_first($to).drop_first($from), "\n").trim_end()
	Ok({ before: lines.take_first($from), text, after: lines.drop_first($to) })
}

replace = |part, text| part.before.concat(text.split_on("\n")).concat(part.after)

exact = |lines, name, separator, expected, replacement, problem| {
	part = block(lines, name, separator, problem)?
	if (part.text != expected) return Err(problem)
	Ok(replace(part, replacement))
}

db_context = "Context : Serve.Running({ db : Database.Connection })"

startup_error = "Custom startup detected. Register SQL migrations and application state explicitly."

state_error = "Register users : Identity.Registry and initialize it in custom application state before generating owner-scoped routes."

layout_error = "Expected the starter imports, actions and migrations in main.roc. See the feature layout guide."

promote : Lines, Lines -> Try(Lines, Str)
promote = |lines, stock| {
	init = block(stock, "init!", "=", startup_error)?
	program = block(stock, "program", "=", startup_error)?
	migrations = block(stock, "migrations", "=", startup_error)?
	stored = "migrations : List(Database.Migration)\n${migrations.text}\n\n${init.text}\n\n${program.text}"
	without_program = exact(lines, "program", "=", "program = Starter.program(routes, init!)", "", startup_error)?
	with_db = exact(without_program, "Context", ":", "Context : Serve.Running({})", db_context, startup_error)?
	configured = exact(with_db, "init!", "=", "init! = || Ok({})", stored, startup_error)?
	if ((configured.keep_if(|line| !comment(line)).first() ?? "") != "app [Context, program] {") return Err(startup_error)
	header = block(configured, "app [Context, program] {", "", startup_error)?
	if (!header.text.ends_with("}")) return Err(startup_error)
	var $libraries = "../../libraries"
	for raw in header.text.split_on("\n") {
		line = raw.trim()
		if (declares(line, "sql", ":")) return Err("Register the rook-sql dependency and migrations explicitly in this custom app header.")
		if declares(line, "rook", ":") {
			path = line.drop_prefix("rook").trim_start().drop_prefix(":").trim().drop_suffix(",")
			if (!path.starts_with("\"") or !path.ends_with("/rook/main.roc\"")) return Err(startup_error)
			$libraries = path.drop_prefix("\"").drop_suffix("/rook/main.roc\"")
		}
	}
	sql = "    sql: \"${$libraries}/rook-sql/main.roc\","
	dependencies = header.text.split_on("\n").drop_first(1)
	updated = header.before.append("app [Context, program] {").append(sql).concat(dependencies).concat(header.after)
	if (updated.contains("import sql.Database")) return Ok(updated)
	exact(updated, "import host.Starter", "", "import host.Starter", "import host.Starter\nimport sql.Database", startup_error)
}

type_body = |lines, name| {
	part = block(lines, name, ":", state_error) ?? { before: [], text: "", after: [] }
	stripped = part.text.split_on("\n").map(|line| line.split_first("#").map_ok(|p| p.before) ?? line)
	Str.join_with(stripped, "").replace_each(" ", "").replace_each("\t", "").drop_prefix(name).drop_prefix(":")
}

has_registry = |lines| {
	context = type_body(lines, "Context")
	if (!context.starts_with("Serve.Running(") or !context.ends_with(")")) return False
	state = context.drop_prefix("Serve.Running(").drop_suffix(")")
	record = if (state.starts_with("{")) state else type_body(lines, state)
	if (!record.starts_with("{") or !record.ends_with("}")) return False
	var $depth = 0.I64
	var $field = []
	for b in record.drop_prefix("{").drop_suffix("}").concat(",").to_utf8() {
		if b == ',' and $depth == 0 {
			if ($field == "users:Identity.Registry".to_utf8()) return True
			$field = []
		} else {
			$field = $field.append(b)
			if ['{', '[', '('].contains(b) {
				$depth = $depth + 1
			} else if ['}', ']', ')'].contains(b) {
				$depth = $depth - 1
			}
		}
	}
	False
}

unindent = |text| Str.join_with(text.split_on("\n").map(|line| line.trim_start()), "\n")

add_registry = |lines, stock| {
	context = "Context : Serve.Running({ db : Database.Connection, users : Identity.Registry })"
	updated = exact(lines, "Context", ":", db_context, context, state_error)?
	expected = block(stock, "init!", "=", state_error)?.text
	standalone = updated.any(|line| declares(line, "init!", "="))
	part = block(updated, if (standalone) "init!" else "program", "=", state_error)?
	body = unindent(part.text)
	if standalone {
		if (body != unindent(expected)) return Err(state_error)
	} else {
		field = unindent(expected).replace_each("init! =", "init!:")
		if (!body.starts_with("program = Serve.configured({\n") or !body.ends_with("\n${field},\n})")) return Err(state_error)
	}
	if (part.text.split_on("Ok({ db: db })").len() != 2) return Err(state_error)
	with_users = replace(part, part.text.replace_each("Ok({ db: db })", "Ok({ db, users: Credentials.required!()? })"))
	missing = ["import rook.Identity", "import host.Credentials"].keep_if(|line| !lines.contains(line))
	imports = Str.join_with(missing.append("import host.Serve"), "\n")
	exact(with_users, "import host.Serve", "", "import host.Serve", imports, state_error)
}

insert : Lines, Str, Str -> Try(Lines, Str)
insert = |lines, key, addition| {
	marker = "# rook: ${key}"
	matches = lines.keep_if(|line| line.trim() == marker)
	if (matches.len() > 1) return Err(layout_error)
	if matches.len() == 1 {
		return Ok(lines.map(|line| if (line.trim() == marker) "${addition}\n${line}" else line))
	}
	if (key == "imports") return exact(lines, "import host.Starter", "", "import host.Starter", "${addition}\nimport host.Starter", layout_error)
	actions = key == "features"
	name = if (actions) "actions" else "migrations"
	part = block(lines, name, "=", layout_error)?
	value = part.text.drop_prefix(name).trim_start().drop_prefix("=").trim()
	plain = value.starts_with("[")
	if (!plain and !(actions and value.starts_with("Layer.public("))) return Err(layout_error)
	parts = value.split_on(if (plain) "]" else "])")
	if (parts.len() < 2) return Err(layout_error)
	tail = (parts.last() ?? "").trim()
	method = if (actions) ".concat(" else ".append("
	field = if (actions) ".actions)" else ".migration)"
	if !tail.is_empty() {
		if (!tail.starts_with(method)) return Err(layout_error)
		for call in tail.split_on(method).drop_first(1) {
			if (!call.trim_end().ends_with(field)) return Err(layout_error)
			module = call.trim_end().drop_suffix(field)
			if (module.is_empty() or !module.to_utf8().all(|b| (b >= 'A' and b <= 'Z') or (b >= 'a' and b <= 'z') or (b >= '0' and b <= '9') or b == '_')) return Err(layout_error)
		}
	}
	Ok(replace(part, "${part.text}\n${addition}"))
}

expect !has_registry(["Context : Serve.Running({ nested : { users : Identity.Registry } })"])
expect has_registry(["Context : Serve.Running(State)", "State : { db : Database.Connection, users : Identity.Registry }"])
expect exact(["init! = || Ok({})", "# keep", "    |> custom"], "init!", "=", "init! = || Ok({})", "", startup_error) == Err(startup_error)
expect insert(["# rook: imports", "# rook: imports"], "imports", "import A") == Err(layout_error)
expect insert(["actions = Layer.public([", "    one,", "    two,", "])"], "features", "    .concat(Orders.actions)").is_ok()
