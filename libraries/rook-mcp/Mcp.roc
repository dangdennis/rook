import rook.App
import rook.JsonValue
import rook.Codec
import rook.Req
import rook.Res
import rook.Route
import rook.Scope
import RouteTool

## Serve stateless MCP over Streamable HTTP. One endpoint accepts per-request
## versions (2026-07-28) and legacy `initialize` clients (2025-03-26 through
## 2025-11-25).
##
## Name the routes that are also tools, each with the scopes a caller needs:
##
## ```roc
## # Behind a guard that checks the access token and makes the routes' context. The
## # toolset is a local value so that it is built once, with the routes.
## mcp = {
##     tools = Mcp.toolset(
##         { name: "library", version: "1.0.0", instructions: "" },
##         [
##             Mcp.expose(list_books, { name: "list_books", description: "List my books.", scopes: ["books:read"] }),
##             Mcp.expose(add_book, { name: "add_book", description: "Add a book.", scopes: ["books:write"] }),
##         ],
##     )
##     Route.post("/mcp").handle(
##         |i| tools.serve!({ request: i.request, scopes: i.context.scopes, context: i.context.app }),
##     )
## }
## ```
##
## For tools of your own, use `server.receive` and `reply`, which leave authentication and
## scopes to you.
Mcp :: [].{

	## A tool the server offers. `input_schema` must describe an object. `read_only`
	## tells the client that the tool changes nothing.
	Tool : { name : Str, title : Str, description : Str, input_schema : JsonValue, read_only : Bool }

	## The server's identity, its guidance for the model and its tools.
	Config : { name : Str, version : Str, instructions : Str, tools : List(Tool), events : [Enabled, Disabled] }

	Server :: { config : Config }.{
		receive : Server, Req -> Received
		receive = |self, req| match decode(req) {
			Reply(res) => Reply(res)
			Request(data) => dispatch(self.config, data)
		}
	}

	## Set events from the permissions of this authenticated caller.
	server : Config -> Server
	server = |config| Server.{ config: config }

	versions : List(Str)
	versions = [modern_version].concat(legacy_versions)

	## A request to run a listed tool with object arguments. Only `receive` makes one,
	## so `reply` always answers the request it came from.
	Call :: { id : JsonValue, tool : Str, arguments : JsonValue, modern : Bool }.{
		tool : Call -> Str
		tool = |call| call.tool

		arguments : Call -> JsonValue
		arguments = |call| call.arguments
	}

	Received : [Reply(Res), Call(Call), Event(EventRequest)]

	## A tool's output, or a message for the model. A failed tool is an answer, not a
	## protocol error.
	Outcome : [Done(JsonValue), Failed(Str)]

	EventMethod : [ListEvents, Subscribe, Unsubscribe]

	EventRequest :: { id : JsonValue, method : EventMethod, params : JsonValue, modern : Bool }.{
		method : EventRequest -> EventMethod
		method = |event| event.method

		params : EventRequest -> JsonValue
		params = |event| event.params

		respond : EventRequest, JsonValue -> Res
		respond = |event, result| success(event.id, result, event.modern)

		reject : EventRequest, { code : I64, message : Str, reason : Str } -> Res
		reject = |event, { code, message, reason }| json(
			if (event.modern and code == -32602) 400 else 200,
			Object([
				("jsonrpc", String("2.0")),
				("id", event.id),
				("error", Object([("code", Number(code.to_str())), ("message", String(message)), ("data", Object([("reason", String(reason))]))])),
			]),
		)

		to_inspect : EventRequest -> Str
		to_inspect = |_| "EventRequest(<redacted>)"
	}

	reply : Call, Outcome -> Res
	reply = |call, outcome| {
		result = match outcome {
			Done(output) => Object([("content", Array([text_block(output.to_str())])), ("structuredContent", output), ("isError", Bool(False))])
			Failed(message) => Object([("content", Array([text_block(message)])), ("isError", Bool(True))])
		}
		success(call.id, result, call.modern)
	}

	text_argument : Call, Str -> Try(Str, [Missing])
	text_argument = |call, name| field_str(call.arguments, name)

	## A tool with its function, so one cannot be listed without the other. `ctx` is
	## what the app gives every call, such as the authenticated caller.
	Handler(ctx) : { tool : Tool, run! : ctx, Call => Outcome }

	tools : List(Handler(ctx)) -> List(Tool)
	tools = |handlers| handlers.map(|handler| handler.tool)

	## Run the handler of a call's tool.
	run! : List(Handler(ctx)), ctx, Call => Outcome
	run! = |handlers, ctx, call| match handlers.find_first(|handler| handler.tool.name == call.tool) {
		Ok(handler) => {
			go! = handler.run!
			go!(ctx, call)
		}
		Err(_) => Failed("Unknown tool")
	}

	## What a tool made from a route is called. The model reads `description` to choose
	## a tool. A caller without all of `scopes`, one or more, neither sees nor runs it.
	Exposure : { name : Str, description : Str, scopes : List(Scope) }

	## A tool and the scopes it needs. `expose` and `scoped` make one.
	Offer(ctx, err) :: { tool : Tool, scopes : List(Scope), run! : (Req, err -> Res), Req, ctx, Call => Try(Outcome, err) }

	## Make a route a tool. Its path parameters, query fields and body fields become one
	## object of arguments, with the schemas the route already has. A call gives the
	## handler a new request without the caller's headers, so the access token never
	## reaches it, and the route's own layers do not run.
	##
	## A `GET` tool is marked read-only. A JSON answer is the tool's output, under
	## `result` if it is not an object; text comes back as `text` and a redirect as
	## `location`. A 4xx answer is an error the model can read.
	##
	## A route that cannot be a tool crashes at startup: one for any method, one with a
	## body that is not a form or a JSON object, one with the same field in two places,
	## or one documented to answer only something else, such as HTML.
	expose : Route.Action(ctx, Res, err), Exposure -> Offer(ctx, err)
	expose = |action, { name, description, scopes }| {
		if !is_tool_name(name) {
			crash "A tool name has 1 to 64 letters, digits, _ or -: ${name}"
		}
		plan = RouteTool.plan(action.info)
		handle! = action.handle!
		Offer.{
			tool: { name, title: name.replace_each("_", " "), description, input_schema: plan.schema, read_only: action.info.method == "GET" },
			scopes: needed(name, scopes),
			run!: |render_error, req, ctx, call| match RouteTool.request(plan, req, call.arguments) {
				Err(BadArguments(message)) => Ok(Failed(message))
				Ok(built) => match handle!(built, ctx) {
					Ok(res) => Ok(outcome_of(res))
					Err(err) => {
						res = render_error(built, err)
						if (res.status().to_u16() >= 500) Err(err) else Ok(outcome_of(res))
					}
				}
			},
		}
	}

	## A tool of your own beside the exposed routes.
	scoped : Handler(ctx), List(Scope) -> Offer(ctx, err)
	scoped = |handler, scopes| {
		go! = handler.run!
		Offer.{ tool: handler.tool, scopes: needed(handler.tool.name, scopes), run!: |_, _, ctx, call| Ok(go!(ctx, call)) }
	}

	Toolset(ctx, err) :: { about : { name : Str, version : Str, instructions : Str }, offers : List(Offer(ctx, err)), render_error : Req, err -> Res }.{

		## Use the error handler you gave `App.with_error_handler`, so that a tool
		## answers your own errors as the route does.
		with_error_handler : Toolset(ctx, err), (Req, err -> Res) -> Toolset(ctx, err)
		with_error_handler = |set, render_error| { ..set, render_error }

		## The scopes the tools need, without repeats.
		scopes : Toolset(ctx, err) -> List(Scope)
		scopes = |set| set.offers.fold([], |all, offer| all.concat(offer.scopes.drop_if(|scope| all.contains(scope))))

		## Answer one request from an authenticated caller. `scopes` are the ones the
		## caller was granted, and `context` is what the routes' handlers get. A call
		## that lacks one of the tool's scopes is a 403 that names them all. An error the
		## app would answer with a 5xx comes back as `Err`, so the app logs and answers it
		## as usual.
		serve! : Toolset(ctx, err), { request : Req, scopes : List(Scope), context : ctx } => Try(Res, err)
		serve! = |set, { request, scopes: granted, context }| {
			request_data = match decode(request) {
				Reply(res) => return Ok(res)
				Request(data) => data
			}
			# Filter discovery only. A call to a known tool without its scopes
			# must still return the Bearer challenge below.
			offers = if request_data.method == "tools/list" {
				set.offers.keep_if(|offer| holds(granted, offer.scopes))
			} else {
				set.offers
			}
			{ name, version, instructions } = set.about
			config = { name, version, instructions, events: Disabled, tools: offers.map(|offer| offer.tool) }
			match dispatch(config, request_data) {
				Event(_) => Ok(Res.forbidden())
				Reply(res) => Ok(res)
				Call(call) => match set.offers.find_first(|offer| offer.tool.name == call.tool) {
					Ok(offer) if holds(granted, offer.scopes) => {
						go! = offer.run!
						Ok(Mcp.reply(call, go!(set.render_error, request, context, call)?))
					}
					Ok(offer) => Ok(Res.forbidden().set_header("WWW-Authenticate", "Bearer error=\"insufficient_scope\", scope=\"${Scope.join(offer.scopes)}\""))
					Err(_) => Ok(Res.forbidden())
				}
			}
		}
	}

	## The tools of one endpoint. Two tools with one name crash at startup.
	toolset : { name : Str, version : Str, instructions : Str }, List(Offer(ctx, Route.Errors(err))) -> Toolset(ctx, Route.Errors(err))
	toolset = |about, offers| {
		for offer in offers {
			if offers.count_if(|other| other.tool.name == offer.tool.name) > 1 {
				crash "Two tools are named ${offer.tool.name}"
			}
		}
		Toolset.{ about, offers, render_error: App.error_response }
	}
}

