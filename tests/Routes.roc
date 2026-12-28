import Catalog
import Check
import Client
import Server
import Tool
import Value

Routes :: [].{
	run! : Str => Try({}, Str)
	run! = |helper| {
		binary = ".build/fluent-route-tests"
		catalog = Catalog.inspect!(binary, [])?
		actions = catalog.actions
		spec = Catalog.spec!(helper, "routes", actions)?
		view = Catalog.at(spec, ["/versions/{owner}/{rev}/files/{file}/view", "post", "parameters"])?
		params = Value.items(view)
		Check.that!("a nested route's parameters are in order", params.map(|p| Value.text_at(p, ["name"])) == ["owner", "rev", "file"], Str.inspect(view))?
		Check.that!("and all required path parameters", params.all(|p| Value.matches(p, ["in"], "\"path\"") and Value.matches(p, ["required"], "true")), Str.inspect(view))?
		Check.that!("with the revision's integer schema", Value.matches(view, ["1", "schema", "type"], "\"integer\"") and Value.matches(view, ["1", "schema", "minimum"], "0"), Str.inspect(view))?
		rejections!(helper, actions)?
		Check.that!("a wildcard is marked", Value.matches(spec, ["paths", "/api/v1/files/{tail}", "get", "parameters", "0", "x-rook-wildcard"], "true"), Str.inspect(Catalog.at(spec, ["/api/v1/files/{tail}"])))?
		Check.that!("any method is x-rook-any", Value.defines(spec, ["paths", "/api/v1/ping", "x-rook-any"]), Str.inspect(Catalog.at(spec, ["/api/v1/ping"])))?
		Server.with!(binary, [], |port| round_trips!(port))?
		compiler!(helper)?
		Check.say!("Passed fluent route round trips, captures, OpenAPI, method checks, rejected literals and a rejected type swap.")?
		templates!(helper)
	}
}

rejections! = |helper, actions| {
	base = actions.find_first(|a| a.path.starts_with("/versions/")) ? |_| "No /versions/ route in the catalog"
	json_content = { media: "application/json", schema: "{\"type\":\"string\"}" }
	response = { status: 200, location: False, content: [json_content] }
	duplicates = [json_content, { ..json_content, media: "Application/JSON" }]
	closed = "{\"items\":{\"type\":\"object\",\"properties\":{},\"additionalProperties\":false,\"required\":[\"title\"]}}"
	param = { name: "limit", required: False, schema: "{\"type\":\"integer\"}" }
	for (action, diagnostic) in [
		({ ..base, responses: [response, response] }, "Duplicate response status"),
		({ ..base, responses: [{ ..response, content: duplicates }] }, "Duplicate media type"),
		({ ..base, body: duplicates }, "Duplicate media type"),
		({ ..base, body: [{ ..json_content, schema: closed }] }, "closed schema"),
		({ ..base, query: [param, param] }, "Duplicate parameter"),
	] {
		result = Catalog.openapi!(helper, "routes", [action])?
		rejected = match result {
			Ok(_) => Bool.False
			Err(message) => message.contains(diagnostic)
		}
		Check.that!("openapi rejects: ${diagnostic}", rejected, Str.inspect(result))?
	}
	open = Catalog.openapi!(helper, "open record", [{ ..base, body: [{ ..json_content, schema: "{\"required\":[\"title\"]}" }] }])?
	Check.that!("openapi accepts an open record with a required field", open.is_ok(), Str.inspect(open))
}

