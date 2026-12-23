# Rook MCP

Serve tools to a model over the [Model Context Protocol](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http) from a Rook app. The package has no platform: `Mcp.receive` reads one request and either answers it or hands the app a tool call, and `Mcp.reply` answers that call. Running the tool is the app's business, with whatever effects it has.

Rook registers no tools or endpoint. An app supplies its own handlers and authenticates and authorizes each call. An empty handler list exposes no tools. Rook omits the optional `openWorldHint` because only the app knows which external systems a handler can reach.

```roc
# Each tool carries the function that runs it, so the list and the
# dispatch cannot drift apart. `ctx` is whatever every call needs.
# The application supplies handlers and authorizes each operation.
server = { name: "my-app", version: "1.0.0", instructions: "", tools: Mcp.tools(handlers) }

mcp! = |db, req| {
    # Check who is calling first: receive does not authenticate.
    user = signed_in!(db, req) ? |_| Res.unauthorized("Bearer")
    match Mcp.receive(server, req) {
        Reply(res) => res
        Call(call) => Mcp.reply(call, Mcp.run!(handlers, { db, user }, call))
    }
}
```

`JsonValue` comes from the rook package (`import rook.JsonValue`).

| Piece | Contract |
| --- | --- |
| `receive` | Serves `server/discover`, `tools/list`, `tools/call` and `ping` over POST. Answers JSON, never an SSE stream, and keeps no session. Refuses other HTTP methods (405), any request with an `Origin` header (403), invalid JSON and batches (400). A notification gets 202. |
| `Call` | Made only by `receive`, after it checked that the tool is one of the server's and the arguments are an object. `tool`, `arguments` and `text_argument` read it. |
| `Handler`, `tools`, `run!` | A tool with its handler. `tools` lists them for the server; `run!` runs the handler of a call's tool with the app's context. |
| `reply` | Answers with the call's own id. `Done(json)` gives the output as `structuredContent` and as JSON text; `Failed(message)` is a tool error (`isError: true`) for the model to read, not a protocol error. |

## Versions

Modern clients (2026-07-28) send the version in the request's `_meta` and the `MCP-Protocol-Version`, `Mcp-Method` and `Mcp-Name` headers. `receive` checks that the headers repeat the body (decoding `=?base64?...?=`) and answers a mismatch with `-32020`, an unknown version with `-32022` and the supported list, and an unknown method with 404 and `-32601`.

Legacy clients (2025-03-26, 2025-06-18, 2025-11-25) start with `initialize`. `receive` answers with the version the client asked for if it serves it, or 2025-11-25, and serves later requests without a session id. A legacy error is HTTP 200 with a JSON-RPC error, since a legacy client reads a 404 as an expired session.

## Limits

- No resources, prompts, subscriptions, progress notifications or input requests: tools only.
- The app reads the body through Rook, whose request limit applies (16 KiB on the Rook web host by default). Keep tool arguments small.
- Validate arguments in the tool: `receive` checks only that they are an object.