holds : List(Scope), List(Scope) -> Bool
holds = |granted, scopes| scopes.all(|scope| granted.contains(scope))

## A tool without a scope would run for every connected agent.
needed : Str, List(Scope) -> List(Scope)
needed = |name, scopes| if (scopes.is_empty()) (crash "The tool ${name} needs at least one scope") else scopes

expect holds(["a:read", "b:write"], ["b:write", "a:read"]) and !holds(["b:write"], ["b:write", "a:read"])

is_tool_name : Str -> Bool
is_tool_name = |name| {
	bytes = name.to_utf8()
	!bytes.is_empty() and bytes.len() <= 64 and bytes.all(|byte| (byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z') or (byte >= '0' and byte <= '9') or byte == '_' or byte == '-')
}

outcome_of : Res -> Mcp.Outcome
outcome_of = |res| match RouteTool.read(res) {
	Ok(value) => Done(value)
	Err(Refused(message)) => Failed(message)
}

Request : { id : JsonValue, method : Str, params : JsonValue, modern : Bool }

decode : Req -> [Request(Request), Reply(Res)]
decode = |req| {
	if req.method_str() != "POST" {
		return Reply(Res.method_not_allowed(["POST"]))
	}
	if req.header("Origin").is_ok() {
		return Reply(Res.forbidden())
	}
	source = match Str.from_utf8(req.body()) {
		Ok(body) => body
		Err(_) => return Reply(failure(400, Null, -32700, "Parse error"))
	}
	fields = match JsonValue.parse(source) {
		Ok(Object(items)) => items
		Ok(_) => return Reply(failure(400, Null, -32600, "Invalid request"))
		Err(_) => return Reply(failure(400, Null, -32700, "Parse error"))
	}
	message = Object(fields)
	method = match field_str(message, "method") {
		Ok(text) => text
		Err(_) => return Reply(failure(400, Null, -32600, "Invalid request"))
	}
	if message.get("jsonrpc") != Ok(String("2.0")) {
		return Reply(failure(400, Null, -32600, "Invalid request"))
	}
	# JsonValue.get treats null as missing. Only an absent id is a notification.
	id = match fields.keep_if(|(key, _)| key == "id") {
		[] => return Reply(Res.new(202))
		[(_, String(str))] => String(str)
		[(_, Number(num))] => Number(num)
		_ => return Reply(failure(400, Null, -32600, "Invalid request"))
	}
	params = message.get("params") ?? Object([])
	if method == "initialize" {
		return Request({ id, method, params, modern: False })
	}
	meta_version = field_str(params.get("_meta") ?? Null, "io.modelcontextprotocol/protocolVersion")
	header_version = req.header("MCP-Protocol-Version")
	match meta_version {
		Ok(version) => {
			if header_version != Ok(version) {
				return Reply(mismatch(id, "MCP-Protocol-Version does not match the request's protocolVersion"))
			}
			if version != modern_version {
				return Reply(unsupported(id, version))
			}
			if req.header("Mcp-Method") != Ok(method) {
				return Reply(mismatch(id, "Mcp-Method does not match the request's method"))
			}
			if method == "tools/call" {
				name = field_str(params, "name") ?? ""
				if header_name(req) != Ok(name) {
					return Reply(mismatch(id, "Mcp-Name does not match the request's tool name"))
				}
			}
			Request({ id, method, params, modern: True })
		}
		Err(_) => match header_version {
			Ok(version) if !legacy_versions.contains(version) => Reply(unsupported(id, version))
			_ => Request({ id, method, params, modern: False })
		}
	}
}

modern_version = "2026-07-28"

field_str : JsonValue, Str -> Try(Str, [Missing])
field_str = |value, name| match value.get(name) {
	Ok(String(text)) => Ok(text)
	_ => Err(Missing)
}

legacy_versions = ["2025-11-25", "2025-06-18", "2025-03-26"]

dispatch : Mcp.Config, Request -> Mcp.Received
dispatch = |server, { id, method, params, modern }|
	match method {
		"initialize" => Reply(initialize(server, id, params))
		"events/list" if server.events == Enabled => Event(Mcp.EventRequest.{ id, method: ListEvents, params, modern })
		"events/subscribe" if server.events == Enabled => Event(Mcp.EventRequest.{ id, method: Subscribe, params, modern })
		"events/unsubscribe" if server.events == Enabled => Event(Mcp.EventRequest.{ id, method: Unsubscribe, params, modern })
		"ping" => Reply(success(id, Object([]), modern))
		"server/discover" if modern => Reply(success(id, discover(server), modern))
		"tools/list" => Reply(success(id, Object([("tools", Array(server.tools.map(tool_json)))]), modern))
		"tools/call" => {
			name = field_str(params, "name") ?? ""
			arguments = params.get("arguments") ?? Object([])
			if !server.tools.any(|tool| tool.name == name) {
				Reply(failure(if (modern) 400 else 200, id, -32602, "Unknown tool: ${cut(name)}"))
			} else {
				match arguments {
					Object(_) => Call(Mcp.Call.{ id, tool: name, arguments, modern })
					_ => Reply(failure(if (modern) 400 else 200, id, -32602, "Tool arguments must be an object"))
				}
			}
		}
		_ => Reply(failure(if (modern) 404 else 200, id, -32601, "Method not found"))
	}

capabilities : JsonValue, Bool -> JsonValue
capabilities = |tools, events| if (events) Object([("events", Object([])), ("tools", tools)]) else Object([("tools", tools)])

expect capabilities(Object([]), False).get("events").is_err()
expect capabilities(Object([]), True).get("events") == Ok(Object([]))

initialize : Mcp.Config, JsonValue, JsonValue -> Res
initialize = |server, id, params| {
	requested = field_str(params, "protocolVersion") ?? ""
	version = if (legacy_versions.contains(requested)) requested else (legacy_versions.first() ?? "")
	result = Object([
		("protocolVersion", String(version)),
		("capabilities", capabilities(Object([("listChanged", Bool(False))]), server.events == Enabled)),
		("serverInfo", Object([("name", String(server.name)), ("version", String(server.version))])),
		("instructions", String(server.instructions)),
	])
	success(id, result, False)
}

discover : Mcp.Config -> JsonValue
discover = |server| Object([
	("supportedVersions", Array(Mcp.versions.map(|version| String(version)))),
	("capabilities", capabilities(Object([]), server.events == Enabled)),
	("_meta", Object([("io.modelcontextprotocol/serverInfo", Object([("name", String(server.name)), ("version", String(server.version))]))])),
	("instructions", String(server.instructions)),
])

tool_json : Mcp.Tool -> JsonValue
tool_json = |tool| Object([
	("name", String(tool.name)),
	("title", String(tool.title)),
	("description", String(tool.description)),
	("inputSchema", tool.input_schema),
	("annotations", Object([("readOnlyHint", Bool(tool.read_only))])),
])

text_block : Str -> JsonValue
text_block = |text| Object([("type", String("text")), ("text", String(text))])

header_name : Req -> Try(Str, [Missing])
header_name = |req| {
	raw = req.header("Mcp-Name")?
	if raw.starts_with("=?base64?") and raw.ends_with("?=") {
		bytes = Codec.base64_decode(raw.drop_prefix("=?base64?").drop_suffix("?=")) ? |_| Missing
		Str.from_utf8(bytes).map_err(|_| Missing)
	} else {
		Ok(raw)
	}
}

success : JsonValue, JsonValue, Bool -> Res
success = |id, result, modern| {
	body = if modern {
		match result {
			Object(fields) => Object([("resultType", String("complete"))].concat(fields))
			_ => result
		}
	} else {
		result
	}
	json(200, Object([("jsonrpc", String("2.0")), ("id", id), ("result", body)]))
}

failure : U16, JsonValue, I64, Str -> Res
failure = |status, id, code, message| json(status, Object([("jsonrpc", String("2.0")), ("id", id), ("error", Object([("code", Number(code.to_str())), ("message", String(message))]))]))

mismatch : JsonValue, Str -> Res
mismatch = |id, message| failure(400, id, -32020, "Header mismatch: ${message}")

unsupported : JsonValue, Str -> Res
unsupported = |id, requested| {
	data = Object([("supported", Array(Mcp.versions.map(|version| String(version)))), ("requested", String(cut(requested)))])
	json(400, Object([("jsonrpc", String("2.0")), ("id", id), ("error", Object([("code", Number("-32022")), ("message", String("Unsupported protocol version")), ("data", data)]))]))
}

json : U16, JsonValue -> Res
json = |status, value| {
	res = Res.bytes("application/json", value.to_str().to_utf8())
	match status {
		400 => res.with_status(400)
		404 => res.with_status(404)
		_ => res
	}
}

cut : Str -> Str
cut = |text| if (text.count_utf8_bytes() <= 100) text else Str.from_utf8_lossy(text.to_utf8().take_first(100))