round_trips! = |port| {
	first = Client.get!(port, "/read/caf%C3%A9/chapter/2?newest=false&search=roc")?
	Check.that!("a typed page answers", first.status == 200, first.body)?
	page = Value.parse(first.body) ? |_| "Not a page: ${first.body}"
	Check.that!("its captures decode", Value.matches(page, ["address"], "{\"slug\": \"café\", \"chapter\": 2}"), first.body)?
	Check.that!("only missing fields use defaults", Value.matches(page, ["filters"], "{\"limit\": 10, \"newest\": false, \"search\": \"roc\"}"), first.body)?
	href = Value.text_at(page, ["href"])
	Check.that!("its link leaves defaults out", Value.defines(page, ["href"]) and !href.contains("limit"), first.body)?
	Check.that!("and leads back to the same page", Client.get!(port, href)?.body == first.body, href)?
	for suffix in ["limit=bad", "newest=maybe", "search=%FF", "search=%GG", "search=${Str.repeat("x", 41)}"] {
		reply = Client.get!(port, "/read/demo/chapter/1?${suffix}")?
		Check.that!("invalid query ${suffix} is 400", reply.status == 400 and reply.body.contains(suffix.split_first("=").map_ok(|parts| parts.before) ?? suffix), reply.body)?
	}
	invalid_query = Client.request!(port, "GET", "/read/demo/chapter/1?limit=bad&newest=maybe", "", [("Accept", "application/json")])?
	Check.that!("query errors identify both fields", invalid_query.status == 400 and Value.parses_with(invalid_query.body, ["errors", "0", "field"], "\"limit\"") and Value.parses_with(invalid_query.body, ["errors", "1", "field"], "\"newest\""), invalid_query.body)?
	Check.that!("an invalid chapter is 400", Client.get!(port, "/read/test/chapter/invalid")?.status == 400, "")?
	for path in ["/query-first", "/body-first"] {
		reply = Client.request!(port, "POST", "${path}?page=7", "hello", [("Content-Type", "text/plain")])?
		Check.that!("${path} reads the query and the body", reply.status == 200 and Value.parses_as(reply.body, "{\"page\": 7, \"text\": \"hello\"}"), reply.body)?
		for invalid in ["101", "bad", "-1", ""] {
			rejected = Client.request!(port, "POST", "${path}?page=${invalid}", "hello", [("Content-Type", "text/plain")])?
			Check.that!("${path} with page=${invalid} is rejected", rejected.status == 400, rejected.body)?
		}
	}
	for (path, tail) in [("/api/v1/files", ""), ("/api/v1/files/a/b%20c", "a/b c")] {
		reply = Client.get!(port, path)?
		Check.that!("the wildcard at ${path} captures ${Str.inspect(tail)}", reply.status == 200 and Value.parses_as(reply.body, "{\"tail\": ${Json.to_str(tail)}, \"href\": ${Json.to_str(path)}}"), "${reply.status.to_str()} ${reply.body}")?
	}
	Check.that!("an exact route beats the wildcard", Client.get!(port, "/api/v1/files/index")?.body == "exact", "")?
	Check.that!("an encoded slash is not a separator", Client.get!(port, "/api/v1/files/a%2Fb")?.status == 404, "")?
	Check.that!("a dot segment is 400", Client.get!(port, "/api/v1/files/a/..")?.status == 400, "")?
	Check.that!("a path outside the mount is 404", Client.get!(port, "/files/a")?.status == 404, "")?
	Check.that!("any method reaches ping", Client.request!(port, "PUT", "/api/v1/ping", "", [])?.body == "pong", "")?
	json = [("Content-Type", "application/json")]
	form = [("Content-Type", "application/x-www-form-urlencoded")]
	note = Client.request!(port, "POST", "/notes", "{\"title\":\"Hi\"}", json)?
	Check.that!("a handler reads a JSON body with ?", note.status == 200 and note.body == "Hi", "${note.status.to_str()} ${note.body}")?
	for (body, headers, status, name) in [("{\"title\":\"\"}", json, 422, "an empty title"), ("{}", json, 400, "a body without a title"), ("{\"title\":\"Hi\"}", [("Content-Type", "text/plain")], 415, "a text body"), (Client.form([("title", "Hi")]), form, 415, "a form")] {
		Check.that!("${name} sent to a JSON body is ${status.to_str()}", Client.status!(port, "POST", "/notes", body, headers)? == status, "")?
	}
	draft = Client.request!(port, "POST", "/notes/draft", Client.form([("title", "Hi")]), form)?
	Check.that!("a handler reads a form's input with ?", draft.status == 200 and draft.body == "Hi", "${draft.status.to_str()} ${draft.body}")?
	again = Client.request!(port, "POST", "/notes/draft", Client.form([("title", "")]), form)?
	Check.that!("and shows a refused form again", again.status == 422 and again.body == "again: ", "${again.status.to_str()} ${again.body}")?
	Check.that!("JSON sent to a form body is 415", Client.status!(port, "POST", "/notes/draft", "{\"title\":\"Hi\"}", json)? == 415, "")?
	Check.that!("a handler reads the request time with ?", Client.get!(port, "/clock")?.body == "set", "")?
	recorded = Client.request!(port, "GET", "/client", "", [("X-Real-IP", "203.0.113.7")])?
	Check.that!("a handler reads the client address with ?", recorded.status == 200 and recorded.body == "203.0.113.7", "${recorded.status.to_str()} ${recorded.body}")?
	Check.that!("a request without the proxy's header has no client address", Client.get!(port, "/client")?.status == 500, "")?
	Check.that!("a request with two X-Real-IP headers has no client address", Client.request!(port, "GET", "/client", "", [("X-Real-IP", "203.0.113.7"), ("X-Real-IP", "198.51.100.1")])?.status == 500, "")?
	upload = |disposition| "--b\r\nContent-Disposition: form-data; name=\"f\"${disposition}\r\n\r\nhi\r\n--b--\r\n"
	multipart = [("Content-Type", "multipart/form-data; boundary=b")]
	named = Client.request!(port, "POST", "/upload", upload("; filename=\"../a.txt\""), multipart)?
	Check.that!("a handler reads a file name with ?", named.status == 200 and named.body == "a.txt", "${named.status.to_str()} ${named.body}")?
	Check.that!("a text field has no file name", Client.request!(port, "POST", "/upload", upload(""), multipart)?.status == 500, "")?
	mounted = "/api/v1/users/sam/files/a/b"
	user = Client.get!(port, mounted)?.body
	Check.that!("a mounted wildcard keeps its parent capture", Value.parses_as(user, "{\"user\": \"sam\", \"tail\": \"a/b\", \"href\": ${Json.to_str(mounted)}}"), user)?
	for (owner, file) in [("one", "two"), ("a/b", "café ?#"), ("%2F", "100%")] {
		path = "/versions/${Client.quote(owner)}/16/files/${Client.quote(file)}/view"
		reply = Client.request!(port, "POST", path, "", [])?
		expected = "{\"owner\": ${Json.to_str(owner)}, \"revision\": \"16\", \"file\": ${Json.to_str(file)}, \"href\": ${Json.to_str(path)}}"
		Check.that!("${path} round-trips its captures", reply.status == 200 and Value.parses_as(reply.body, expected), "${reply.status.to_str()} ${reply.body}")?
		Check.that!("GET ${path} is 405", Client.get!(port, path)?.status == 405, "")?
	}
	for path in ["/versions/one/x/files/two/view", "/versions/%2E/2/files/two/view", "/versions/one/2/files/%2e%2e/view"] {
		Check.that!("POST ${path} is 400", Client.status!(port, "POST", path, "", [])? == 400, "")?
	}
	for revision in ["0x10", "1_6", "+16", "016", "-16", "1e1"] {
		path = "/versions/one/${revision}/files/two/view"
		Check.that!("POST ${path} is 400", Client.status!(port, "POST", path, "", [])? == 400, "")?
	}
	shift = Client.get!(port, "/shelves/16/offsets/-2")?
	Check.that!("a U64 and an I64 capture round-trip", shift.status == 200 and Value.parses_as(shift.body, "{\"shelf\": 16, \"offset\": -2, \"href\": \"/shelves/16/offsets/-2\"}"), "${shift.status.to_str()} ${shift.body}")?
	for path in ["/shelves/016/offsets/-2", "/shelves/+16/offsets/-2", "/shelves/16/offsets/-02", "/shelves/16/offsets/-0", "/shelves/16/offsets/+2"] {
		Check.that!("GET ${path} is 400", Client.status!(port, "GET", path, "", [])? == 400, "")?
	}
	tally = Client.get!(port, "/tallies/16")?
	Check.that!("a single U64 capture round-trips", tally.status == 200 and Value.parses_as(tally.body, "{\"n\": 16, \"href\": \"/tallies/16\"}"), "${tally.status.to_str()} ${tally.body}")?
	for raw in ["0x10", "1_6", "+16", "016"] {
		Check.that!("GET /tallies/${raw} is 400", Client.status!(port, "GET", "/tallies/${raw}", "", [])? == 400, "")?
	}
	Check.that!("an empty segment is 404", Client.status!(port, "POST", "/versions/one/2/files//view", "", [])? == 404, "")
}

