import http.Header
import http.Request
import http.Response
import rook.JsonValue
import Responses
import Wire

## A multi-provider LLM client. Anthropic Messages, OpenAI Responses and
## OpenAI-compatible Chat Completions share request and reply types. Your platform
## supplies the send function:
## ```roc
## client = Llm.anthropic(key)?
## chat = { ..Llm.chat("claude-opus-5-5", [Llm.user("Name three moons of Jupiter.")]), system: "Answer in one line." }
## reply = Llm.complete!(client, chat, |req| Http.send!(req))?
## Stdout.line!(Llm.text(reply))
## ```
##
## For streaming, use `responses_stream_request` and `ResponseStream`. The default
## timeout is 10 minutes, so set a `max_tokens` that can complete in that time.
Llm :: { api : [Anthropic, OpenAi, OpenAiCompatible, OpenAiResponses], base_url : Wire.BaseUrl, api_key : Wire.ApiKey, headers : List((Str, Str)), timeout_ms : U64 }.{
	to_inspect : Llm -> Str
	to_inspect = |_| "Llm(<redacted>)"

	## A client for Anthropic's Messages API. A key with a control character is
	## `InvalidKey`, here and below.
	anthropic : Str -> Try(Llm, [InvalidKey])
	anthropic = |api_key| {
		key = Wire.ApiKey.parse(api_key)?
		Ok(Llm.{ api: Anthropic, base_url: Wire.BaseUrl.anthropic, api_key: key, headers: [], timeout_ms: default_timeout_ms })
	}

	## A client for OpenAI's Chat Completions API.
	openai : Str -> Try(Llm, [InvalidKey])
	openai = |api_key| {
		key = Wire.ApiKey.parse(api_key)?
		Ok(Llm.{ api: OpenAi, base_url: Wire.BaseUrl.openai, api_key: key, headers: [], timeout_ms: default_timeout_ms })
	}

	## A client for OpenAI's Responses API, without streaming. Requests set `store:
	## false` unless `Chat.extra` overrides it.
	openai_responses : Str -> Try(Llm, [InvalidKey])
	openai_responses = |api_key| {
		key = Wire.ApiKey.parse(api_key)?
		Ok(
			Llm.{
				api: OpenAiResponses,
				base_url: Wire.BaseUrl.openai,
				api_key: key,
				headers: [],
				timeout_ms: default_timeout_ms,
			},
		)
	}

	## A client for another Chat Completions server. `base_url` is the URL before
	## `/chat/completions`, such as `http://127.0.0.1:11434/v1`. An empty key sends no
	## `Authorization` header. The body uses `max_tokens`, not OpenAI's
	## `max_completion_tokens`.
	openai_compatible : { base_url : Str, api_key : Str } -> Try(Llm, [InvalidBaseUrl, InvalidKey])
	openai_compatible = |{ base_url, api_key }| {
		key = Wire.ApiKey.parse(api_key)?
		url = Wire.BaseUrl.parse(base_url, policy(key, []))?
		Ok(Llm.{ api: OpenAiCompatible, base_url: url, api_key: key, headers: [], timeout_ms: default_timeout_ms })
	}

	## Send requests to another base URL, such as a gateway, without a query or
	## fragment. It must use HTTPS, except for a numeric loopback address without
	## credentials. The gateway sees your credentials and data.
	with_base_url : Llm, Str -> Try(Llm, [InvalidBaseUrl])
	with_base_url = |client, base_url| {
		url = Wire.BaseUrl.parse(base_url, policy(client.api_key, client.headers))?
		Ok(Llm.{ api: client.api, base_url: url, api_key: client.api_key, headers: client.headers, timeout_ms: client.timeout_ms })
	}

	## Add a header to each request, such as `anthropic-beta`. Plain HTTP on loopback
	## rejects custom headers.
	with_header : Llm, Str, Str -> Try(Llm, [InvalidHeader])
	with_header = |client, name, value|
		if client.base_url.allows_headers() and Wire.header_name_safe(name) and Wire.header_safe(value) {
			Ok(Llm.{ api: client.api, base_url: client.base_url, api_key: client.api_key, headers: client.headers.append((name, value)), timeout_ms: client.timeout_ms })
		} else {
			Err(InvalidHeader)
		}

	with_timeout_ms : Llm, U64 -> Llm
	with_timeout_ms = |client, timeout_ms| Llm.{ api: client.api, base_url: client.base_url, api_key: client.api_key, headers: client.headers, timeout_ms }

	## Text, a function call, or a provider's own `Native` value, such as Claude's
	## thinking blocks or OpenAI's encrypted reasoning items, which can be replayed.
	Part : [Text(Str), ToolCall(ToolCall), Native(JsonValue)]

	## A tool call from the model. Read the JSON `arguments` with `JsonValue.parse`, and
	## send an error result if they are not valid.
	ToolCall : { id : Str, name : Str, arguments : Str }

	## The result of the call with this `id`.
	ToolResult : { id : Str, content : Str, is_error : Bool }

	Message : [User(List(Part)), Assistant(List(Part)), ToolResults(List(ToolResult))]

	## A tool that the model can call. `input_schema` is a JSON Schema object.
	Tool : { name : Str, description : Str, input_schema : JsonValue }

	## One request. `extra` adds or replaces top-level fields of the JSON body, such as
	## `thinking` for Claude or `response_format` for OpenAI.
	Chat : { model : Str, system : Str, messages : List(Message), max_tokens : U64, tools : List(Tool), extra : List((Str, JsonValue)) }

	## Why the model stopped. `Refusal` holds the provider's category or text, and can
	## be empty.
	Stop : [EndTurn, MaxTokens, ToolUse, StopSequence, Refusal(Str), Other(Str)]

	## The reply. `raw` is the full response body.
	Reply : { id : Str, model : Str, parts : List(Part), stop : Stop, usage : { input_tokens : U64, output_tokens : U64 }, raw : JsonValue }

	## An error status from the provider. `kind` is its error type, such as
	## `rate_limit_error`.
	ApiError : { status : U16, kind : Str, message : Str, retry_after_seconds : [None, Some(U64)] }

	## Why a call failed:
	##
	## - `InvalidInput`: the request was not sent, for example because it has no model.
	## - `Transport`: your send function failed.
	## - `Rejected`: the provider sent an error status.
	## - `InvalidResponse`: the status is a success, but the body cannot be read.
	Error(e) : [InvalidInput(Str), Transport(e), Rejected(ApiError), InvalidResponse(Str)]

	## A request with a 16,000-token limit and no system prompt, tools or extra fields.
	chat : Str, List(Message) -> Chat
	chat = |model, messages| { model, system: "", messages, max_tokens: 16_000, tools: [], extra: [] }

	user : Str -> Message
	user = |words| User([Text(words)])

	## The reply as a message to add to the conversation. It keeps `Native` blocks.
	assistant : Reply -> Message
	assistant = |reply| Assistant(reply.parts)

	## The text parts of the reply, joined.
	text : Reply -> Str
	text = |reply| Str.join_with(reply.parts.keep_oks(|part| text_of(part)), "")

	tool_calls : Reply -> List(ToolCall)
	tool_calls = |reply|
		reply.parts.keep_oks(
			|part|
				match part {
					ToolCall(call) => Ok(call)
					_ => Err(NotACall)
				},
		)

	## The HTTP request for a chat, to send yourself.
	to_http_request : Llm, Chat -> Try(Request, [InvalidInput(Str)])
	to_http_request = |client, request| {
		validate_chat(request)?
		(path, auth, body) = match client.api {
			Anthropic => ("/messages", [("x-api-key", client.api_key.header_value()), ("anthropic-version", "2026-10-21")], anthropic_body(request)?)
			OpenAiResponses => {
				("/responses", bearer(client.api_key), Responses.body(request)?)
			}
			OpenAi => ("/chat/completions", bearer(client.api_key), openai_body(request, "max_completion_tokens")?)
			OpenAiCompatible => ("/chat/completions", bearer(client.api_key), openai_body(request, "max_tokens")?)
		}
		Ok(send_request(client, path, auth, body))
	}

	## The request for a Responses SSE stream, for a transport that delivers chunks as
	## they arrive. Check the HTTP status before feeding bytes into `ResponseStream`.
	responses_stream_request : Llm, Chat -> Try(Request, [InvalidInput(Str)])
	responses_stream_request = |client, request| {
		if client.api != OpenAiResponses {
			return Err(InvalidInput("streaming requires the Responses adapter"))
		}
		validate_chat(request)?
		body = Responses.stream_body(request)?
		Ok(
			send_request(client, "/responses", bearer(client.api_key), body)
				.add_header("accept", "text/event-stream"),
		)
	}

	from_http_response : Llm, Response -> Try(Reply, [Rejected(ApiError), InvalidResponse(Str)])
	from_http_response = |client, response| {
		status = response.status()
		body = Str.from_utf8_lossy(response.body())
		if status < 200 or status >= 300 {
			return Err(Rejected(Wire.api_error(status, body, response.headers())))
		}
		doc = JsonValue.parse(body) ? |InvalidJson(problem)| InvalidResponse("the body is not JSON: ${problem}")
		match client.api {
			Anthropic => anthropic_reply(doc)
			OpenAiResponses => Responses.reply(doc)
			OpenAi => openai_reply(doc)
			OpenAiCompatible => openai_reply(doc)
		}
	}

	complete! : Llm, Chat, (Request => Try(Response, e)) => Try(Reply, Error(e))
	complete! = |client, request, send!| {
		http_request = to_http_request(client, request)?
		response = send!(http_request) ? Transport
		match from_http_response(client, response) {
			Ok(reply) => Ok(reply)
			Err(Rejected(failure)) => Err(Rejected(failure))
			Err(InvalidResponse(problem)) => Err(InvalidResponse(problem))
		}
	}

	## Whether to try again, and after how many milliseconds. Transport errors, 408,
	## 409, 429 and 5xx get a retry, after the provider's `retry-after` (at most 60 s)
	## or a delay that doubles from 0.5 s to 30 s. `attempt` starts at 0.
	retry_delay_ms : Error(e), U64 -> [Retry(U64), GiveUp]
	retry_delay_ms = |failure, attempt| {
		backoff = [500, 1_000, 2_000, 4_000, 8_000, 16_000].get(attempt) ?? 30_000
		match failure {
			Transport(_) => Retry(backoff)
			Rejected({ status, retry_after_seconds, kind: _, message: _ }) if status == 408 or status == 409 or status == 429 or status >= 500 =>
				match retry_after_seconds {
					Some(seconds) => Retry(seconds.min(60) * 1000)
					None => Retry(backoff)
				}
			_ => GiveUp
		}
	}

	## A failure as one line, cut at 300 bytes. It never includes the request.
	describe : Error(e) -> Str
	describe = |failure|
		match failure {
			InvalidInput(problem) => "the request was not sent: ${problem}"
			Transport(_) => "the API did not answer"
			Rejected(api) => "the API answered HTTP ${api.status.to_str()}: ${Str.from_utf8_lossy(api.message.to_utf8().take_first(300))}"
			InvalidResponse(problem) => "the API's answer cannot be read: ${Str.from_utf8_lossy(problem.to_utf8().take_first(300))}"
		}

	## `complete!`, with at most `retries` more tries when `retry_delay_ms` allows them.
	complete_retrying! : Llm, Chat, U64, (Request => Try(Response, e)), (U64 => {}) => Try(Reply, Error(e))
	complete_retrying! = |client, request, retries, send!, sleep!| {
		var $attempt = 0
		while True {
			match complete!(client, request, send!) {
				Ok(reply) => return Ok(reply)
				Err(failure) =>
					match retry_delay_ms(failure, $attempt) {
						Retry(ms) if $attempt < retries => {
							sleep!(ms)
							$attempt = $attempt + 1
						}
						_ => return Err(failure)
					}
			}
		}
	}
}

