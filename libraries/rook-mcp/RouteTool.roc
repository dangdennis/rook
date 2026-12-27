import rook.JsonSchema
import rook.JsonValue
import rook.MediaType
import rook.Req
import rook.Res
import rook.Route
import rook.Text
import rook.Uri

## Turns a tool call into a request for a route, and the route's answer into the tool's
## output.
RouteTool :: [].{

	## Where each argument goes. `loose` sends unknown arguments to the body, for a body
	## schema that allows more fields.
	Plan : {
		schema : JsonValue,
		method : [Get, Post, Put, Patch, Delete],
		pattern : Str,
		path : List(Str),
		query : List(Str),
		body : [NoBody, Json(List(Str)), Form(List(Str))],
		loose : Bool,
	}

	## Crashes for a route that cannot be a tool.
	plan : Route.Info -> Plan
	plan = |info| {
		where_ = "${info.method} ${info.path}"
		method = match info.method {
			"GET" => Get
			"POST" => Post
			"PUT" => Put
			"PATCH" => Patch
			"DELETE" => Delete
			_ => crash "Only a GET, POST, PUT, PATCH or DELETE route can be a tool, not ${where_}"
		}
		if !answers_data(info.responses) {
			crash "A tool answers JSON or plain text, and ${where_} documents neither"
		}
		content = match info.body {
			[] => { fields: [], required: [], rest: [], place: |_| NoBody }
			[one] => {
				object = body_object(one.schema.to_str()) ?? (crash "A tool's body is a JSON object with named properties, and that of ${where_} is not")
				{
					fields: object.fields,
					required: object.required,
					rest: object.rest,
					place: if one.media.is_json() {
						|names| Json(names)
					} else if one.media == "application/x-www-form-urlencoded" {
						|names| Form(names)
					} else {
						crash "A tool's body is JSON or a form, and that of ${where_} is not"
					},
				}
			}
			_ => crash "A tool has one body format, and ${where_} has more"
		}
		parameter = |item| (item.name, JsonValue.parse(item.schema.to_str()) ?? (crash "The schema of ${item.name} in ${where_} is not JSON"))
		properties = info.params.map(parameter).concat(info.query.map(parameter)).concat(content.fields)
		names = properties.map(|(name, _)| name)
		for name in names {
			if names.count_if(|other| other == name) > 1 {
				crash "${where_} has two fields named ${name}, which one set of tool arguments cannot hold"
			}
		}
		required = info.params.concat(info.query).keep_if(|item| item.required).map(|item| item.name).concat(content.required)
		more = content.rest.find_first(|(name, _)| name == "additionalProperties").map_ok(|(_, value)| value) ?? Bool(Bool.False)
		rest = content.rest.drop_if(|(name, _)| name == "additionalProperties")
		place = content.place
		{
			schema: Object(
				[
					("type", String("object")),
					("properties", Object(properties)),
					("required", Array(required.map(|name| String(name)))),
					("additionalProperties", more),
				].concat(rest),
			),
			method,
			pattern: info.path,
			path: info.params.map(|item| item.name),
			query: info.query.map(|item| item.name),
			body: place(content.fields.map(|(name, _)| name)),
			loose: more != Bool(Bool.False),
		}
	}

	## The request for one call. It keeps only the caller's time, address, request id and
	## nonce: no header, so no token or cookie.
	request : Plan, Req, JsonValue -> Try(Req, [BadArguments(Str)])
	request = |{ pattern, method, path: path_names, query: query_names, body, loose, .. }, caller, arguments| {
		fields = match arguments {
			Object(items) => items
			_ => return Err(BadArguments("The arguments must be an object"))
		}
		body_names = match body {
			NoBody => []
			Json(names) | Form(names) => names
		}
		known = |name| path_names.contains(name) or query_names.contains(name)
		for (name, _) in fields {
			if !known(name) and !body_names.contains(name) and !loose {
				return Err(BadArguments("Unknown argument: ${Text.truncate(name, 100)}"))
			}
			if fields.count_if(|(other, _)| other == name) > 1 {
				return Err(BadArguments("An argument is given twice"))
			}
		}
		params = path_names.map_try(
			|name| match arguments.get(name) {
				Ok(value) => Ok((name, scalar(name, value)?))
				Err(_) => Err(BadArguments("Missing argument: ${name}"))
			},
		)?
		query = scalars(arguments, query_names)?
		path = target(pattern, params)
		uri = if (query.is_empty()) path else "${path}?${Uri.build_query(query)}"
		base = match method {
			Get => Req.get(uri)
			Post => Req.post(uri)
			Put => Req.put(uri)
			Patch => Req.patch(uri)
			Delete => Req.delete(uri)
		}
		filled = match body {
			NoBody => base
			Json(_) => {
				sent : JsonValue
				sent = Object(fields.drop_if(|(name, _)| known(name)))
				base.with_body(sent.to_str().to_utf8()).with_header("Content-Type", "application/json")
			}
			Form(names) => base.with_form(scalars(arguments, names)?)
		}
		Ok(from_caller(filled, caller).with_header("Accept", "application/json").with_params(params).with_pattern(pattern))
	}

	## The output, always an object, or the message of a refusal.
	read : Res -> Try(JsonValue, [Refused(Str)])
	read = |res| {
		status = res.status().to_u16()
		media = match res.header("Content-Type") {
			Ok(value) => MediaType.from_header(value).map_err(|_| Missing)
			Err(_) => Err(Missing)
		}
		if status >= 500 {
			return Err(Refused("The app could not answer. Try again later."))
		}
		if status >= 400 {
			text = res.body_text()
			return Err(Refused(if (text.is_empty()) "The app refused with status ${status.to_str()}" else text))
		}
		if status >= 300 {
			return match res.header("Location") {
				Ok(location) => Ok(Object([("location", String(location))]))
				Err(_) => Err(Refused("The app answered with status ${status.to_str()}"))
			}
		}
		if res.body().is_empty() {
			return Ok(Object([]))
		}
		match media {
			Ok(kind) if kind.is_json() => match JsonValue.parse(res.body_text()) {
				Ok(Object(fields)) => Ok(Object(fields))
				Ok(value) => Ok(Object([("result", value)]))
				Err(_) => Err(Refused("The app's answer is not valid JSON"))
			}
			Ok(kind) if kind == "text/plain" => Ok(Object([("text", String(res.body_text()))]))
			_ => Err(Refused("This route answers a page or a file, which a tool cannot return"))
		}
	}
}