compiler! = |helper| {
	source = Tool.read!("tests/routes/main.roc")?
	layers = Tool.read!("tests/routes/layers.roc")?
	Tool.scratch_in!(
		"tests",
		".probe",
		|dir| {
			probe = "${dir}/main.roc"
			check! = |text, command, options| {
				Tool.write!(probe, text)?
				result = Tool.run!(helper, ["roc", command, probe].concat(options), "")?
				Ok((result.ok, result.output))
			}
			form = "${source}\nlogin_form = Route.post(\"/login\").body(Body.text_form({ username: \"\" }))\nwrong_name = login_form.form_target().names.usernam\n"
			(form_ok, form_output) = check!(form, "check", ["--no-cache"])?
			Check.that!("a form can only name a declared field", !form_ok and form_output.contains("field named usernam") and form_output.contains("username"), form_output)?

			swapped = "${source}\nwrong : Address -> Try(Str, [BadRequest(Str)])\nwrong = |a| route.href({ owner: a.rev, rev: a.owner, file: a.file })\n"
			(swap_ok, swap) = check!(swapped, "check", ["--no-cache"])?
			Check.that!("swapping two typed captures is a type error", !swap_ok and swap.contains("Revision") and swap.contains("PathSegment"), swap)?

			Tool.call!(".build/typed-layer-tests", [])?
			Check.that!("typed layers run", True, "")?
			for stack in ["authorize.then(session)", "authorize.when(|_| True)"] {
				(ok, output) = check!(layers.replace_each("session.then(authorize)", stack), "check", ["--no-cache"])?
				Check.that!("the layer stack ${stack} is a type error", !ok and output.contains("type mismatch") and output.contains("Layer"), output)?
			}

			for (expression, diagnostic) in [
				("Middleware.require_content_type([\"*/json\"])", "a media range is"),
				("Req.get(\"/\").accepts(\"text/*\")", "a media type is type/subtype"),
			] {
				(ok, output) = check!("${layers}\nrejected = ${expression}\n", "check", ["--no-cache"])?
				Check.that!("${expression} does not compile: ${diagnostic}", !ok and squash(output).contains(diagnostic), output)?
			}

			pinned = "\nchapter_link : Route.Endpoint({ id : Str, number : Str })\nchapter_link = Route.get(\"/books/:id/:number\").params({ id: Schema.string, number: Schema.string })\nlink_for : Str -> Try(Str, [BadRequest(Str)])\nlink_for = |id| chapter_link.href({ id, number: \"0004\" })\n"
			(link_ok, link) = check!("${source}${pinned}", "build", ["--output=${dir}/typed-link"])?
			Check.that!("a link with every parameter builds", link_ok, link)?
			(partial_ok, partial) = check!("${source}${pinned.replace_each("id, number: \"0004\"", "id")}", "build", ["--output=${dir}/typed-link"])?
			Check.that!("a link missing a parameter does not", !partial_ok and partial.contains("number"), partial)?

			for (original, replacement, diagnostic) in [
				("/read/:slug/chapter/:chapter", "/read/:slug/chapter/:page", "Missing route parameter page"),
				("/read/:slug/chapter/:chapter", "/read/:slug/chapter", "Extra route parameter"),
				("chapter.default(10)", "chapter.default(101)", "Query default violates its schema"),
				("search: slug.default(\"all\")", "search: chapter.default(1)", "same field names and types"),
				("chapter : U64", "chapter : Str", "same field names and types"),
				("limit: chapter.default(10)", "lmit: chapter.default(10)", "same field names and types"),
				("Schema.boolean.default(True)", "Schema.boolean.default(\"yes\")", "Bool"),
			] {
				Check.that!("the routes test declares ${original}", source.contains(original), "")?
				(ok, output) = check!(source.replace_each(original, replacement), "check", ["--no-cache"])?
				Check.that!("${replacement} is rejected: ${diagnostic}", !ok and squash(output).contains(diagnostic), output)?
			}

			for (declaration, diagnostic) in [
				("Route.get(\"/a/..\")", "no . or .. segments"),
				("Route.get(\"/users/:id/:id\")", "Duplicate route capture"),
				("Route.get(\"/a\").path(\"/\")", "because / adds nothing"),
				("Route.get(\"/a\").capture_with(\"Bad Name\", Route.text)", "a capture name has"),
				("Route.get(\"/read/:id\").href({})", "Bind route captures with .params"),
				("Route.get(\"/read/:id\").handle(|_| Ok(Res.no_content())).info.path", "Bind route captures with .params"),
				("reader.href({ slug: \"demo\", volume: 2.U64 })", "type mismatch"),
				("files.path(\"/child\")", "does not have a method named path"),
				("Route.get(\"/q\").query({ q: slug })", "QueryField"),
				("Route.content(\"Text/Plain\", JsonSchema.string)", "media type in lower case"),
				("Route.content(JsonSchema.string, \"text/plain\")", "MediaType"),
				("Res.redirect(\"//evil.example\")", "a local URL starts with one /"),
				("Route.response(4040, [])", "an HTTP status is from 100 to 599"),
				("Route.PathCodec.new({ parse: |s| Ok(s), format: |s| s, schema: JsonSchema.string, example: \"..\" })", "path segment other than . or .."),
			] {
				(ok, output) = check!("${source}\nrejected = ${declaration}\n", "check", ["--no-cache"])?
				Check.that!("${declaration} does not compile: ${diagnostic}", !ok and squash(output).contains(diagnostic), output)?
			}
			with_req = source.replace_each("import rook.Res\n", "import rook.Res\nimport rook.Req\n")
			unchecked = "${with_req}\nrejected : Req -> Res\nrejected = |req| Res.redirect(req.query(\"next\") ?? \"/\")\n"
			(redirect_ok, redirect) = check!(unchecked, "check", ["--no-cache"])?
			Check.that!("a redirect to a query value is a type error", !redirect_ok and redirect.contains("LocalUrl"), redirect)?

			for (expression, diagnostic) in [
				("Route.get(\"/a\").capture_with(\"id\", Route.text).wildcard(\"id\").handle(|_| Ok(Res.no_content())).info.path", "Duplicate route capture"),
			] {
				(ok, output) = check!("${source}\nexpect ${expression} == \"\"\n", "test", ["--no-cache"])?
				Check.that!("an expectation on an invalid route fails: ${diagnostic}", !ok and output.contains(diagnostic) and output.contains("0 compiler errors"), output)?
			}
			Ok({})
		},
	)
}

