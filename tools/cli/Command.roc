## Parse user input before loading a project or touching the filesystem.
Command :: [].{
	Feature : { singular : Str, plural : Try(Str, [Default]), layout : [Inline, Context], api : Bool, access : [Policy, Public, OwnerPolicy, Owner] }
	Action : [
		Help(Str),
		New(Str),
		Generate(Feature),
		Check,
		Test,
		Build([Development, Release]),
		Serve,
		Doctor(Bool),
		Routes(Bool),
		OpenApi,
		CatalogInput(Str),
		Migrate(Str),
		SqlCheck(Try(Str, [None]), List(Str)),
		Manual,
		Export(Str, Str),
		Examples(List(Str)),
		Tool(List(Str)),
	]

	parse : List(Str) -> Try(Action, Str)
	parse = |args| match args {
		[] | ["help"] | ["-h"] | ["--help"] => Ok(Help(overview))
		["help", "all"] => Ok(Help(usage))
		["help", "generate"] | ["generate"] | ["generate", "-h"] | ["generate", "--help"] => Ok(Help(generate_help))
		["new", name] => Ok(New(name))
		["generate", .. as flags] => Ok(Generate(generate(flags)?))
		["migrate", .. as flags] => database(flags, Migrate)
		["sql", "check", .. as flags] => database(flags, Check)
		["setup"] | ["roc", "version"] | ["roc", _, _, ..] | ["build", _, _, ..] => Ok(Tool(args))
		["check"] => Ok(Check)
		["test"] => Ok(Test)
		["build"] => Ok(Build(Release))
		["build", "--dev"] => Ok(Build(Development))
		["dev"] => Ok(Serve)
		["doctor"] => Ok(Doctor(False))
		["doctor", "--production"] => Ok(Doctor(True))
		["routes"] => Ok(Routes(False))
		["routes", "--public"] => Ok(Routes(True))
		["openapi"] => Ok(OpenApi)
		["openapi", "--stdin", title] => Ok(CatalogInput(title))
		["docs"] | ["docs", "build"] => Ok(Manual)
		["docs", "check", .. as paths] => Ok(Examples(paths))
		["export", harness, manual] => Ok(Export(harness, manual))
		["bench", _, _] | ["bench-build"] | ["bench-chapters", _] => Ok(Tool(args))
		["bench", manual, counter, "--postgres"] => Ok(Tool(["bench-pg", manual, counter]))
		["dbos-codegen", _] | ["dbos-worker"] => Ok(Tool(args))
		["dbos-codegen", file, "--check"] => Ok(Tool(["dbos-check", file]))
		["dbos-worker", "--test"] => Ok(Tool(["dbos-test"]))
		_ => Err(usage)
	}
}

# Accept both --key=value and --key value. Only split the first equals sign.
option : Str, List(Str) -> Try({ value : Str, rest : List(Str) }, Str)
option = |arg, tail| match arg.split_first("=") {
	Ok(parts) => Ok({ value: parts.after, rest: tail })
	Err(_) => match tail {
		[value, .. as rest] => Ok({ value, rest })
		[] => Err("argument ${arg}: expected one argument")
	}
}

access : [Policy, Public, Owner], Bool -> Try([Policy, Public, OwnerPolicy, Owner], Str)
access = |write, scoped| match (write, scoped) {
	(Policy, False) => Ok(Policy)
	(Policy, True) => Ok(OwnerPolicy)
	(Public, False) => Ok(Public)
	(Owner, True) => Ok(Owner)
	(Public, True) => Err("Public writes are incompatible with --scope owner")
	(Owner, False) => Err("Owner writes require --scope owner")
}

