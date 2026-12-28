import pf.Cmd
import pf.Duration
import pf.Env
import pf.OsStr
import pf.Path
import pf.Stdout
import Command
import Edit
import Files
import Project

Feature :: [].{
	create! : Path, Command.Feature => Try({}, Str)
	create! = |helper, options| {
		if (!valid(options.singular, 49)) return Err("Supply a singular PascalCase name such as Order.")
		name = options.plural ?? pluralize(options.singular)
		if (!valid(name, 51)) return Err("Use a PascalCase plural module name.")
		if (!(Path.unix("main.roc").is_file!() ?? False)) return Err("Create the application first with rook new NAME.")
		app = Project.load!()?
		if (app.entry != "${app.dir}/main.roc") return Err("Use generate in a Rook starter app: rook.toml sets [app].entry to something other than main.roc")
		root = Files.root!()?

		# The lock covers the read, the version assignment and the final rename.
		lock = Cmd.new(helper.to_os_str()).arg("lock-dir").stdin(Pipe).stdout(Pipe).stderr(Inherit).spawn!() ? |_| "Cannot lock the app"
		result = match lock.read!(Duration.seconds(30)) {
			Ok(Stdout(['1'])) => generate!(helper, root, app.dir, name, options)
			_ => Err("Cannot acquire the app directory lock")
		}
		_ = lock.close_stdin!()
		_ = lock.close!()
		result
	}
}

valid : Str, U64 -> Bool
valid = |name, max| {
	bytes = name.to_utf8()
	first = bytes.first() ?? 0
	first >= 'A' and first <= 'Z' and bytes.len() <= max and bytes.all(|b| (b >= 'A' and b <= 'Z') or (b >= 'a' and b <= 'z') or (b >= '0' and b <= '9'))
}

pluralize = |name| {
	lower = name.with_ascii_lowercased()
	if lower.ends_with("y") and lower.to_utf8().len() >= 2 and !["ay", "ey", "iy", "oy", "uy"].any(|ending| lower.ends_with(ending)) {
		return (if (name.ends_with("y")) name.drop_suffix("y") else name.drop_suffix("Y")).concat("ies")
	}
	if (["s", "x", "z", "ch", "sh"].any(|ending| lower.ends_with(ending))) name.concat("es") else name.concat("s")
}

kebab = |name| {
	var $out = []
	var $separate = False
	for b in name.to_utf8() {
		upper = b >= 'A' and b <= 'Z'
		if $separate and upper {
			$out = $out.append('-')
		}
		$separate = !upper
		$out = $out.append(b)
	}
	Str.from_utf8_lossy($out).with_ascii_lowercased()
}

template! = |root, name| Files.read!("${root}/tools/templates/${name}", 1048576)

generate! : Path, Str, Str, Str, Command.Feature => Try({}, Str)
generate! = |helper, root, dir, name, options| {
	if (Path.unix("${name}.roc").exists!() ?? True) return Err("${name} already exists.")
	path = kebab(name)
	table = "resource_".concat(path.replace_each("-", "_"))
	scope = options.access == Owner or options.access == OwnerPolicy
	app = dir.split_on("/").last() ?? ""
	starter = template!(root, "main.roc")?.replace_each("__APP__", app)
	source = Files.read!("main.roc", 16777216)?
	hello = Files.read!("${root}/examples/minimal/main.roc", 1048576) ?? ""
	main = Edit.register(if (!hello.is_empty() and source == hello) starter else source, starter, name, scope)?
	version = next_version!(table)?
	number = version.to_str()
	padding = "0000".to_utf8().drop_first(number.to_utf8().len())
	migration = "${Str.from_utf8_lossy(padding)}${number}_${table}.sql"
	sql = if scope {
		"CREATE TABLE ${table} (owner TEXT NOT NULL,id TEXT NOT NULL,title TEXT NOT NULL,PRIMARY KEY(owner,id))\n"
	} else {
		"CREATE TABLE ${table} (id TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL)\n"
	}
	modules = render!(root, options, { name, scope, path, table, number, migration })?
	folder = Path.unix("migrations")
	folder.create_all!() ? |_| "Cannot create migrations/"
	stage = Env.create_temp_dir_in!(Path.unix(dir), ".scratch-") ? |_| "Cannot stage the feature"
	result = install!(helper, stage, main, modules, migration, sql)
	stage.delete_all!() ? |_| "Cannot clean up ${stage.display()}"
	result?
	Stdout.line!("Created ${name}.roc and migrations/${migration}. Mounted /${path}.").map_err(|_| "Cannot write output")
}