templates! = |helper| {
	for template in ["simple.roc", "main.roc"] {
		starter = Tool.read!("tools/templates/${template}")?
		Tool.scratch_in!(
			"tests",
			".probe",
			|dir| {
				probe = "${dir}/main.roc"
				for (method, valid) in [("get", Bool.False), ("post", Bool.True)] {
					action = "Route.${method}(\"/hello\").capture_with(\"other\", Route.text).handle(greet!)"
					Tool.write!(probe, starter.replace_each("[hello.handle(greet!)]", "[hello.handle(greet!), ${action}]"))?
					result = Tool.run!(helper, ["roc", "build", probe, "--output=${dir}/probe"], "")?
					if valid {
						Check.that!("the ${template} starter builds with a second route on POST", result.ok, result.output)?
					} else {
						Check.that!("the ${template} starter refuses a conflicting GET", !result.ok and result.output.contains("conflicts with GET"), result.output)?
					}
				}
				Ok({})
			},
		)?
	}
	Ok({})
}

squash : Str -> Str
squash = |text| Str.join_with(text.replace_each("\n", " ").replace_each("\t", " ").split_on(" ").keep_if(|word| !word.is_empty()), " ")

expect squash("a\n  b\tc ") == "a b c"
expect "a.b.c".replace_each(".", "-") == "a-b-c"