validate_chat : Llm.Chat -> Try({}, [InvalidInput(Str)])
validate_chat = |request| {
	if request.model.trim().is_empty() {
		return Err(InvalidInput("the request names no model"))
	}
	if request.messages.is_empty() {
		return Err(InvalidInput("the request has no messages"))
	}
	if request.max_tokens == 0 {
		return Err(InvalidInput("max_tokens must be at least 1"))
	}
	Ok({})
}

send_request : Llm, Str, List((Str, Str)), JsonValue -> Request
send_request = |client, path, auth, body| {
	headers = [("content-type", "application/json")].concat(auth).concat(client.headers)
	Request.from_method(POST)
		.with_uri("${client.base_url.to_str()}${path}")
		.with_headers(headers.map(|(name, value)| { name, value }))
		.with_body(body.to_str().to_utf8())
		.with_timeout(TimeoutMilliseconds(client.timeout_ms))
}

default_timeout_ms : U64
default_timeout_ms = 600_000

policy : Wire.ApiKey, List((Str, Str)) -> [RequireTls, AllowLoopback]
policy = |key, headers| if (key.is_empty() and headers.is_empty()) AllowLoopback else RequireTls

bearer : Wire.ApiKey -> List((Str, Str))
bearer = |key| if (key.is_empty()) [] else [("authorization", "Bearer ${key.header_value()}")]