## Whether some documented success can be a tool's output. A route that documents no
## success is given the benefit of the doubt.
answers_data : List(Route.Response) -> Bool
answers_data = |responses| {
	good = responses.keep_if(|response| response.status.to_u16() < 400)
	good.is_empty() or good.any(|response| response.content.is_empty() or response.content.any(|item| item.media.is_json() or item.media == "text/plain"))
}

body_object : Str -> Try({ fields : List((Str, JsonValue)), required : List(Str), rest : List((Str, JsonValue)) }, [NotAnObject])
body_object = |text| match JsonValue.parse(text) {
	Ok(Object(keys)) => {
		schema : JsonValue
		schema = Object(keys)
		if schema.get("type") != Ok(String("object")) {
			return Err(NotAnObject)
		}
		fields = match schema.get("properties") {
			Ok(Object(items)) => items
			_ => return Err(NotAnObject)
		}
		required = match schema.get("required") {
			Ok(Array(items)) => items.keep_oks(|item| item.as_str())
			_ => []
		}
		Ok({ fields, required, rest: keys.drop_if(|(name, _)| ["type", "properties", "required"].contains(name)) })
	}
	_ => Err(NotAnObject)
}

scalar : Str, JsonValue -> Try(Str, [BadArguments(Str)])
scalar = |name, value| match value {
	String(text) | Number(text) => Ok(text)
	Bool(flag) => Ok(if (flag) "true" else "false")
	_ => Err(BadArguments("${name} must be text, a number or true or false"))
}

scalars : JsonValue, List(Str) -> Try(List((Str, Str)), [BadArguments(Str)])
scalars = |arguments, names| {
	var $pairs = []
	for name in names {
		match arguments.get(name) {
			Ok(value) => {
				$pairs = $pairs.append((name, scalar(name, value)?))
			}
			Err(_) => {}
		}
	}
	Ok($pairs)
}

target : Str, List((Str, Str)) -> Str
target = |pattern, params| {
	value = |name| params.find_first(|(key, _)| key == name).map_ok(|(_, text)| text) ?? ""
	parts = pattern.split_on("/").map(
		|part| if part.starts_with(":") {
			Uri.percent_encode(value(part.drop_prefix(":")))
		} else if part.starts_with("*") {
			Str.join_with(value(part.drop_prefix("*")).split_on("/").map(Uri.percent_encode), "/")
		} else {
			part
		},
	)
	Str.join_with(parts, "/")
}

