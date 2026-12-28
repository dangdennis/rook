import Catalog
import Check
import Client
import Server
import Tool
import Value

Features :: [].{
	run! : Str => Try({}, Str)
	run! = |helper| {
		for args in [["help", "generate"], ["generate", "--help"]] {
			help = Tool.run!(helper, ["rook"].concat(args), "")?
			Check.that!("generator help explains owner access outside an app", help.ok and help.output.contains("--scope owner"), help.output)?
		}
		custom_startups!(helper)?
		Tool.mkdir!("apps")?
		Tool.scratch_in!("apps", "tmp", |dir| generated!(helper, dir))?
		Check.say!("Passed generated feature workflows on SQLite and PostgreSQL, route/spec inspection, and cross-domain ID rejection.")
	}
}

resource! = |helper, target, args| Tool.run!(helper, ["rook", "-C", target, "generate"].concat(args), "")

custom_startups! = |helper| {
	simple = Tool.read!("tools/templates/simple.roc")?
	database = Tool.read!("tools/templates/main.roc")?
	for (label, source, scope) in [
		("a piped initializer", simple.replace_each("init! = || Ok({})", "init! = || Ok({})\n    |> custom"), []),
		("a replaced program", simple.replace_each("program = Starter.program(routes, init!)", "program = other\n# program = Starter.program(routes, init!)"), []),
		("nested state", database.replace_each("{ db : Database.Connection }", "{ nested : { users : Identity.Registry }, db : Database.Connection }"), ["--scope", "owner"]),
		("a custom open", Str.concat(database.replace_each("db = Database.open!", "db = Custom.open!"), "\nkeep_state = |db| Ok({ db: db })\n"), ["--scope", "owner"]),
	] {
		Tool.scratch!(
			|dir| {
				main = "${dir}/main.roc"
				name = dir.split_on("/").last() ?? dir
				text = source.replace_each("__APP__", name)
				Tool.write!(main, text)?
				result = resource!(helper, dir, ["Note", "--json"].concat(scope))?
				Check.that!("a starter with ${label} is refused as custom", !result.ok and result.stderr.with_ascii_lowercased().contains("custom"), result.output)?
				Check.that!("and left as it was", Tool.read!(main)? == text and Tool.list!(dir)? == [main], Str.inspect(Tool.list!(dir)))
			},
		)?
	}
	Ok({})
}

helpers = [
	"helper_init! = || Ok({})",
	"keep_state = |db| Ok({ db: db })",
	"startup_hint = \"program = Starter.program(routes, init!)\"",
	"# Later: users : Identity.Registry",
]

generated! = |helper, dir| {
	main = "${dir}/main.roc"
	simple = Tool.read!("tools/templates/simple.roc")?
	Tool.write!(main, "${simple.replace_each("Hello,", "Welcome,")}\n\n${Str.join_with(helpers, "\n\n")}\n")?
	Tool.call!("scripts/roc", ["fmt", main])?
	Tool.call!(helper, ["build", main, ".build/simple-feature-tests", "--opt=speed"])?
	Server.with!(
		".build/simple-feature-tests",
		[("ROOK_BACKEND", "invalid")],
		|port| Check.that!("the edited starter answers", Client.get!(port, "/hello/roc")?.body == "Welcome, roc!", ""),
	)?
	original = Tool.read!(main)?
	for flags in [["--write-access=owner"], ["--scope", "owner", "--write-access", "public"], ["--layout", "other"]] {
		refused = resource!(helper, dir, ["Order"].concat(flags))?
		Check.that!("invalid feature options leave the starter intact", !refused.ok and Tool.read!(main)? == original and !Tool.exists!("${dir}/Orders.roc"), refused.output)?
	}
	for (singular, args) in [
		("Order", ["--json", "--write-access", "public"]),
		("Invoice", ["--layout=context"]),
		("Note", ["--json", "--write-access", "owner", "--layout", "context", "--scope", "owner"]),
	] {
		result = resource!(helper, dir, [singular].concat(args))?
		Check.that!("rook resource ${singular} ${Str.join_with(args, " ")}", result.ok, result.output)?
	}
	Check.that!("a context layout keeps its store apart", Tool.exists!("${dir}/InvoicesStore.roc") and !Tool.exists!("${dir}/OrdersStore.roc"), "")?
	text = Tool.read!(main)?
	Check.that!("the starter's own definitions survive", helpers.all(|definition| text.contains(definition)), text)?
	feature = "${dir}/Orders.roc"
	orders = Tool.read!(feature)?
	limit = "Schema.text({ trim: True, min_bytes: 1, max_bytes: 160 })"
	Check.that!("Orders declares its title limit once", orders.split_on(limit).len() == 2, orders)?
	Tool.write!(feature, orders.replace_each(limit, "Schema.text({ trim: True, min_bytes: 1, max_bytes: 80 })"))?
	before = Tool.read!(main)?
	again = resource!(helper, dir, ["Order", "--json", "--write-access", "public"])?
	Check.that!("a duplicate resource is refused", !again.ok and Tool.read!(main)? == before, again.output)?
	binary = ".build/generated-feature-tests"
	Tool.call!(helper, ["build", main, binary, "--opt=speed"])?
	catalog = Catalog.inspect!(binary, [("ROOK_BACKEND", "invalid")])?
	spec!(helper, catalog.actions)?
	Tool.scratch!(|tmp| exercise!(binary, [("ROOK_BACKEND", "sqlite"), ("ROOK_DB", "${tmp}/app.sqlite")]))?
	exercise!(binary, [("ROOK_BACKEND", "postgres")])?
	Tool.write!(main, "${before}\nwrong : Invoices.Id -> Str\nwrong = |id| Orders.show.href(id)\n")?
	check = Tool.run!(helper, ["roc", "check", main, "--no-cache"], "")?
	Check.that!("an Invoices.Id is not an Orders.Id", !check.ok and check.output.contains("Invoices.Id") and check.output.contains("Orders.Id"), check.output)
}