text_of : Llm.Part -> Try(Str, [NoText])
text_of = |part|
	match part {
		Text(text) => Ok(text)
		Native(block) if block.get("type") == Ok(String("text")) => (block.get("text") ?? Null).as_str().map_err(|_| NoText)
		_ => Err(NoText)
	}

anthropic_body : Llm.Chat -> Try(JsonValue, [InvalidInput(Str)])
anthropic_body = |request| {
	var $messages = []
	for message in request.messages {
		$messages = $messages.append(anthropic_message(message)?)
	}
	var $fields = [("model", String(request.model)), ("max_tokens", Number(request.max_tokens.to_str()))]
	if !request.system.is_empty() {
		$fields = $fields.append(("system", String(request.system)))
	}
	$fields = $fields.append(("messages", Array($messages)))
	if !request.tools.is_empty() {
		tools = request.tools.map(|t| Object([("name", String(t.name)), ("description", String(t.description)), ("input_schema", t.input_schema)]))
		$fields = $fields.append(("tools", Array(tools)))
	}
	Ok(request.extra.fold(Object($fields), |body, (name, value)| body.with_field(name, value)))
}

anthropic_message : Llm.Message -> Try(JsonValue, [InvalidInput(Str)])
anthropic_message = |message| {
	(role, blocks) = match message {
		User(parts) => ("user", anthropic_blocks(parts)?)
		Assistant(parts) => ("assistant", anthropic_blocks(parts)?)
		ToolResults(results) => ("user", results.map(anthropic_result))
	}
	Ok(Object([("role", String(role)), ("content", Array(blocks))]))
}

anthropic_blocks : List(Llm.Part) -> Try(List(JsonValue), [InvalidInput(Str)])
anthropic_blocks = |parts| {
	var $blocks = []
	for part in parts {
		block = match part {
			Text(text) => Object([("type", String("text")), ("text", String(text))])
			ToolCall(call) => {
				input = JsonValue.parse(call.arguments) ? |_| InvalidInput("the arguments of tool call ${call.id} are not JSON")
				Object([("type", String("tool_use")), ("id", String(call.id)), ("name", String(call.name)), ("input", input)])
			}
			Native(raw) => raw
		}
		$blocks = $blocks.append(block)
	}
	Ok($blocks)
}

anthropic_result : Llm.ToolResult -> JsonValue
anthropic_result = |result| {
	base = Object([("type", String("tool_result")), ("tool_use_id", String(result.id)), ("content", String(result.content))])
	if (result.is_error) base.with_field("is_error", Bool(True)) else base
}