next_version! : Str => Try(U32, Str)
next_version! = |table| {
	folder = Path.unix("migrations")
	if (!(folder.exists!() ? |_| "Cannot inspect migrations/")) return Ok(1)
	files = folder.list!() ? |_| "Cannot list migrations/"
	var $next = 1.U32
	for file in files {
		name = (file.filename() ?? file).display()
		if name.ends_with(".sql") and !name.starts_with(".") {
			if (name.ends_with("_${table}.sql")) return Err("Migration for ${table} already exists.")
			prefix = name.split_first("_").map_ok(|parts| parts.before) ?? ""
			first = prefix.to_utf8().first() ?? 0
			if first >= '0' and first <= '9' {
				version = U32.from_str(prefix) ? |_| "Invalid migration number: ${prefix}"
				if (version == 4294967295) return Err("No migration versions left")
				if version >= $next {
					$next = version + 1
				}
			}
		}
	}
	Ok($next)
}

Modules : List((Str, Str))

render! : Str, Command.Feature, { name : Str, scope : Bool, path : Str, table : Str, number : Str, migration : Str } => Try(Modules, Str)
render! = |root, options, { name, scope, path, table, number, migration }| {
	context = options.layout == Context
	api = options.api
	allow = options.access == Public or options.access == Owner
	store = template!(root, if (scope) "owner.store" else "resource.store")?.replace_each("__TABLE__", table)
	identity = if (scope) "import rook.Identity\n" else ""
	imports = "import pf.Sqlite\nimport sql.Postgres\nimport sql.Read\n${identity}"
	output = if (api) "import rook.Output\n" else ""
	segment = if (scope) "import rook.PathSegment\n" else ""
	base = template!(root, "Feature.roc.tmpl")?
	var $code = "${segment}${output}${base}"
	for (key, value) in [
		("ALLOW_WRITE", if (allow) "True" else "False"),
		("OWNER_ROUTES", if (scope) template!(root, "owner.routes")? else ""),
		("OWNER_ACTION", if (scope) "shop_action," else ""),
		("LAYER", if (scope) "Layer.guard([unauthorized], authorize!).routes" else "Layer.public"),
		("CONNECTION", if (scope) "{connection:Database.Connection,principal:Identity.Principal}" else "Database.Connection"),
		("STORE_IMPORTS", if (context) "${identity}import ${name}Store" else imports.trim_end()),
		("STORE_FUNCTIONS", if (context) "" else store),
		("STORE", if (context) "${name}Store." else ""),
		("JSON_SCHEMAS", if (api) template!(root, "api.schemas")?.trim() else ""),
		("JSON_ENDPOINTS", if (api) template!(root, "api.endpoints")?.trim() else ""),
		("JSON_ACTIONS", if (api) template!(root, "api.routes")?.trim() else ""),
		("FEATURE", name),
		("PATH", path),
		("TABLE", table),
		("VERSION", number),
		("MIGRATION", migration),
		("API_LOCATION", if (api) "api_show.href(id)" else "show.href(id)"),
	] {
		$code = $code.replace_each("__${key}__", value)
	}
	module = ("${name}.roc", $code)
	if (!context) return Ok([module])
	data = "${imports}import sql.Database\n\n${name}Store :: [].{\n${store}}\n"
	Ok([("${name}Store.roc", data), module])
}

# Format before publishing. Hard links never replace existing modules. If a
# link or the last rename fails, undo only links this invocation created.
install! : Path, Path, Str, Modules, Str, Str => Try({}, Str)
install! = |helper, stage, main, modules, migration, sql| {
	var $args = ["roc", "fmt"]
	for (name, text) in modules.append(("main.roc", main)) {
		file = stage.join(name).display()
		Files.write!(file, text)?
		$args = $args.append(file)
	}
	output = Cmd.new(helper.to_os_str()).args($args.map(OsStr.from_str)).run!() ? |_| "Cannot run roc fmt"
	if (output.status != Exited(0)) return Err("roc fmt failed:\n${Str.from_utf8_lossy(output.stdout_bytes)}${Str.from_utf8_lossy(output.stderr_bytes)}")
	Files.write!(stage.join(migration).display(), sql)?
	files = modules.map(|(name, _)| (name, name)).append((migration, "migrations/${migration}"))
	var $created = []
	for (name, dest) in files {
		link = Path.unix(dest)
		if !stage.join(name).hard_link!(link).is_ok() {
			rollback!($created)
			return Err("Cannot create ${dest}")
		}
		$created = $created.append(link)
	}
	if !stage.join("main.roc").rename!(Path.unix("main.roc")).is_ok() {
		rollback!($created)
		return Err("Cannot replace main.roc")
	}
	Ok({})
}

rollback! = |created| {
	for link in created {
		_ = Path.delete!(link)
	}
}

expect !valid("../Order", 49)
expect pluralize("City") == "Cities"
expect pluralize("Day") == "Days"
expect pluralize("Batch") == "Batches"
expect kebab("V2Notes") == "v2-notes"
expect kebab("OrderItems") == "order-items"
