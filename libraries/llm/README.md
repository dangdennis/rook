# llm

A multi-provider LLM client for Roc 0.1.0. It supports:

- Claude, through Anthropic's Messages API.
- OpenAI Responses and Chat Completions, through separate adapters.
- An OpenAI-compatible message client for servers that speak Chat Completions, such as vLLM, Ollama, LM Studio, llama.cpp, OpenRouter or Groq.

A request and its reply have the same shape whichever API answers, so an app can switch provider by changing the client. The package depends only on the shared `roc-lang/http` types. Your platform sends the requests, so the same code runs under basic-cli and the Rook web host.

Add the URL from an [`llm` release](https://github.com/dangdennis/rook/releases) to your app's packages as `llm`, or `libraries/llm/main.roc` in a Rook checkout, then `import llm.Llm`. `JsonValue` comes from the rook package: `import rook.JsonValue`.

```roc
client = Llm.anthropic(api_key)?                 # or Llm.openai(key)?, Llm.openai_compatible({ base_url: "http://127.0.0.1:11434/v1", api_key: "" })?
chat = { ..Llm.chat("claude-opus-5-5", [Llm.user("Name three moons of Jupiter.")]), system: "Answer in one line." }
reply = Llm.complete!(client, chat, |req| Http.send!(req))?   # basic-cli: Http.send!(req, {})
Stdout.line!(Llm.text(reply))
```

The constructors check the client once, when you make it:

- `Llm.anthropic(key)`, `Llm.openai_responses(key)`, and `Llm.openai(key)` give `Err(InvalidKey)` for a key with a control character.
- `Llm.openai_compatible({ base_url, api_key })` also gives `Err(InvalidBaseUrl)` for an invalid base URL, query, fragment or insecure transport. So does `client.with_base_url(url)`. Both check at construction. All adapters require HTTPS except credential-free 127.0.0.1 or [::1] without custom headers. Managed Agents requires HTTPS even on loopback. Configure your transport to return redirects without following them.
- `client.with_header(name, value)` gives `Err(InvalidHeader)` for a name or a value that a header cannot carry.

`Llm.complete!` sends one request. `Llm.complete_retrying!(client, chat, retries, send!, sleep!)` also retries transport failures and statuses 408, 409, 429 and 5xx, including Anthropic's 529 (overloaded). It waits for the `retry-after` header when there is one, up to a minute, and otherwise backs off from 0.5 s to 30 s. For your own retry loop, `Llm.retry_delay_ms(err, attempt)` gives the same decision.

## Use the Responses API

Choose `Llm.openai_responses(key)` for OpenAI's Responses endpoint. Keep
`Llm.openai(key)` for Chat Completions. The rest of the ordinary text
and function-call workflow stays the same:

```roc
client = Llm.openai_responses(key)?
chat = Llm.chat(model, [Llm.user("Name three moons of Jupiter.")])
reply = Llm.complete!(client, chat, |req| Http.send!(req))?
Stdout.line!(Llm.text(reply))
```

For another provider that implements Responses, set the base URL to the
prefix before `/responses`, such as `https://openrouter.ai/api/v1`.
Use that provider's model name and credentials. Compatibility is not
feature parity. Use a trusted HTTPS gateway: the selected endpoint gets both
your API credentials and your prompts. Plain HTTP is only allowed on numeric
loopback with no key and no custom headers.

By default the adapter sends `store: false` and resends the supplied
transcript. For a function call, append `Llm.assistant(reply)` and
`ToolResults` as in the tool loop below. The response's `call_id` links
the function call and its result. For reasoning models that support
encrypted reasoning replay, request `include: ["reasoning.encrypted_content"]`
in `extra` and keep the returned assistant message.

A provider that supports stored Responses can use `store` and
`previous_response_id` in `extra`; when chaining this way, send only
the new messages rather than resending the transcript. Background jobs
are not supported. Built-in tools and provider-specific output stay
outside the portable reply contract;
inspect `reply.raw` for fields that aren't decoded.

### Stream a reply

Build a streaming request with `Llm.responses_stream_request(client, chat)`.
Send it with an HTTP transport that delivers body bytes as they arrive;
the buffered `Http.send!` on the current Rook host cannot do this. In the head callback, use `ResponseStream.start(head)` to check the HTTP
status and require one unambiguous `text/event-stream` content type.

Feed each body chunk into
`state.feed(bytes)` and keep the returned state. Display `TextDelta` as it
arrives; `RefusalDelta` is a separate event. `FunctionArgumentsDelta`
reports partial arguments; `FunctionArguments` reports finished ones. To execute a function, use the
final reply's `Llm.tool_calls`, which contains the real `call_id`.

On `Finished`, call `state.finish()` for the same reply shape as
`complete!`, including usage and the stop reason. Call `finish()` if the
transport closes, too: EOF without a terminal event gives
`UnexpectedEnd`. The parser limits lines and event data to 4 MiB, each event to 4,096
data lines, and each stream to 32 MiB. A CR is a line ending even at EOF, and bytes after a terminal event
are ignored regardless of how the transport split the chunks. Don't retry a stream automatically after you've displayed text or
acted on a tool call.

## Requests and replies

`Llm.chat(model, messages)` returns a request with a 16,000-token reply limit. Override fields with record update:

| Field | Meaning |
| --- | --- |
| `system` | System prompt; empty for none. |
| `messages` | `User(parts)`, `Assistant(parts)` and `ToolResults(results)`. A part is `Text(Str)`, `ToolCall({ id, name, arguments })` or `Native(JsonValue)`. |
| `max_tokens` | Reply limit. The client sends `max_output_tokens` to Responses, `max_completion_tokens` to OpenAI Chat Completions, and `max_tokens` to the other adapters. |
| `tools` | `{ name, description, input_schema }`, where `input_schema` is a JSON Schema `JsonValue`. |
| `extra` | Top-level body fields this module does not model. Each one adds a field or replaces one of the same name. Examples: `("output_config", ...)` for Claude's effort, or `("response_format", ...)` for OpenAI. |

A reply has `parts`, `stop`, `usage`, `id`, `model` and `raw`, which holds the whole response body as a `JsonValue`.

- **Reading parts:** `Llm.text(reply)` joins the text parts. `Llm.tool_calls(reply)` lists the calls the model wants you to run.
- **`stop`:** one of `EndTurn`, `MaxTokens`, `ToolUse`, `StopSequence`, `Refusal(detail)` or `Other(reason)`. Check it before reading the text: a refused request can answer 200 with no text.

### Tool loop

```roc
match reply.stop {
    ToolUse => {
        results = Llm.tool_calls(reply).map(run_tool)   # { id, content, is_error }
        next = { ..chat, messages: chat.messages.concat([Llm.assistant(reply), ToolResults(results)]) }
        ...
    }
    _ => Llm.text(reply)
}
```

- **What the next request must carry:** append `Llm.assistant(reply)`, not just the reply's text. Claude returns `thinking` blocks that must go back unchanged in the next request. The client keeps every block it does not model as `Native`, and sends native blocks only to Anthropic.
- **Reading arguments:** a tool call's `arguments` is JSON text; read it with `JsonValue.parse`. Models sometimes write invalid JSON, so answer that with `is_error: True` rather than failing.
- **Tool errors with Chat Completions:** The format has no error flag on tool results, so the client prefixes an error result's content with `Error: `.

### Errors

`complete!` fails with one of these:

- `InvalidInput(problem)`: the client did not send the request, for example because the chat has no model or no messages.
- `Transport(err)`: your send function failed.
- `Rejected({ status, kind, message, retry_after_seconds })`: the provider answered with an error status. The record is `Llm.ApiError`.
- `InvalidResponse(problem)`: a success status whose body could not be read.

`InvalidInput`, `Transport` and `Rejected` have the same meaning in `rook-mail`.

`Llm.describe(err)` gives one line for a log or a person: the status and the provider's message, cut at 300 bytes, never the request.

## Claude specifics

The client sends `anthropic-version: 2026-10-21`. On that version a Messages request that sets `temperature`, `top_p` or `top_k` is rejected, so do not add them through `extra`. Add beta headers with `client.with_header("anthropic-beta", ...)?`.

Claude Opus 5.5 (`claude-opus-5-5`) always thinks; control how much with `("output_config", Object([("effort", String("high"))]))`. Its default effort is `medium`.

To have a declined request re-run on a fallback model, add the `server-side-fallback-2026-07-01` beta header and `("fallbacks", String("default"))`. The example does both.

The client calls Claude through the native Messages API rather than Anthropic's OpenAI-compatible endpoint. The native API keeps thinking blocks, prompt caching, refusal categories and fallbacks.

Production apps take an API key from the Claude Console. Keep it in an environment variable such as `ANTHROPIC_API_KEY`, never in code.

## Claude Managed Agents

`import llm.ManagedAgents` for Anthropic's Managed Agents API (beta `managed-agents-2026-04-01`): Anthropic runs the agent loop and a sandbox for its tools, and your app starts sessions, sends them events and reads what they did. Like `Llm`, it builds requests and your platform sends them.

```roc
client = ManagedAgents.anthropic(key)?
budget = ManagedAgents.Budget.from_cents(500)?
session = client.create_session!({ ..ManagedAgents.session(agent, environment), vaults: [vault], budget: Limit(budget), metadata: [("run_id", run)] }, send!)?
client.send_events!(session.id, [Message("Start.")], send!)?
page = client.list_events!(session.id, FirstPage, send!)?   # then Next(page.next?), oldest first
```

- **Ids are typed.** `AgentId`, `EnvironmentId`, `SessionId`, `VaultId`, `CredentialId` and `EventId` are made only by `ManagedAgents.Id.parse` or read from a response, so one kind cannot stand in for another and none can add `/` or `?` to a URL.
- **Budgets** are `Budget.from_cents(1..1_000_000)`, a session's hard spending cap; at the cap the session stops with `BudgetReached`.
- **Events** decode to `Kind`: `AgentMessage`, `AgentToolUse`, `AgentMcpToolUse`, `AgentCustomToolUse`, `SessionRunning`, `SessionIdle(stop)`, `SessionTerminated`, `SessionError`, `SessionUsage` and `Other` for every type added later (read `type` and `raw`). A page's `next` is a `Page`; keep `page.to_str()` and read it back with `Page.parse` to resume later.
- **Vaults** keep secrets out of the sandbox: `create_vault!` and `add_bearer_credential!(vault, { mcp_server_url, token, display_name })` let the agent's MCP calls carry a token it never sees; `archive_credential!` deletes it.
- **Setup calls:** `create_agent!`, `update_agent!` (with the version you read, 409 on a mismatch), `get_agent!`, `create_environment!` and `update_environment!` take the API's JSON definitions as `JsonValue`.
- **Errors** are `Llm.Error`, so `Llm.retry_delay_ms` and `Llm.describe` work for both clients.

`Webhook.from_secret("whsec_...")` and `Webhook.verify(hook, headers, body, now_seconds)` check a Standard Webhooks delivery (HMAC-SHA256 over `id.timestamp.body`, five minutes' tolerance) and give a `Verified` body; `ManagedAgents.read_notification` and `notification_session` read it. Treat a notification as a hint to read the resource: deliveries can come late, twice or out of order.

`Sse` parses a Server-Sent Events byte stream incrementally (`Sse.new`, then `feed` each chunk), and `ManagedAgents.stream_request` and `read_event` use it for a session's live stream. Neither platform can read a response as it arrives yet (see Limits), so apps page through events with `list_events!` for now.


## JsonValue

`JsonValue` lives in the rook package (`rook.JsonValue`), so rook-mcp and apps share it without depending on llm.

`JsonValue` is `Null`, `Bool`, `Number(Str)`, `String`, `Array` or `Object(List((Str, JsonValue)))`.

- **Building and encoding:** build values directly and encode them with `to_str`.
- **Parsing:** `JsonValue.parse` reads a document and refuses nesting deeper than 128, so an untrusted body cannot exhaust the stack. The builtin `Json.parse` has no such limit.
- **Numbers:** they keep their text; read them with `as_u64` or `as_i64`.
- **Fields:** `get` reads a field and gives `Err(Missing)` if the field is missing or `null`. The builtin parser cannot decode a field that may be missing.
- **Changing:** `with_field(value, name, field)` adds or replaces one field of an object.

## Limits

- **No streaming:** both platforms buffer the whole response, so the client cannot stream tokens. Streaming would need a new host effect. Keep `max_tokens` to what one reply needs.
- **Timeouts:** every request carries a 10-minute deadline. Change it with `with_timeout_ms`.
- **Response size:** the web host keeps at most 8 MiB of a response by default.
- **Images and documents:** these are not modelled. Send them as `Native` parts in the provider's own JSON. Anthropic takes an `image` block; Chat Completions takes an `image_url` part.

## Example and tests

`example/main.roc` is a basic-cli program that asks a question and lets the model call a `word_count` tool. It reads its settings from the environment:

- `LLM_API`: `anthropic` (the default), `openai` for OpenAI's hosted API, or `compatible` for an OpenAI-compatible message client.
- `LLM_API_KEY`: the provider's key.
- `LLM_MODEL`: the model; for `anthropic` the default is `claude-opus-5-5`.
- `LLM_BASE_URL`: the server's address, required with `compatible`. With the other two it replaces the default address, for example to go through a gateway.

```sh
./scripts/roc build --output=/tmp/llm-example libraries/llm/example/main.roc
LLM_API_KEY=... /tmp/llm-example "How many words are in 'the quick brown fox'?"
```

`zig build test` runs the package's expectations. They cover both wire formats, reply parsing, refusals, error bodies, retry timing and the JSON parser.