anthropic_reply : JsonValue -> Try(Llm.Reply, [InvalidResponse(Str)])
anthropic_reply = |doc| {
	content = (doc.get("content") ?? Null).as_list() ? |_| InvalidResponse("the response has no content list")
	parts = content.map(
		|block|
			match Wire.str_field(block, "type") {
				"tool_use" => ToolCall({ id: Wire.str_field(block, "id"), name: Wire.str_field(block, "name"), arguments: (block.get("input") ?? Object([])).to_str() })
				"text" if no_citations(block) => Text(Wire.str_field(block, "text"))
				_ => Native(block)
			},
	)
	stop = match Wire.str_field(doc, "stop_reason") {
		"end_turn" => EndTurn
		"max_tokens" => MaxTokens
		"tool_use" => ToolUse
		"stop_sequence" => StopSequence
		"refusal" =>
			match doc.get("stop_details") {
				Ok(details) => Refusal(Wire.str_field(details, "category"))
				Err(Missing) => Refusal("")
			}
		other => Other(other)
	}
	usage = doc.get("usage") ?? Object([])
	Ok({ id: Wire.str_field(doc, "id"), model: Wire.str_field(doc, "model"), parts, stop, usage: { input_tokens: Wire.u64_field(usage, "input_tokens"), output_tokens: Wire.u64_field(usage, "output_tokens") }, raw: doc })
}

no_citations : JsonValue -> Bool
no_citations = |block|
	match block.get("citations") {
		Ok(Array(items)) => items.is_empty()
		Ok(_) => False
		Err(Missing) => True
	}

openai_body : Llm.Chat, Str -> Try(JsonValue, [InvalidInput(Str)])
openai_body = |request, max_tokens_field| {
	var $messages = if (request.system.is_empty()) [] else [Object([("role", String("system")), ("content", String(request.system))])]
	for message in request.messages {
		$messages = $messages.concat(openai_messages(message))
	}
	var $fields = [("model", String(request.model)), ("messages", Array($messages)), (max_tokens_field, Number(request.max_tokens.to_str()))]
	if !request.tools.is_empty() {
		tools = request.tools.map(
			|t| {
				function = Object([("name", String(t.name)), ("description", String(t.description)), ("parameters", t.input_schema)])
				Object([("type", String("function")), ("function", function)])
			},
		)
		$fields = $fields.append(("tools", Array(tools)))
	}
	Ok(request.extra.fold(Object($fields), |body, (name, value)| body.with_field(name, value)))
}

openai_messages : Llm.Message -> List(JsonValue)
openai_messages = |message|
	match message {
		User(parts) => {
			content = match parts {
				[Text(text)] => String(text)
				_ =>
					Array(
						parts.keep_oks(
							|part|
								match part {
									Text(text) => Ok(Object([("type", String("text")), ("text", String(text))]))
									Native(raw) => Ok(raw)
									ToolCall(_) => Err(Skipped)
								},
						),
					)
			}
			[Object([("role", String("user")), ("content", content)])]
		}
		Assistant(parts) => {
			texts = parts.keep_oks(
				|part|
					match part {
						Text(text) => Ok(text)
						_ => Err(Skipped)
					},
			)
			calls = parts.keep_oks(
				|part|
					match part {
						ToolCall(call) => Ok(Object([("id", String(call.id)), ("type", String("function")), ("function", Object([("name", String(call.name)), ("arguments", String(call.arguments))]))]))
						_ => Err(Skipped)
					},
			)
			content = if (texts.is_empty()) Null else String(Str.join_with(texts, "\n\n"))
			base = Object([("role", String("assistant")), ("content", content)])
			[if (calls.is_empty()) base else base.with_field("tool_calls", Array(calls))]
		}
		ToolResults(results) =>
			results.map(
				|result| {
					content = if (result.is_error) "Error: ${result.content}" else result.content
					Object([("role", String("tool")), ("tool_call_id", String(result.id)), ("content", String(content))])
				},
			)
	}

openai_reply : JsonValue -> Try(Llm.Reply, [InvalidResponse(Str)])
openai_reply = |doc| {
	choices = (doc.get("choices") ?? Null).as_list() ? |_| InvalidResponse("the response has no choices")
	choice = choices.first() ? |_| InvalidResponse("the response has no choices")
	message = choice.get("message") ? |_| InvalidResponse("the choice has no message")
	content = Wire.str_field(message, "content")
	calls = match message.get("tool_calls") {
		Ok(Array(items)) =>
			items.map(
				|item| {
					function = item.get("function") ?? Object([])
					ToolCall({ id: Wire.str_field(item, "id"), name: Wire.str_field(function, "name"), arguments: Wire.str_field(function, "arguments") })
				},
			)
		_ => []
	}
	parts = (if (content.is_empty()) [] else [Text(content)]).concat(calls)
	refusal = Wire.str_field(message, "refusal")
	stop = if !refusal.is_empty() {
		Refusal(refusal)
	} else {
		match Wire.str_field(choice, "finish_reason") {
			"stop" => EndTurn
			"length" => MaxTokens
			"tool_calls" => ToolUse
			"function_call" => ToolUse
			"content_filter" => Refusal("content_filter")
			other => Other(other)
		}
	}
	usage = doc.get("usage") ?? Object([])
	Ok({ id: Wire.str_field(doc, "id"), model: Wire.str_field(doc, "model"), parts, stop, usage: { input_tokens: Wire.u64_field(usage, "prompt_tokens"), output_tokens: Wire.u64_field(usage, "completion_tokens") }, raw: doc })
}

