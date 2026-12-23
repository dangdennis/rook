import rook.JsonValue
import Wire

Responses :: [].{
	Call : { id : Str, name : Str, arguments : Str }
	Result : { id : Str, content : Str, is_error : Bool }
	Part : [Text(Str), ToolCall(Call), Native(JsonValue)]
	Message : [User(List(Part)), Assistant(List(Part)), ToolResults(List(Result))]
	Tool : { name : Str, description : Str, input_schema : JsonValue }
	Chat : {
		model : Str,
		system : Str,
		messages : List(Message),
		max_tokens : U64,
		tools : List(Tool),
		extra : List((Str, JsonValue)),
	}
	Stop : [EndTurn, MaxTokens, ToolUse, StopSequence, Refusal(Str), Other(Str)]
	Reply : {
		id : Str,
		model : Str,
		parts : List(Part),
		stop : Stop,
		usage : { input_tokens : U64, output_tokens : U64 },
		raw : JsonValue,
	}

	## Sets `store: false` unless the caller opts in.
	body : Chat -> Try(JsonValue, [InvalidInput(Str)])
	body = |chat| encode(chat, False)

	## Asks for a stream whatever the caller's extra fields say.
	stream_body : Chat -> Try(JsonValue, [InvalidInput(Str)])
	stream_body = |chat| encode(chat, True)

	reply : JsonValue -> Try(Reply, [InvalidResponse(Str)])
	reply = |doc| {
		status = Wire.str_field(doc, "status")
		if status.is_empty() {
			return Err(InvalidResponse("the response has no status"))
		}
		if status == "failed" {
			code = Wire.str_field(doc.get("error") ?? Null, "code")
			return Err(InvalidResponse(if (code.is_empty()) "the response failed" else "the response failed: ${code}"))
		}
		output = (doc.get("output") ?? Null).as_list() ? |_| InvalidResponse("the response has no output list")
		var $parts = []
		var $refusal = None
		for item in output {
			(parts, refusal) = output_item(item)?
			$parts = $parts.concat(parts)
			if $refusal == None {
				$refusal = refusal
			}
		}
		usage = doc.get("usage") ?? Null
		Ok({
			id: Wire.str_field(doc, "id"),
			model: Wire.str_field(doc, "model"),
			parts: $parts,
			stop: stop_reason(doc, status, $parts, $refusal),
			usage: {
				input_tokens: Wire.u64_field(usage, "input_tokens"),
				output_tokens: Wire.u64_field(usage, "output_tokens"),
			},
			raw: doc,
		})
	}
}

encode : Responses.Chat, Bool -> Try(JsonValue, [InvalidInput(Str)])
encode = |chat, streaming| {
	var $input = []
	for message in chat.messages {
		$input = $input.concat(input_items(message)?)
	}
	var $fields = [
		("model", String(chat.model)),
		("input", Array($input)),
		("max_output_tokens", Number(chat.max_tokens.to_str())),
		("store", Bool(False)),
	]
	if !chat.system.is_empty() {
		$fields = $fields.append(("instructions", String(chat.system)))
	}
	if !chat.tools.is_empty() {
		$fields = $fields.append(("tools", Array(chat.tools.map(function_tool))))
	}
	payload = chat.extra.fold(Object($fields), |doc, (name, value)| doc.with_field(name, value))
	if payload.get("background") == Ok(Bool(True)) {
		return Err(InvalidInput("Responses background mode is not supported"))
	}
	if !streaming and payload.get("stream") == Ok(Bool(True)) {
		return Err(InvalidInput("use responses_stream_request to stream Responses"))
	}
	Ok(if (streaming) payload.with_field("stream", Bool(True)) else payload)
}

tagged : Str, List((Str, JsonValue)) -> JsonValue
tagged = |tag, fields| Object([("type", String(tag))].concat(fields))

function_tool : Responses.Tool -> JsonValue
function_tool = |tool| tagged(
	"function",
	[
		("name", String(tool.name)),
		("description", String(tool.description)),
		("parameters", tool.input_schema),
		("strict", Bool(False)),
	],
)