spec! = |helper, actions| {
	spec = Catalog.spec!(helper, "test", actions)?
	at = |path| Catalog.at(spec, path) ?? spec
	page = "[{\"in\": \"query\", \"name\": \"limit\", \"required\": false, \"schema\": {\"type\": \"integer\", \"minimum\": 1, \"maximum\": 100, \"default\": 50}}, {\"in\": \"query\", \"name\": \"offset\", \"required\": false, \"schema\": {\"type\": \"integer\", \"minimum\": 0, \"maximum\": 100000, \"default\": 0}}]"
	for path in ["/orders", "/api/orders"] {
		Check.that!("GET ${path} pages with limit and offset", Value.is(at([path, "get", "parameters"]), page), Str.inspect(at([path, "get", "parameters"])))?
		Check.that!("GET ${path} documents invalid queries", Value.defines(at([path, "get", "responses"]), ["400"]), "")?
		content = at([path, "post", "requestBody", "content"])
		title = Value.at(content, [Value.keys(content).first() ?? "", "schema", "properties", "title"]) ?? content
		Check.that!("POST ${path} documents the 80-byte title in words", Value.text_at(title, ["description"]).contains("80 UTF-8 bytes") and !Value.defines(title, ["maxLength"]), Str.inspect(title))?
	}
	Check.that!("the catalog has 17 routes", actions.len() == 17, actions.len().to_str())?
	nested = at(["/shops/{shop}/notes/{id}", "get", "parameters"])
	Check.that!("a nested owner route names shop and id", Value.items(nested).map(|p| Value.text_at(p, ["name"])) == ["shop", "id"], Str.inspect(nested))?
	Check.that!("owner routes document 401", Value.defines(spec, ["paths", "/api/notes", "get", "responses", "401"]), "")?
	id_schema = at(["/api/orders/{id}", "get", "parameters", "0", "schema"])
	Check.that!("an id has a pattern", !Value.text_at(id_schema, ["pattern"]).is_empty(), Str.inspect(id_schema))?
	create = at(["/api/orders", "post"])
	Check.that!("the API creates from JSON only", Value.keys(Value.at(create, ["requestBody", "content"]) ?? create) == ["application/json"], Str.inspect(create))?
	resource = Value.at(create, ["requestBody", "content", "application/json", "schema"]) ?? create
	required = Value.items(Value.at(resource, ["required"]) ?? resource).map(|field| Value.text_at(field, []))
	properties = Value.keys(Value.at(resource, ["properties"]) ?? resource)
	Check.that!("id and title are its required properties", same_set(required, ["id", "title"]) and same_set(properties, ["id", "title"]), Str.inspect(resource))?
	created = Value.at(create, ["responses", "201", "content", "application/json", "schema", "properties", "id"]) ?? create
	sent = Value.at(resource, ["properties", "id"]) ?? create
	Check.that!("the id schema is one schema everywhere", Value.same(sent, created) and Value.same(sent, id_schema), Str.inspect((sent, created, id_schema)))?
	Check.that!("a create names its Location", Value.defines(create, ["responses", "201", "headers", "Location"]), "")?
	Check.that!("the HTML-only invoices have no API", !Value.defines(spec, ["paths", "/api/invoices"]), "")
}