generate : List(Str) -> Try(Command.Feature, Str)
generate = |args| {
	var $rest = args
	var $singular = ""
	var $plural = Err(Default)
	var $api = False
	var $layout = Inline
	var $scope = False
	var $write = Policy
	while !$rest.is_empty() {
		match $rest {
			[] => {
				break
			}
			["--json", .. as tail] => {
				$api = True
				$rest = tail
			}
			[arg, .. as tail] if !arg.starts_with("-") => {
				if (arg == "" or $singular != "") return Err(generate_help)
				$singular = arg
				$rest = tail
			}
			[arg, .. as tail] => {
				key = arg.split_first("=").map_ok(|parts| parts.before) ?? arg
				if (!["--plural", "--write-access", "--layout", "--scope"].contains(key)) return Err("unrecognized arguments: ${arg}")
				{ value, rest } = option(arg, tail)?
				$rest = rest
				match (key, value) {
					("--plural", _) => {
						$plural = Ok(value)
					}
					("--layout", "feature") | ("--layout", "context") => {
						$layout = if (value == "feature") Inline else Context
					}
					("--write-access", "policy") => {
						$write = Policy
					}
					("--write-access", "owner") => {
						$write = Owner
					}
					("--write-access", "public") => {
						$write = Public
					}
					("--scope", "owner") => {
						$scope = True
					}
					("--scope", _) => {
						return Err("--scope accepts only owner")
					}
					_ => {
						return Err("argument ${key}: invalid choice: '${value}'")
					}
				}
			}
		}
	}
	if ($singular == "") return Err(generate_help)
	Ok({ singular: $singular, plural: $plural, layout: $layout, api: $api, access: access($write, $scope)? })
}

database : List(Str), [Migrate, Check] -> Try(Command.Action, Str)
database = |args, action| {
	var $rest = args
	var $file = Err(None)
	var $paths = []
	while !$rest.is_empty() {
		match $rest {
			[] => {
				break
			}
			[arg, .. as tail] if arg == "--database" or arg.starts_with("--database=") => {
				if ($file != Err(None)) return Err(usage)
				{ value, rest } = option(arg, tail) ? |_| usage
				if (value == "") return Err(usage)
				$file = Ok(value)
				$rest = rest
			}
			[path, .. as tail] => {
				if (path.starts_with("-")) return Err("unrecognized arguments: ${path}")
				$paths = $paths.append(path)
				$rest = tail
			}
		}
	}
	match (action, $file) {
		(Migrate, Err(_)) => Err("Pass the database to write: --database FILE")
		(Migrate, Ok(file)) => if ($paths.is_empty()) Ok(Migrate(file)) else Err(usage)
		(Check, _) => Ok(SqlCheck($file, $paths))
	}
}

expect Command.parse([]) == Ok(Help(overview))
expect Command.parse(["generate", "--help"]) == Command.parse(["help", "generate"])
expect Command.parse(["build", "main.roc", "my app", "--opt=dev"]) == Ok(Tool(["build", "main.roc", "my app", "--opt=dev"]))
expect Command.parse(["build", "--dev"]) == Ok(Build(Development))
expect Command.parse(["openapi", "--stdin", "My app"]) == Ok(CatalogInput("My app"))
expect Command.parse(["generate", "Order", "--json"]) == Ok(Generate({ singular: "Order", plural: Err(Default), layout: Inline, access: Policy, api: True }))
expect Command.parse(["migrate", "--database=dev db.sqlite"]) == Ok(Migrate("dev db.sqlite"))
expect Command.parse(["sql", "check", "--database", "old", "--database=new"]) == Err(usage)
expect Command.parse(["routes", "--private"]) == Err(usage)
expect Command.parse(["action", "root"]) == Err(usage)
expect generate(["Note"]) == Ok({ singular: "Note", plural: Err(Default), layout: Inline, access: Policy, api: False })
expect generate(["Note", "--scope=owner"]) == Ok({ singular: "Note", plural: Err(Default), layout: Inline, access: OwnerPolicy, api: False })
expect generate(["--scope", "owner", "Note", "--json", "--write-access=owner", "--layout=context", "--plural", "Notes"]) == Ok({ singular: "Note", plural: Ok("Notes"), layout: Context, access: Owner, api: True })
expect generate(["Note", "--write-access", "public"]) == Ok({ singular: "Note", plural: Err(Default), layout: Inline, access: Public, api: False })
expect generate(["Note", "--write-access=public", "--scope=owner"]) == Err("Public writes are incompatible with --scope owner")
expect generate(["Note", "--write-access=owner"]) == Err("Owner writes require --scope owner")
expect generate(["Note", "--layout"]) == Err("argument --layout: expected one argument")
expect generate(["Note", "--unknown"]) == Err("unrecognized arguments: --unknown")
expect database(["queries", "--database=a=b", "more"], Check) == Ok(SqlCheck(Ok("a=b"), ["queries", "more"]))
expect database(["--database", "a", "--database=b"], Check) == Err(usage)
expect database(["--database=", "path"], Migrate) == Err(usage)
expect database(["query.sql"], Migrate) == Err("Pass the database to write: --database FILE")
expect database(["--database", "a", "query.sql"], Migrate) == Err(usage)

