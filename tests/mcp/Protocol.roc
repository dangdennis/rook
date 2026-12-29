import mcp.Mcp
import rook.Req

## Application fixtures for exercising the public MCP protocol.
Protocol :: [].{
	empty : Mcp.Server
	empty = Mcp.server({ name: "empty", version: "1", instructions: "", tools: [], events: Disabled })
}

expect {
	(status, body) = answer(Protocol.empty.receive(modern("tools/list", "", "")))
	status == 200 and body.contains("\"tools\":[]")
}

expect answer(Protocol.empty.receive(modern("tools/call", "echo", "\"name\":\"echo\",\"arguments\":{}"))).0 == 400

test_server : Mcp.Server
test_server = Mcp.server(config)

subscribed = Mcp.server({ ..config, events: Enabled })

config = {
	events: Disabled,
	name: "test",
	version: "1.0.0",
	instructions: "Use echo.",
	tools: [{ name: "echo", title: "Echo", description: "Repeat the text.", input_schema: Object([("type", String("object"))]), read_only: True }],
}

modern : Str, Str, Str -> Req
modern = |method, name, params| {
	meta = "\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\"}"
	body = "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"${method}\",\"params\":{${params}${if (params.is_empty()) "" else ","}${meta}}}"
	base = Req.post("/mcp").with_header("MCP-Protocol-Version", "2026-07-28").with_header("Mcp-Method", method).with_text(body)
	if (name.is_empty()) base else base.with_header("Mcp-Name", name)
}

legacy : Str, Str -> Req
legacy = |method, params| Req.post("/mcp").with_text("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"${method}\",\"params\":{${params}}}")

answer : Mcp.Received -> (U16, Str)
answer = |received| match received {
	Event(_) => (0, "event")
	Reply(res) => (res.status().to_u16(), res.body_text())
	Call(call) => (0, "call ${call.tool()} ${call.arguments().to_str()}")
}

expect answer(test_server.receive(modern("tools/call", "echo", "\"name\":\"echo\",\"arguments\":{\"text\":\"hi\"}"))) == (0, "call echo {\"text\":\"hi\"}")

expect match test_server.receive(modern("tools/call", "echo", "\"name\":\"echo\",\"arguments\":{\"text\":\"hi\"}")) {
	Call(call) => {
		res = Mcp.reply(call, Done(Object([("text", String(Mcp.text_argument(call, "text") ?? ""))])))
		res.body_text() == "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"resultType\":\"complete\",\"content\":[{\"type\":\"text\",\"text\":\"{\\\"text\\\":\\\"hi\\\"}\"}],\"structuredContent\":{\"text\":\"hi\"},\"isError\":false}}"
	}
	_ => False
}

expect match test_server.receive(legacy("tools/call", "\"name\":\"echo\",\"arguments\":{}")) {
	Call(call) => Mcp.reply(call, Failed("no")).body_text() == "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"no\"}],\"isError\":true}}"
	_ => False
}

expect answer(test_server.receive(modern("tools/call", "other", "\"name\":\"echo\",\"arguments\":{}"))).0 == 400
expect answer(test_server.receive(modern("tools/call", "=?base64?ZWNobw==?=", "\"name\":\"echo\",\"arguments\":{}"))).0 == 0
expect answer(test_server.receive(modern("tools/call", "", "\"name\":\"echo\",\"arguments\":{}"))).0 == 400
expect answer(test_server.receive(modern("tools/list", "", "").with_header("Mcp-Method", "x").with_headers([]))) == (400, "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32020,\"message\":\"Header mismatch: MCP-Protocol-Version does not match the request's protocolVersion\"}}")

expect {
	(status, body) = answer(test_server.receive(modern("tools/list", "", "")))
	status == 200 and body.contains("\"resultType\":\"complete\",\"tools\":[{\"name\":\"echo\"") and body.contains("\"readOnlyHint\":true") and !body.contains("\"openWorldHint\"")
}

expect {
	(status, body) = answer(test_server.receive(modern("server/discover", "", "")))
	status == 200 and body.contains("\"supportedVersions\":[\"2026-07-28\",\"2025-11-25\",\"2025-06-18\",\"2025-03-26\"]")
}