exercise! = |binary, base| {
	principals = "[{\"owner\":\"one\",\"token\":\"first-test-credential-with-entropy\"},{\"owner\":\"two\",\"token\":\"second-test-credential-with-entropy\"}]"
	env = base.append(("ROOK_PRINCIPALS", principals))
	Server.with!(
		binary,
		env,
		|port| {
			status! = |method, path, body, headers| Client.status!(port, method, path, body, headers)
			form = [("Content-Type", "application/x-www-form-urlencoded"), ("Origin", "http://127.0.0.1:${port.to_str()}")]
			api = [("Content-Type", "application/json")]
			a = api.append(("Authorization", "Bearer first-test-credential-with-entropy"))
			b = api.append(("Authorization", "Bearer second-test-credential-with-entropy"))
			Check.that!("notes need a principal", status!("GET", "/api/notes", "", [])? == 401, "")?
			Check.that!("one creates a note", status!("POST", "/api/notes", "{\"id\": \"shared\", \"title\": \"private\"}", a)? == 201, "")?
			Check.that!("two cannot see it", status!("GET", "/api/notes/shared", "", b)? == 404, "")?
			Check.that!("two has no notes", Value.parses_as(Client.request!(port, "GET", "/api/notes", "", b)?.body, "[]"), "")?
			Check.that!("two creates a note with the same id", status!("POST", "/api/notes", "{\"id\": \"shared\", \"title\": \"other\"}", b)? == 201, "")?
			Check.that!("one still sees its own", Value.parses_with(Client.request!(port, "GET", "/api/notes/shared", "", a)?.body, ["title"], "\"private\""), "")?
			Check.that!("one reads its shop's note", status!("GET", "/shops/one/notes/shared", "", a)? == 200, "")?
			Check.that!("but not another shop's", status!("GET", "/shops/two/notes/shared", "", a)? == 404, "")?
			Check.that!("a shop's note needs a principal", status!("GET", "/shops/one/notes/shared", "", [])? == 401, "")?
			Check.that!("the starter route still answers", Client.get!(port, "/hello/roc")?.body == "Welcome, roc!", "")?
			for (path, headers, json, success) in [("/orders", form, Bool.False, 303), ("/api/orders", api, Bool.True, 201)] {
				key = if (json) "json-byte-limit" else "form-byte-limit"
				encode = |title| if (json) escaped_json([("id", key), ("title", title)]) else Client.form([("id", key), ("title", title)])
				for title in [Str.repeat("a", 81), Str.concat(Str.repeat("é", 40), "a")] {
					Check.that!("POST ${path} refuses an 81-byte title", status!("POST", path, encode(title), headers)? == 422, title)?
				}
				Check.that!("POST ${path} trims before it counts", status!("POST", path, encode("  ${Str.repeat("é", 40)}  "), headers)? == success, "")?
			}
			Check.that!("the orders page answers", status!("GET", "/orders", "", [])? == 200, "")?
			foreign = form.map(|(key, value)| if (key == "Origin") (key, "https://other.example") else (key, value))
			Check.that!("a form from another origin is 403", status!("POST", "/orders", "id=one&title=First", foreign)? == 403, "")?
			rejected = Client.request!(port, "POST", "/api/orders", "{\"id\":\"!\",\"title\":\"\"}", api)?
			Check.that!("the API reports both invalid fields", rejected.status == 422 and Value.parses_with(rejected.body, ["errors", "0", "field"], "\"id\"") and Value.parses_with(rejected.body, ["errors", "1", "field"], "\"title\""), rejected.body)?
			invalid = Client.request!(port, "POST", "/orders", "id=%3Cbad%3E&title=", form)?
			Check.that!("an invalid form is 422 and escaped", invalid.status == 422 and invalid.body.contains("&lt;bad&gt;") and invalid.body.contains("title:"), invalid.body)?
			created = Client.request!(port, "POST", "/orders", "id=one&title=First", form)?
			Check.that!("a form creates and redirects", created.status == 303 and Client.header(created, "Location") == Ok("/orders/one"), Str.inspect(created))?
			Check.that!("a taken id is 409", status!("POST", "/api/orders", "{\"id\":\"one\",\"title\":\"Another\"}", api)? == 409, "")?
			second = Client.request!(port, "POST", "/api/orders", "{\"id\":\"two\",\"title\":\"  Second  \"}", api)?
			location = Client.header(second, "Location") ?? ""
			Check.that!("the API creates and locates", second.status == 201 and location == "/api/orders/two", Str.inspect(second))?
			Check.that!("the new order reads back trimmed", Value.parses_as(Client.get!(port, location)?.body, "{\"id\": \"two\", \"title\": \"Second\"}"), "")?
			rows = Value.parse(Client.get!(port, "/api/orders")?.body) ? |err| "The orders list is not JSON: ${err}"
			Check.that!("the API lists the orders", Value.items(rows).len() > 1, Str.inspect(rows))?
			page = Client.get!(port, "/api/orders?limit=1&offset=1")?.body
			Check.that!("limit and offset page the list", Value.parses_as(page, "[${Str.inspect(Value.at(rows, ["1"]) ?? rows)}]"), page)?
			Check.that!("an out-of-range offset is rejected", status!("GET", "/api/orders?offset=100001", "", [])? == 400, "")?
			for path in ["/orders", "/api/orders"] {
				for (value, expected) in [("1", 200), ("100", 200), ("0", 400), ("101", 400), ("abc", 400)] {
					Check.that!("GET ${path}?limit=${value} is ${expected.to_str()}", status!("GET", "${path}?limit=${value}", "", [])? == expected, "")?
				}
			}
			Check.that!("an invalid id is 400", status!("GET", "/orders/bad%20id", "", [])? == 400, "")?
			Check.that!("a missing order is 404", status!("GET", "/api/orders/missing", "", [])? == 404, "")?
			Check.that!("an empty object is 400", status!("POST", "/api/orders", "{}", api)? == 400, "")?
			Check.that!("a form to the API is 415", status!("POST", "/api/orders", "id=x", form)? == 415, "")?
			Check.that!("the invoices page answers", status!("GET", "/invoices", "", [])? == 200, "")?
			Check.that!("their policy refuses a create", status!("POST", "/invoices", "id=test&title=T", form)? == 403, "")?
			Check.that!("invoices have no API", status!("GET", "/api/invoices", "", [])? == 404, "")
		},
	)?
	Server.with!(
		binary,
		env,
		|port| Check.that!("orders survive a restart", Value.parses_with(Client.get!(port, "/api/orders/one")?.body, ["title"], "\"First\""), ""),
	)
}