## The client that a constructor made. Each test client is valid.
made : Try(Llm, e) -> Llm
made = |result|
	match result {
		Ok(client) => client
		Err(_) => crash "Llm tests: the client is valid"
	}

header : Str, Str -> Header
header = |name, value| { name, value }

body_of : Request -> Str
body_of = |req| Str.from_utf8_lossy(req.body())

json : Str -> JsonValue
json = |text| JsonValue.parse(text) ?? Null

respond : U16, Str -> Response
respond = |status, text| Response.from_status(status).with_body(text.to_utf8())

weather : Llm.Tool
weather = { name: "weather", description: "Today's weather in a city", input_schema: json("{\"type\":\"object\",\"properties\":{\"city\":{\"type\":\"string\"}},\"required\":[\"city\"]}") }

tool_loop : List(Llm.Message)
tool_loop = [
	Llm.user("Weather in Paris?"),
	Assistant([Native(json("{\"type\":\"thinking\",\"thinking\":\"\",\"signature\":\"sig\"}")), Text("Checking."), ToolCall({ id: "call_1", name: "weather", arguments: "{\"city\":\"Paris\"}" })]),
	ToolResults([{ id: "call_1", content: "18C, sunny", is_error: False }, { id: "call_2", content: "no such city", is_error: True }]),
]

expect {
	chat = { ..Llm.chat("claude-opus-5-5", [Llm.user("Hi")]), system: "Be brief.", max_tokens: 1024, extra: [("output_config", json("{\"effort\":\"low\"}"))] }
	match made(made(Llm.anthropic("sk-test")).with_header("anthropic-beta", "b1")).to_http_request(chat) {
		Ok(req) =>
			req.uri() == "https://api.anthropic.com/v1/messages"
				and req.method() == POST
				and req.headers() == [header("content-type", "application/json"), header("x-api-key", "sk-test"), header("anthropic-version", "2026-10-21"), header("anthropic-beta", "b1")]
				and body_of(req) == "{\"model\":\"claude-opus-5-5\",\"max_tokens\":1024,\"system\":\"Be brief.\",\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"Hi\"}]}],\"output_config\":{\"effort\":\"low\"}}"
				and req.timeout() == TimeoutMilliseconds(600_000)
		Err(_) => False
	}
}

expect {
	chat = { ..Llm.chat("claude-opus-5-5", tool_loop), tools: [weather], extra: [("max_tokens", Number("64"))] }
	match made(Llm.anthropic("k")).with_timeout_ms(5_000).to_http_request(chat) {
		Ok(req) =>
			body_of(req) == "{\"model\":\"claude-opus-5-5\",\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"Weather in Paris?\"}]},{\"role\":\"assistant\",\"content\":[{\"type\":\"thinking\",\"thinking\":\"\",\"signature\":\"sig\"},{\"type\":\"text\",\"text\":\"Checking.\"},{\"type\":\"tool_use\",\"id\":\"call_1\",\"name\":\"weather\",\"input\":{\"city\":\"Paris\"}}]},{\"role\":\"user\",\"content\":[{\"type\":\"tool_result\",\"tool_use_id\":\"call_1\",\"content\":\"18C, sunny\"},{\"type\":\"tool_result\",\"tool_use_id\":\"call_2\",\"content\":\"no such city\",\"is_error\":true}]}],\"tools\":[{\"name\":\"weather\",\"description\":\"Today's weather in a city\",\"input_schema\":{\"type\":\"object\",\"properties\":{\"city\":{\"type\":\"string\"}},\"required\":[\"city\"]}}],\"max_tokens\":64}"
				and req.timeout() == TimeoutMilliseconds(5_000)
		Err(_) => False
	}
}

expect {
	chat = { ..Llm.chat("gpt-test", tool_loop), system: "Be brief.", tools: [weather], max_tokens: 500 }
	match made(Llm.openai("sk-o")).to_http_request(chat) {
		Ok(req) =>
			req.uri() == "https://api.openai.com/v1/chat/completions"
				and req.headers() == [header("content-type", "application/json"), header("authorization", "Bearer sk-o")]
				and body_of(req) == "{\"model\":\"gpt-test\",\"messages\":[{\"role\":\"system\",\"content\":\"Be brief.\"},{\"role\":\"user\",\"content\":\"Weather in Paris?\"},{\"role\":\"assistant\",\"content\":\"Checking.\",\"tool_calls\":[{\"id\":\"call_1\",\"type\":\"function\",\"function\":{\"name\":\"weather\",\"arguments\":\"{\\\"city\\\":\\\"Paris\\\"}\"}}]},{\"role\":\"tool\",\"tool_call_id\":\"call_1\",\"content\":\"18C, sunny\"},{\"role\":\"tool\",\"tool_call_id\":\"call_2\",\"content\":\"Error: no such city\"}],\"max_completion_tokens\":500,\"tools\":[{\"type\":\"function\",\"function\":{\"name\":\"weather\",\"description\":\"Today's weather in a city\",\"parameters\":{\"type\":\"object\",\"properties\":{\"city\":{\"type\":\"string\"}},\"required\":[\"city\"]}}}]}"
		Err(_) => False
	}
}

