# Answer one Model Context Protocol request.
# Prints: {"jsonrpc":"2.0","id":1,"result":{}}
app [main!] {
	mcp: "../../libraries/rook-mcp/main.roc",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	rook: "../../libraries/rook/main.roc",
}

import pf.Stdout
import rook.Req
import mcp.Mcp

main! = |args| {
	method = if (args.is_empty()) "ping" else "tools/list"
	request = Req.post("/mcp").with_text("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"${method}\"}")
	match Mcp.receive({ name: "test", version: "1", instructions: "", tools: [] }, request) {
		Reply(res) => Stdout.line!(res.body_text())
		Call(_) => Err(Exit(1))
	}
}