input_message : Str, JsonValue -> JsonValue
input_message = |role, content| Object([("role", String(role)), ("content", content)])

input_items : Responses.Message -> Try(List(JsonValue), [InvalidInput(Str)])
input_items = |message| match message {
	User(parts) => {
		content = parts.map_try(user_part)?
		Ok([input_message("user", Array(content))])
	}
	Assistant(parts) => parts.map_try(assistant_item)
	ToolResults(results) => Ok(results.map(function_result))
}

user_part : Responses.Part -> Try(JsonValue, [InvalidInput(Str)])
user_part = |part| match part {
	Text(value) => Ok(tagged("input_text", [("text", String(value))]))
	Native(block) => Ok(block)
	ToolCall(_) => Err(InvalidInput("a function call must be an assistant item"))
}

assistant_item : Responses.Part -> Try(JsonValue, [InvalidInput(Str)])
assistant_item = |part| match part {
	Text(value) => Ok(input_message("assistant", String(value)))
	ToolCall(call) => Ok(
		tagged(
			"function_call",
			[
				("call_id", String(call.id)),
				("name", String(call.name)),
				("arguments", String(call.arguments)),
			],
		),
	)
	Native(item) if Wire.str_field(item, "type") == "reasoning" => Ok(item)
	Native(_) => Err(InvalidInput("a native Responses assistant item must contain reasoning"))
}

function_result : Responses.Result -> JsonValue
function_result = |result| {
	content = if (result.is_error) "Error: ${result.content}" else result.content
	tagged("function_call_output", [("call_id", String(result.id)), ("output", String(content))])
}

output_item : JsonValue -> Try((List(Responses.Part), [None, Some(Str)]), [InvalidResponse(Str)])
output_item = |item| match Wire.str_field(item, "type") {
	"message" => output_message(item)
	"function_call" => {
		call_id = Wire.str_field(item, "call_id")
		name = Wire.str_field(item, "name")
		arguments = (item.get("arguments") ?? Null).as_str() ? |_| InvalidResponse("function call has no arguments string")
		if call_id.is_empty() or name.is_empty() {
			return Err(InvalidResponse("function call has no call_id or name"))
		}
		Ok(([ToolCall({ id: call_id, name, arguments })], None))
	}
	"reasoning" if !Wire.str_field(item, "encrypted_content").is_empty() => Ok(([Native(item)], None))
	_ => Ok(([], None))
}

output_message : JsonValue -> Try((List(Responses.Part), [None, Some(Str)]), [InvalidResponse(Str)])
output_message = |item| {
	blocks = (item.get("content") ?? Null).as_list() ? |_| InvalidResponse("the output message has no content list")
	var $texts = []
	var $refusal = None
	for block in blocks {
		match Wire.str_field(block, "type") {
			"output_text" => {
				value = (block.get("text") ?? Null).as_str() ? |_| InvalidResponse("the output text block has no text")
				$texts = $texts.append(Text(value))
			}
			"refusal" if $refusal == None => {
				$refusal = Some(Wire.str_field(block, "refusal"))
			}
			_ => {}
		}
	}
	Ok(($texts, $refusal))
}

stop_reason : JsonValue, Str, List(Responses.Part), [None, Some(Str)] -> Responses.Stop
stop_reason = |doc, status, parts, refusal| match status {
	"incomplete" => {
		reason = Wire.str_field(doc.get("incomplete_details") ?? Null, "reason")
		match reason {
			"max_output_tokens" => MaxTokens
			"content_filter" => Refusal("content_filter")
			"" => Other("incomplete")
			other => Other(other)
		}
	}
	"completed" => match refusal {
		Some(reason) => Refusal(reason)
		None => if (parts.any(is_call)) ToolUse else EndTurn
	}
	other => Other(other)
}

is_call : Responses.Part -> Bool
is_call = |part| match part {
	ToolCall(_) => True
	_ => False
}