expect {
	chat = Llm.chat("llama3", [User([Text("a"), Native(json("{\"type\":\"image_url\",\"image_url\":{\"url\":\"data:,\"}}"))])])
	match made(Llm.openai_compatible({ base_url: " http://127.0.0.1:11434/v1/ ", api_key: "" })).to_http_request(chat) {
		Ok(req) =>
			req.uri() == "http://127.0.0.1:11434/v1/chat/completions"
				and req.headers() == [header("content-type", "application/json")]
				and body_of(req) == "{\"model\":\"llama3\",\"messages\":[{\"role\":\"user\",\"content\":[{\"type\":\"text\",\"text\":\"a\"},{\"type\":\"image_url\",\"image_url\":{\"url\":\"data:,\"}}]}],\"max_tokens\":16000}"
		Err(_) => False
	}
}

expect {
	refused = |client, chat|
		match Llm.to_http_request(client, chat) {
			Err(InvalidInput(_)) => True
			Ok(_) => False
		}
	ok = Llm.chat("m", [Llm.user("x")])
	client = made(Llm.anthropic("k"))
	refused(client, { ..ok, model: " " })
		and refused(client, { ..ok, messages: [] })
		and refused(client, { ..ok, max_tokens: 0 })
		and refused(client, Llm.chat("m", [Assistant([ToolCall({ id: "c", name: "n", arguments: "{oops" })])]))
}

expect
	match Llm.anthropic("k\r\nx-evil: 1") {
		Err(InvalidKey) => True
		Ok(_) => False
	}

expect
	match Llm.openai("k\u(7f)") {
		Err(InvalidKey) => True
		Ok(_) => False
	}

expect
	match Llm.openai_compatible({ base_url: "ftp://host", api_key: "" }) {
		Err(InvalidBaseUrl) => True
		_ => False
	}

expect
	match Llm.openai_compatible({ base_url: "http://localhost/v1", api_key: "k\n" }) {
		Err(InvalidKey) => True
		_ => False
	}

expect
	match made(Llm.anthropic("k")).with_base_url("api.example.com/v1") {
		Err(InvalidBaseUrl) => True
		Ok(_) => False
	}

expect {
	client = made(Llm.openai("k"))
	[("x-trace", "a\nb"), ("x-trace: 1\r\nx-evil", "b"), ("", "b"), ("x trace", "b")].all(
		|(name, value)|
			match client.with_header(name, value) {
				Err(InvalidHeader) => True
				Ok(_) => False
			},
	)
}

expect
	match made(Llm.anthropic("k")).with_base_url(" https://gateway.example/v1/ ") {
		Ok(client) =>
			match client.to_http_request(Llm.chat("m", [Llm.user("x")])) {
				Ok(req) => req.uri() == "https://gateway.example/v1/messages"
				Err(_) => False
			}
		Err(_) => False
	}

expect {
	body = "{\"id\":\"msg_1\",\"type\":\"message\",\"role\":\"assistant\",\"model\":\"claude-opus-5-5\",\"content\":[{\"type\":\"thinking\",\"thinking\":\"\",\"signature\":\"s\"},{\"type\":\"text\",\"text\":\"Let me check. \"},{\"type\":\"text\",\"text\":\"Cited.\",\"citations\":[{\"type\":\"char_location\"}]},{\"type\":\"tool_use\",\"id\":\"toolu_1\",\"name\":\"weather\",\"input\":{\"city\":\"Paris\",\"days\":2}}],\"stop_reason\":\"tool_use\",\"stop_details\":null,\"usage\":{\"input_tokens\":12,\"output_tokens\":34,\"cache_read_input_tokens\":0}}"
	match Llm.from_http_response(made(Llm.anthropic("k")), respond(200, body)) {
		Ok(reply) =>
			reply.id == "msg_1"
				and reply.model == "claude-opus-5-5"
				and reply.stop == ToolUse
				and reply.usage == { input_tokens: 12, output_tokens: 34 }
				and Llm.text(reply) == "Let me check. Cited."
				and Llm.tool_calls(reply) == [{ id: "toolu_1", name: "weather", arguments: "{\"city\":\"Paris\",\"days\":2}" }]
				and reply.parts.len() == 4
				and (
					match reply.parts {
						[Native(thinking), Text(_), Native(_), ToolCall(_)] => thinking.get("signature") == Ok(String("s"))
						_ => False
					}
				)
				and (reply.raw.get("usage") ?? Null).get("cache_read_input_tokens") == Ok(Number("0"))
		Err(_) => False
	}
}

expect {
	body = "{\"id\":\"msg_2\",\"model\":\"claude-opus-5-5\",\"content\":[],\"stop_reason\":\"refusal\",\"stop_details\":{\"type\":\"refusal\",\"category\":\"cyber\",\"explanation\":null},\"usage\":{\"input_tokens\":5,\"output_tokens\":0}}"
	match Llm.from_http_response(made(Llm.anthropic("k")), respond(200, body)) {
		Ok(reply) => reply.stop == Refusal("cyber") and Llm.text(reply) == ""
		Err(_) => False
	}
}

expect {
	body = "{\"id\":\"chatcmpl-1\",\"object\":\"chat.completion\",\"model\":\"gpt-test\",\"choices\":[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":null,\"refusal\":null,\"tool_calls\":[{\"id\":\"call_9\",\"type\":\"function\",\"function\":{\"name\":\"weather\",\"arguments\":\"{\\\"city\\\":\\\"Oslo\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}],\"usage\":{\"prompt_tokens\":20,\"completion_tokens\":7,\"total_tokens\":27}}"
	match Llm.from_http_response(made(Llm.openai("k")), respond(200, body)) {
		Ok(reply) =>
			reply.id == "chatcmpl-1"
				and reply.stop == ToolUse
				and reply.usage == { input_tokens: 20, output_tokens: 7 }
				and Llm.text(reply) == ""
				and Llm.tool_calls(reply) == [{ id: "call_9", name: "weather", arguments: "{\"city\":\"Oslo\"}" }]
		Err(_) => False
	}
}