expect answer(test_server.receive(modern("tools/call", "nope", "\"name\":\"nope\",\"arguments\":{}"))).0 == 400
expect answer(test_server.receive(modern("tools/call", "echo", "\"name\":\"echo\",\"arguments\":[1]"))).0 == 400
expect answer(test_server.receive(modern("resources/list", "", ""))) == (404, "{\"jsonrpc\":\"2.0\",\"id\":7,\"error\":{\"code\":-32601,\"message\":\"Method not found\"}}")
expect answer(test_server.receive(legacy("server/discover", ""))) == (200, "{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32601,\"message\":\"Method not found\"}}")

expect {
	(status, body) = answer(test_server.receive(legacy("initialize", "\"protocolVersion\":\"2025-06-18\",\"capabilities\":{}")))
	status == 200 and body.contains("\"protocolVersion\":\"2025-06-18\"") and body.contains("\"serverInfo\":{\"name\":\"test\"")
}
expect answer(test_server.receive(legacy("initialize", "\"protocolVersion\":\"2024-11-05\""))).1.contains("\"protocolVersion\":\"2025-11-25\"")
expect answer(test_server.receive(legacy("tools/list", ""))).1.starts_with("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"tools\":")

expect answer(test_server.receive(legacy("tools/list", "").with_header("MCP-Protocol-Version", "1900-01-01"))) == (400, "{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32022,\"message\":\"Unsupported protocol version\",\"data\":{\"supported\":[\"2026-07-28\",\"2025-11-25\",\"2025-06-18\",\"2025-03-26\"],\"requested\":\"1900-01-01\"}}}")

expect answer(test_server.receive(Req.post("/mcp").with_text("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}"))) == (202, "")
expect answer(test_server.receive(Req.get("/mcp"))).0 == 405
expect answer(test_server.receive(legacy("tools/list", "").with_header("Origin", "https://evil.example"))).0 == 403
expect answer(test_server.receive(Req.post("/mcp").with_text("{"))) == (400, "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,\"message\":\"Parse error\"}}")
expect answer(test_server.receive(Req.post("/mcp").with_text("[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}]"))).0 == 400
expect answer(test_server.receive(legacy("ping", ""))) == (200, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}")

expect {
	handlers : List(Mcp.Handler(Str))
	handlers = [{ tool: { name: "echo", title: "Echo", description: "", input_schema: Object([]), read_only: True }, run!: |prefix, call| Done(String("${prefix}${call.tool()}")) }]
	Mcp.tools(handlers).map(|t| t.name) == ["echo"]
}

expect answer(test_server.receive(modern("events/list", "", ""))).0 == 404

expect match subscribed.receive(modern("events/list", "", "")) {
	Event(event) => event.method() == ListEvents and event.respond(Object([])).body_text().contains("\"resultType\":\"complete\"")
	_ => False
}

expect match subscribed.receive(legacy("events/subscribe", "")) {
	Event(event) => {
		res = event.reject({ code: -32602, message: "Invalid params", reason: "invalid_params" })
		event.method() == Subscribe and res.status().to_u16() == 200 and res.body_text().contains("\"reason\":\"invalid_params\"")
	}
	_ => False
}

expect match test_server.receive(legacy("events/unsubscribe", "")) {
	Reply(res) => res.body_text().contains("Method not found")
	_ => False
}

# A lossy decode could silently change an operation key or a message body.
expect {
	prefix = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"echo\",\"arguments\":{\"text\":\"".to_utf8()
	bytes = prefix.append(255).concat("\"}}}".to_utf8())
	(status, body) = answer(test_server.receive(Req.post("/mcp").with_body(bytes)))
	status == 400 and body.contains("Parse error")
}

expect ["{}", "null", "false", "1,\"id\":2"].all(
	|id| {
		bad = Req.post("/mcp").with_text("{\"jsonrpc\":\"2.0\",\"id\":${id},\"method\":\"events/subscribe\",\"params\":{}}")
		answer(subscribed.receive(bad)).0 == 400
	},
)

expect match subscribed.receive(modern("events/subscribe", "", "")) {
	Event(event) => event.reject({ code: -32602, message: "Invalid params", reason: "invalid_params" }).status().to_u16() == 400
	_ => False
}
