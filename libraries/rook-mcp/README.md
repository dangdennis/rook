# Rook MCP

Serve tools to a model over the [Model Context Protocol](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http) from a Rook app. The package has no platform.

Rook registers no tools or endpoint. The app names each tool, and authenticates each call.

## Routes as tools

```roc
mcp = {
    tools = Mcp.toolset(
        { name: "library", version: "1.0.0", instructions: "" },
        [
            Mcp.expose(list_books, { name: "list_books", description: "List my books.", scopes: ["books:read"] }),
            Mcp.expose(add_book, { name: "add_book", description: "Add a book.", scopes: ["books:write"] }),
        ],
    )
    Route.post("/mcp").handle(|i| tools.serve!({ request: i.request, scopes: i.context.scopes, context: i.context.app }))
}
```

Put the endpoint behind a guard that checks the caller's token and makes the context of the exposed routes, such as rook-auth's `OAuth.require`. [Let agents use your app](../../docs/pages/agents.md) builds the whole thing.

| Piece | Contract |
| --- | --- |
| `expose` | Makes a bound route a tool. Path, query and body fields become one object of arguments, with the route's schemas. The handler gets a new request without the caller's headers, and the route's own layers do not run. A route that cannot be a tool stops the app at startup. |
| `scoped` | Adds a `Handler` of your own to a toolset, with the scope it needs. |
| `toolset` | The tools of one endpoint. `with_error_handler` takes the app's own error handler. |
| `serve!` | Lists and runs only tools whose scope is in `scopes`. Another tool of the set answers 403 with `insufficient_scope`. An error the app would answer with a 5xx comes back as `Err`, so the app logs it. |

A JSON object is the tool's output as it is. Other JSON comes under `result`, plain text under `text` and a redirect under `location`. A 4xx answer is a tool error that the model reads.

## Tools without routes

`server.receive` reads one request and either answers it or hands the app a tool call, and `Mcp.reply` answers that call. Running the tool is the app's business, with whatever effects it has.

An empty handler list exposes no tools. Rook omits the optional `openWorldHint` because only the app knows which external systems a handler can reach.

```roc
# Each tool carries the function that runs it, so the list and the
# dispatch cannot drift apart. `ctx` is whatever every call needs.
# The application supplies handlers and authorizes each operation.
server = Mcp.server({ name: "my-app", version: "1.0.0", instructions: "", tools: Mcp.tools(handlers), events: Disabled })

mcp! = |db, req| {
    # Check who is calling first: receive does not authenticate.
    user = signed_in!(db, req) ? |_| Res.unauthorized("Bearer")
    match server.receive(req) {
        Event(_) => Res.forbidden()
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

- The default receiver only offers tools. Events require explicit opt-in.
- The app reads the body through Rook, whose request limit applies (16 KiB on the Rook web host by default). Keep tool arguments small.
- Validate arguments in the tool: `receive` checks only that they are an object.

## Opt-in MCP Events

Set `events: Enabled` for callers authorized to subscribe. Rook advertises the capability and sends `events/list`, `events/subscribe` and `events/unsubscribe` to the event handler. Read the parameters with `request.params()`. With `events: Disabled` Rook omits the capability and treats these methods as unknown.

The app owns the catalog, authorization, durable subscriptions and delivery policy. Use [Rook Webhook](../rook-webhook/README.md) for signed HTTPS delivery.

```roc
server = Mcp.server({
    name: "mailbox", version: "1.0.0", instructions: "",
    tools: Mcp.tools(handlers),
    events: if (scopes.contains("mail:read")) Enabled else Disabled,
})
match server.receive(req) {
    Reply(res) => res
    Call(call) => Mcp.reply(call, Mcp.run!(handlers, context, call))
    Event(request) => match request.method() {
        ListEvents => request.respond(catalog)
        Subscribe => subscribe!(context, request)
        Unsubscribe => unsubscribe!(context, request)
    }
}
```

Here the app's `subscribe!` and `unsubscribe!` handlers return a response tied to the authenticated grant. Reject malformed input with `request.reject({ code: -32602, message: "Invalid event parameters", reason: "invalid_params" })`. Keep callback URLs and signing secrets out of the error.

Rook rejects malformed UTF-8 and invalid request ID types before dispatch. Invalid parameters (`-32602`) use HTTP 400 for the 2026-07-28 protocol and HTTP 200 for legacy clients, for both tools and events.