expect {
	stop_for = |finish, refusal| {
		body = "{\"choices\":[{\"message\":{\"content\":\"Hello\",\"refusal\":${refusal}},\"finish_reason\":\"${finish}\"}]}"
		match Llm.from_http_response(made(Llm.openai_compatible({ base_url: "https://x/v1", api_key: "" })), respond(200, body)) {
			Ok(reply) if Llm.text(reply) == "Hello" => Ok(reply.stop)
			_ => Err(Unreadable)
		}
	}
	stop_for("stop", "null") == Ok(EndTurn)
		and stop_for("length", "null") == Ok(MaxTokens)
		and stop_for("content_filter", "null") == Ok(Refusal("content_filter"))
		and stop_for("stop", "\"I can't help with that.\"") == Ok(Refusal("I can't help with that."))
		and stop_for("eos", "null") == Ok(Other("eos"))
}

expect {
	limited = respond(429, "{\"type\":\"error\",\"error\":{\"type\":\"rate_limit_error\",\"message\":\"Slow down.\"}}").add_header("Retry-After", "7")
	expected = { status: 429, kind: "rate_limit_error", message: "Slow down.", retry_after_seconds: Some(7) }
	match Llm.from_http_response(made(Llm.anthropic("k")), limited) {
		Err(Rejected(failure)) => failure == expected and Llm.retry_delay_ms(Rejected(failure), 0) == Retry(7_000)
		_ => False
	}
}

expect {
	failed = |status, body|
		match Llm.from_http_response(made(Llm.openai("k")), respond(status, body)) {
			Err(Rejected(failure)) => Ok(failure)
			_ => Err(NotAnApiError)
		}
	failed(401, "{\"error\":{\"message\":\"Incorrect API key\",\"type\":\"invalid_request_error\",\"code\":\"invalid_api_key\"}}") == Ok({ status: 401, kind: "invalid_request_error", message: "Incorrect API key", retry_after_seconds: None })
		and failed(404, "{\"error\":{\"message\":\"No model\",\"code\":\"model_not_found\"}}") == Ok({ status: 404, kind: "model_not_found", message: "No model", retry_after_seconds: None })
		and failed(502, "<html>Bad gateway</html>") == Ok({ status: 502, kind: "", message: "<html>Bad gateway</html>", retry_after_seconds: None })
}

expect {
	api = |status| Rejected({ status, kind: "", message: "", retry_after_seconds: None })
	transport : Llm.Error([Timeout])
	transport = Transport(Timeout)
	Llm.retry_delay_ms(transport, 0) == Retry(500)
		and Llm.retry_delay_ms(transport, 3) == Retry(4_000)
		and Llm.retry_delay_ms(transport, 40) == Retry(30_000)
		and Llm.retry_delay_ms(api(529), 1) == Retry(1_000)
		and Llm.retry_delay_ms(api(408), 0) == Retry(500)
		and Llm.retry_delay_ms(api(400), 0) == GiveUp
		and Llm.retry_delay_ms(api(401), 0) == GiveUp
		and Llm.retry_delay_ms(InvalidResponse("x"), 0) == GiveUp
		and Llm.retry_delay_ms(Rejected({ status: 429, kind: "", message: "", retry_after_seconds: Some(3600) }), 0) == Retry(60_000)
}

expect {
	bad = |client, status, text|
		match Llm.from_http_response(client, respond(status, text)) {
			Err(InvalidResponse(_)) => True
			_ => False
		}
	bad(made(Llm.anthropic("k")), 200, "not json") and bad(made(Llm.anthropic("k")), 200, "{\"id\":\"x\"}") and bad(made(Llm.openai("k")), 200, "{\"choices\":[]}")
}

expect Llm.describe(Rejected({ status: 404, kind: "not_found_error", message: "no such agent", retry_after_seconds: None })) == "the API answered HTTP 404: no such agent"

responses_client = made(Llm.openai_responses("sk-fixture"))

responses_chat = { ..Llm.chat("gpt-fixture", [Llm.user("Hello")]), system: "Be brief.", max_tokens: 256 }

expect {
	request = responses_client.to_http_request(responses_chat)?
	request.uri() == "https://api.openai.com/v1/responses"
}

expect {
	request = responses_client.to_http_request(responses_chat)?
	request.method() == POST and request.headers() == [
		header("content-type", "application/json"),
		header("authorization", "Bearer sk-fixture"),
	]
}

expect {
	request = responses_client.to_http_request(responses_chat)?
	body = json(body_of(request))
	body.get("instructions") == Ok(String("Be brief."))
		and body.get("max_output_tokens") == Ok(Number("256"))
		and body.get("store") == Ok(Bool(False))
		and body.get("input") == Ok(json("[{\"role\":\"user\",\"content\":[{\"type\":\"input_text\",\"text\":\"Hello\"}]}]"))
}