from_caller : Req, Req -> Req
from_caller = |built, caller| {
	timed = match caller.time() {
		Ok(at) => built.with_time(at)
		Err(_) => built
	}
	named = match caller.request_id() {
		Ok(id) => timed.with_request_id(id)
		Err(_) => timed
	}
	placed = match caller.client_address() {
		Ok(address) => named.with_client_address(address)
		Err(_) => named
	}
	placed.with_nonce(caller.nonce())
}

test_parameter : Str, Str, Bool -> Route.Parameter
test_parameter = |name, kind, required| { name, required, schema: JsonSchema.of({ type: kind }) }

test_info : Str, Str, List(Route.Parameter), List(Route.Parameter), List(Route.Content) -> Route.Info
test_info = |method, path, params, query, body| { guarded: True, method, path, params, name: "test", body, query, responses: [] }

move : MediaType -> Route.Info
move = |media| test_info("POST", "/shelves/:shelf/*rest", [test_parameter("shelf", "string", True), test_parameter("rest", "string", True)], [test_parameter("dry", "boolean", False)], [Route.content(media, JsonSchema.record([("title", JsonSchema.string)]))])

parsed : Str -> JsonValue
parsed = |text| JsonValue.parse(text) ?? Null

build_request : Route.Info, Str -> Try(Req, [BadArguments(Str)])
build_request = |route, arguments| RouteTool.request(RouteTool.plan(route), Req.post("/mcp"), parsed(arguments))

# Values cannot leave their place in the URL.
expect match build_request(move("application/json"), "{\"shelf\":\"a/../b?c#d\",\"rest\":\"x y/z\",\"dry\":true,\"title\":\"&dry=no\"}") {
	Ok(req) => req.target() == "/shelves/a%2F..%2Fb%3Fc%23d/x%20y/z?dry=true" and req.param("shelf") == Ok("a/../b?c#d") and req.text() == Ok("{\"title\":\"&dry=no\"}") and req.is_json()
	Err(_) => False
}

expect match build_request(move("application/x-www-form-urlencoded"), "{\"shelf\":\"a\",\"rest\":\"b\",\"title\":\"x&shelf=c\"}") {
	Ok(req) => req.form_list() == Ok([("title", "x&shelf=c")]) and req.query_str() == ""
	Err(_) => False
}

# The handler never sees the caller's token, cookie or other headers.
expect {
	caller = Req.post("/mcp").with_header("Authorization", "Bearer secret").with_header("Cookie", "session=x").with_header("X-Forwarded-For", "1.2.3.4").with_request_id("abc")
	match RouteTool.request(RouteTool.plan(test_info("GET", "/books", [], [], [])), caller, Object([])) {
		Ok(req) => req.headers().map(|header| header.name.with_ascii_lowercased()) == ["accept"] and req.request_id() == Ok("abc")
		Err(_) => False
	}
}

expect
	["[]", "{\"shelf\":\"a\"}", "{\"shelf\":{},\"rest\":\"b\"}", "{\"shelf\":\"a\",\"rest\":\"b\",\"other\":1}", "{\"shelf\":\"a\",\"rest\":\"b\",\"rest\":\"c\"}"]
		.all(|arguments| build_request(move("application/json"), arguments).is_err())

expect RouteTool.plan(move("application/json")).schema.to_str() == "{\"type\":\"object\",\"properties\":{\"shelf\":{\"type\":\"string\"},\"rest\":{\"type\":\"string\"},\"dry\":{\"type\":\"boolean\"},\"title\":{\"type\":\"string\"}},\"required\":[\"shelf\",\"rest\",\"title\"],\"additionalProperties\":false}"

expect RouteTool.read(Res.json({ id: 1.I64 })) == Ok(parsed("{\"id\":1}"))
expect RouteTool.read(Res.json([1.I64])) == Ok(parsed("{\"result\":[1]}"))
expect RouteTool.read(Res.text("hi")) == Ok(parsed("{\"text\":\"hi\"}"))
expect RouteTool.read(Res.no_content()) == Ok(Object([]))
expect RouteTool.read(Res.redirect("/books/1")) == Ok(parsed("{\"location\":\"/books/1\"}"))
expect RouteTool.read(Res.text("no such book").with_status(404)) == Err(Refused("no such book"))
expect RouteTool.read(Res.text("stack trace").with_status(500)) == Err(Refused("The app could not answer. Try again later."))
expect RouteTool.read(Res.html("<p>hi</p>")).is_err()