overview =
	\\usage: rook [-C DIR] COMMAND
	\\
	\\Start an app
	\\  setup                  Install the pinned Roc compiler and packages
	\\  new NAME               Create a starter app
	\\  dev                    Serve the app and reload on edits
	\\  generate Singular      Add a database-backed feature
	\\
	\\Check and build
	\\  check | test | build | doctor
	\\  routes | openapi | migrate | sql check | docs
	\\
	\\Use rook help generate for feature options or rook help all for every command.
	\\

generate_help =
	\\usage: rook generate Singular [OPTIONS]
	\\
	\\  rook generate Order        Add an order form with writes disabled
	\\  rook generate Note --json  Also expose JSON endpoints
	\\
	\\  --plural NAME              Override the plural module name
	\\  --layout feature|context   Keep one module (default) or split out the store
	\\  --scope owner              Authenticate and scope data to its owner
	\\  --write-access policy      Leave writes disabled until you edit the policy (default)
	\\  --write-access public      Allow anyone to write. Incompatible with --scope owner
	\\  --write-access owner       Allow owners to write. Requires --scope owner
	\\

usage =
	\\usage: rook [-C DIR] COMMAND
	\\
	\\  setup                       Install the pinned Roc compiler and packages
	\\
	\\App commands, for the app in DIR (default: the current directory):
	\\  new NAME                    Create NAME here from the starter (apps/NAME in a Rook checkout)
	\\  generate Singular [--json] [--plural P] [--write-access public|policy|owner]
	\\           [--layout feature|context] [--scope owner]
	\\                              Add a database-backed feature to the app
	\\  check | test                Run the compiler's checks or the app's expectations
	\\  build [--dev]               Build the app and print where it went; --dev compiles in
	\\                              seconds, into a slower program
	\\  dev                         Serve the app, rebuilding and restarting on edits
	\\  doctor [--production]       Check the compiler and the app, or its production settings
	\\  routes [--public]           Print the app's routes
	\\  openapi                     Print the app's OpenAPI document
	\\  migrate --database FILE     Apply the app's migrations to FILE
	\\  sql check [--database FILE] [PATH...]
	\\                              Prepare the app's SQL files against its schema
	\\  docs [build|check] [PATH...]
	\\                              Export the manual, or check the marked Roc examples
	\\
	\\For any Roc file, with no rook.toml:
	\\  build SOURCE OUTPUT [OPTIONS...]
	\\                              Build SOURCE unless nothing it reads has changed
	\\  roc COMMAND SOURCE [OPTIONS...]
	\\                              Run the pinned compiler with the pinned packages
	\\
	\\Repository commands:
	\\  openapi --stdin TITLE       Print the OpenAPI document of a catalog on stdin
	\\  export HARNESS MANUAL       Export the manual with the built harness and server
	\\  bench MANUAL COUNTER [--postgres] | bench-build | bench-chapters BINARY
	\\  dbos-codegen MANIFEST [--check] | dbos-worker [--test]
	\\