expect {
	client = made(responses_client.with_base_url("https://openrouter.ai/api/v1/"))
	chat = { ..responses_chat, extra: [("store", Bool(True)), ("previous_response_id", String("resp_old"))] }
	request = client.to_http_request(chat)?
	body = json(body_of(request))
	request.uri() == "https://openrouter.ai/api/v1/responses"
		and body.get("store") == Ok(Bool(True))
		and body.get("previous_response_id") == Ok(String("resp_old"))
}

expect {
	chat = { ..responses_chat, extra: [("stream", Bool(True))] }
	responses_client.to_http_request(chat).is_err()
}

expect {
	chat = { ..responses_chat, extra: [("background", Bool(True))] }
	responses_client.to_http_request(chat).is_err()
}

expect Llm.openai_responses("bad\nkey").is_err()

expect {
	body =
		\\{"id":"resp_text","model":"gpt-fixture","status":"completed",
		\\"output":[{"type":"message","content":[
		\\{"type":"output_text","text":"Hello "},{"type":"output_text","text":"there."}]}],
		\\"usage":{"input_tokens":7,"output_tokens":9}}
	reply = responses_client.from_http_response(respond(200, body))?
	Llm.text(reply) == "Hello there."
		and reply.stop == EndTurn
		and reply.id == "resp_text"
		and reply.usage == { input_tokens: 7, output_tokens: 9 }
}

expect {
	body =
		\\{"id":"resp_call","status":"completed","output":[
		\\{"type":"reasoning","id":"rs_1","encrypted_content":"encrypted-fixture","summary":[]},
		\\{"type":"function_call","id":"fc_1","call_id":"call_1","name":"weather","arguments":"{}"}
		\\]}
	reply = responses_client.from_http_response(respond(200, body))?
	chat = {
		..responses_chat,
		messages: [
			Llm.user("Weather in Paris?"),
			Llm.assistant(reply),
			ToolResults([{ id: "call_1", content: "rain", is_error: False }]),
		],
		tools: [weather],
	}
	wire = responses_client.to_http_request(chat)?
	request = json(body_of(wire))
	input = (request.get("input") ?? Null).as_list()?
	calls = [{ id: "call_1", name: "weather", arguments: "{}" }]
	reply.stop == ToolUse and Llm.tool_calls(reply) == calls
		and input.get(1) == Ok(json("{\"type\":\"reasoning\",\"id\":\"rs_1\",\"encrypted_content\":\"encrypted-fixture\",\"summary\":[]}"))
		and input.get(2) == Ok(json("{\"type\":\"function_call\",\"call_id\":\"call_1\",\"name\":\"weather\",\"arguments\":\"{}\"}"))
		and input.get(3) == Ok(json("{\"type\":\"function_call_output\",\"call_id\":\"call_1\",\"output\":\"rain\"}"))
		and request.get("tools") == Ok(
			Array([
				Object([
					("type", String("function")),
					("name", String(weather.name)),
					("description", String(weather.description)),
					("parameters", weather.input_schema),
					("strict", Bool(False)),
				]),
			]),
		)
}

expect {
	body = "{\"status\":\"incomplete\",\"incomplete_details\":{\"reason\":\"max_output_tokens\"},\"output\":[]}"
	reply = responses_client.from_http_response(respond(200, body))?
	reply.stop == MaxTokens
}

expect {
	body = "{\"status\":\"completed\",\"output\":[{\"type\":\"message\",\"content\":[{\"type\":\"refusal\",\"refusal\":\"No\"}]}]}"
	reply = responses_client.from_http_response(respond(200, body))?
	reply.stop == Refusal("No")
}

expect responses_client.from_http_response(respond(200, "{\"status\":\"completed\"}")).is_err()

expect responses_client.from_http_response(respond(200, "{\"status\":\"failed\",\"error\":{\"code\":\"server_error\"}}")).is_err()

expect {
	request = responses_client.responses_stream_request(responses_chat)?
	doc = json(body_of(request))
	request.uri() == "https://api.openai.com/v1/responses"
		and request.headers().contains(header("accept", "text/event-stream"))
		and doc.get("stream") == Ok(Bool(True))
		and doc.get("store") == Ok(Bool(False))
}

expect made(Llm.openai("k")).responses_stream_request(responses_chat).is_err()

expect {
	chat = { ..responses_chat, extra: [("background", Bool(True))] }
	responses_client.responses_stream_request(chat).is_err()
}

expect {
	local = made(Llm.openai_compatible({ base_url: "http://127.0.0.1:8080/v1", api_key: "" }))
	clients = [made(Llm.openai("test")), made(Llm.anthropic("test")), responses_client, local]
	clients.all(|client| client.with_base_url("http://gateway.invalid/v1").is_err())
		and local.with_header("x-custom-key", "test").is_err()
		and responses_client.with_base_url("http://127.0.0.1/v1").is_err()
		and local.with_base_url("https://example.com/v1?key=x").is_err()
		and local.with_base_url("https://example.com/v1#fragment").is_err()
}

expect {
	client = made(made(Llm.openai_responses("")).with_base_url("http://127.0.0.1:8080/v1"))
	client.responses_stream_request(responses_chat).is_ok()
}

expect {
	client = made(made(Llm.openai_responses("")).with_base_url("http://127.0.0.1:8080/v1"))
	client.with_header("api-key", "fixture").is_err()
}

expect Str.inspect({ value: made(responses_client.with_header("x-api-key", "fixture")) }) == "{ value: Llm(<redacted>) }"