same_set : List(Str), List(Str) -> Bool
same_set = |a, b| a.all(|x| b.contains(x)) and b.all(|x| a.contains(x))

escaped_json : List((Str, Str)) -> Str
escaped_json = |pairs| "{${Str.join_with(pairs.map(|(name, value)| "${ascii(name)}: ${ascii(value)}"), ", ")}}"

ascii : Str -> Str
ascii = |text| {
	var $out = "\""
	var $code = 0
	var $pending = 0
	for byte in text.to_utf8() {
		if $pending > 0 {
			$code = $code * 64 + (byte % 64).to_u32()
			$pending = $pending - 1
			if $pending == 0 {
				$out = Str.concat($out, escape_code($code))
			}
		} else if byte >= 0xF0 {
			$code = (byte % 8).to_u32()
			$pending = 3
		} else if byte >= 0xE0 {
			$code = (byte % 16).to_u32()
			$pending = 2
		} else if byte >= 0xC0 {
			$code = (byte % 32).to_u32()
			$pending = 1
		} else if byte == '"' or byte == '\\' {
			$out = Str.concat($out, "\\${Str.from_utf8_lossy([byte])}")
		} else if byte < 0x20 {
			$out = Str.concat($out, escape_code(byte.to_u32()))
		} else {
			$out = Str.concat($out, Str.from_utf8_lossy([byte]))
		}
	}
	Str.concat($out, "\"")
}

escape_code : U32 -> Str
escape_code = |code|
	if code >= 0x10000 {
		high = 0xD800 + (code - 0x10000) // 0x400
		low = 0xDC00 + (code - 0x10000) % 0x400
		Str.concat(unit(high), unit(low))
	} else {
		unit(code)
	}

unit : U32 -> Str
unit = |code| {
	digit = |shift| Str.from_utf8_lossy(["0123456789abcdef".to_utf8().get(((code // shift) % 16).to_u64()) ?? '0'])
	"\\u${digit(4096)}${digit(256)}${digit(16)}${digit(1)}"
}

expect escaped_json([("id", "k"), ("title", "é\"a")]) == "{\"id\": \"k\", \"title\": \"\\u00e9\\\"a\"}"
expect ascii("😀") == "\"\\ud83d\\ude00\""
