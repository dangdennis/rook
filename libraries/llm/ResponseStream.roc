import http.Response
import rook.JsonValue
import rook.MediaType
import Responses
import Sse
import Wire

## Decode one Responses event stream from successive HTTP body chunks.
ResponseStream :: { parser : Sse, received : U64, final : [Pending, Done(Responses.Reply)] }.{

	## Text and refusal deltas are for display. `FunctionArguments` names an output
	## item, not the call id; use the final reply's tool calls to run functions. After
	## `Finished`, `finish` succeeds.
	Event : [
		TextDelta(Str),
		RefusalDelta(Str),
		FunctionArgumentsDelta({ item_id : Str, delta : Str }),
		FunctionArguments({ item_id : Str, arguments : Str }),
		Finished,
	]

	Error : [InvalidEvent(Str), Failed(Str), TooLarge]

	## Prefer `start`, which checks the HTTP response head.
	new : ResponseStream
	new = ResponseStream.{ parser: Sse.new, received: 0, final: Pending }

	## Check the response head before passing any body to `feed`: a success status with
	## exactly one SSE `Content-Type`.
	start : Response -> Try(ResponseStream, [HttpStatus(U16), InvalidContentType])
	start = |head| {
		status = head.status()
		if status < 200 or status >= 300 {
			return Err(HttpStatus(status))
		}
		types = head.headers().keep_if(|h| h.name.with_ascii_lowercased() == "content-type")
		match types {
			[header] if MediaType.from_header(header.value) == Ok("text/event-stream") => Ok(new)
			_ => Err(InvalidContentType)
		}
	}

	## Feed a chunk and get the events it completes. The limits are 4 MiB a line, 4 MiB
	## and 4,096 data lines an event, and 32 MiB in all. Bytes after the terminal event
	## are ignored.
	feed : ResponseStream, List(U8) -> Try((ResponseStream, List(Event)), Error)
	feed = |stream, chunk| {
		if stream.final != Pending {
			return Ok((stream, []))
		}
		room = max_stream_bytes - stream.received
		bytes = chunk.take_first(room)
		var $parser = stream.parser
		var $cursor = 0
		var $events = []
		while $cursor < bytes.len() {
			(parser, cursor, found) = Sse.feed_next($parser, bytes, $cursor) ? |_| TooLarge
			$parser = parser
			$cursor = cursor
			match found {
				More => {}
				Message(message) =>
					match event(message)? {
						Skip => {}
						Emit(value) => {
							$events = $events.append(value)
						}
						Terminal(reply) => return Ok((
							ResponseStream.{ parser, received: stream.received + cursor, final: Done(reply) },
							$events.append(Finished),
						))
					}
			}
		}
		if chunk.len() > room {
			return Err(TooLarge)
		}
		Ok((ResponseStream.{ parser: $parser, received: stream.received + $cursor, final: Pending }, $events))
	}

	## The final reply, complete or not. `UnexpectedEnd` means the transport closed
	## before a terminal event.
	finish : ResponseStream -> Try(Responses.Reply, [UnexpectedEnd])
	finish = |stream| match stream.final {
		Pending => Err(UnexpectedEnd)
		Done(reply) => Ok(reply)
	}
}

max_stream_bytes : U64
max_stream_bytes = 32 * 1024 * 1024

event : Sse.Message -> Try([Skip, Emit(ResponseStream.Event), Terminal(Responses.Reply)], ResponseStream.Error)
event = |message| {
	doc = JsonValue.parse(message.data) ? |_| InvalidEvent("SSE data is not JSON")
	kind = Wire.str_field(doc, "type")
	match kind {
		"response.output_text.delta" => Ok(Emit(TextDelta(required_text(doc, "delta")?)))
		"response.refusal.delta" => Ok(Emit(RefusalDelta(required_text(doc, "delta")?)))
		"response.function_call_arguments.delta" =>
			Ok(Emit(FunctionArgumentsDelta({ item_id: required_text(doc, "item_id")?, delta: required_text(doc, "delta")? })))
		"response.function_call_arguments.done" =>
			Ok(
				Emit(
					FunctionArguments({
						item_id: required_text(doc, "item_id")?,
						arguments: required_text(doc, "arguments")?,
					}),
				),
			)
		"response.completed" => terminal(doc, "completed")
		"response.incomplete" => terminal(doc, "incomplete")
		"response.failed" => {
			response = doc.get("response") ?? Null
			failure = response.get("error") ?? Null
			Err(Failed(Wire.str_field(failure, "code")))
		}
		"error" => Err(Failed(Wire.str_field(doc, "code")))
		"" => Err(InvalidEvent("SSE event has no type"))
		_ => Ok(Skip)
	}
}

terminal : JsonValue, Str -> Try([Skip, Emit(ResponseStream.Event), Terminal(Responses.Reply)], ResponseStream.Error)
terminal = |doc, status| {
	response = doc.get("response") ?? Null
	if Wire.str_field(response, "status") != status {
		return Err(InvalidEvent("terminal event does not match the response status"))
	}
	reply = Responses.reply(response) ? |InvalidResponse(problem)| InvalidEvent(problem)
	Ok(Terminal(reply))
}

required_text : JsonValue, Str -> Try(Str, ResponseStream.Error)
required_text = |doc, name| (doc.get(name) ?? Null).as_str().map_err(|_| InvalidEvent("missing or invalid ".concat(name)))

sse : Str -> List(U8)
sse = |data| Str.join_with(["data: ", data, "\n\n"], "").to_utf8()

expect {
	initial = "event: response.output_text.delta\r\ndata: {\"type\":\"response.output_"
	(parser, none) = ResponseStream.new.feed(initial.to_utf8())?
	(next, deltas) = parser.feed("text.delta\",\"delta\":\"Hi\"}\r\n\r\n".to_utf8())?
	none == [] and deltas == [TextDelta("Hi")] and next.finish() == Err(UnexpectedEnd)
}

expect {
	(parser, first) = ResponseStream.new.feed(sse("{\"type\":\"response.output_text.delta\",\"delta\":\"Hi\"}"))?
	(payload, last) = parser.feed(sse("{\"type\":\"response.completed\",\"response\":{\"id\":\"resp_1\",\"status\":\"completed\",\"output\":[{\"type\":\"message\",\"content\":[{\"type\":\"output_text\",\"text\":\"Hi\"}]}]}}"))?
	reply = payload.finish()?
	first == [TextDelta("Hi")] and last == [Finished]
		and reply.parts == [Text("Hi")] and reply.stop == EndTurn
}

expect {
	(_, events) = ResponseStream.new.feed(sse("{\"type\":\"response.function_call_arguments.done\",\"item_id\":\"fc_1\",\"arguments\":\"{}\"}"))?
	events == [FunctionArguments({ item_id: "fc_1", arguments: "{}" })]
}

expect {
	(stream, events) = ResponseStream.new.feed(sse("{\"type\":\"response.incomplete\",\"response\":{\"status\":\"incomplete\",\"incomplete_details\":{\"reason\":\"max_output_tokens\"},\"output\":[]}}"))?
	reply = stream.finish()?
	events == [Finished] and reply.stop == MaxTokens
}

expect error_of(ResponseStream.new.feed(sse("{\"type\":\"error\",\"code\":\"server_error\"}"))) == Some(Failed("server_error"))

expect error_of(ResponseStream.new.feed(sse("[DONE]"))) == Some(InvalidEvent("SSE data is not JSON"))

expect {
	(_, events) = ResponseStream.new.feed(sse("{\"type\":\"response.refusal.delta\",\"delta\":\"I cannot\"}"))?
	events == [RefusalDelta("I cannot")]
}

expect {
	(parser, _) = ResponseStream.new.feed(sse("{\"type\":\"response.output_text.delta\",\"delta\":\"Partial\"}"))?
	failed = sse("{\"type\":\"response.failed\",\"response\":{\"status\":\"failed\",\"error\":{\"code\":\"server_error\"}}}")
	error_of(parser.feed(failed)) == Some(Failed("server_error"))
		and parser.finish() == Err(UnexpectedEnd)
}

expect error_of(ResponseStream.new.feed(sse("{\"type\":\"response.output_text.delta\"}"))) == Some(InvalidEvent("missing or invalid delta"))

expect {
	state = ResponseStream.{ parser: Sse.new, received: max_stream_bytes, final: Pending }
	error_of(state.feed([0])) == Some(TooLarge)
}

error_of : Try(a, e) -> [None, Some(e)]
error_of = |value| match value {
	Ok(_) => None
	Err(failure) => Some(failure)
}

expect {
	(_, events) = ResponseStream.new.feed(sse("{\"type\":\"response.function_call_arguments.delta\",\"item_id\":\"fc_1\",\"delta\":\"{\"}"))?
	events == [FunctionArgumentsDelta({ item_id: "fc_1", delta: "{" })]
}

expect {
	head = Response.from_status(200).with_headers([{ name: "Content-Type", value: "Text/Event-Stream; charset=utf-8" }])
	ResponseStream.start(head).is_ok()
}

expect {
	head = Response.from_status(429).with_headers([{ name: "Content-Type", value: "text/event-stream" }])
	error_of(ResponseStream.start(head)) == Some(HttpStatus(429))
}

expect {
	head = Response.from_status(200).with_headers([
		{ name: "Content-Type", value: "text/event-stream" },
		{ name: "content-type", value: "application/json" },
	])
	error_of(ResponseStream.start(head)) == Some(InvalidContentType)
}

expect {
	head = Response.from_status(200).with_headers([{ name: "Content-Type", value: "application/json" }])
	error_of(ResponseStream.start(head)) == Some(InvalidContentType)
}

expect {
	end_chunk = sse("{\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"output\":[]}}")
	suffix = sse("not an event")
	(together, together_events) = ResponseStream.new.feed(end_chunk.concat(suffix))?
	(first, first_events) = ResponseStream.new.feed(end_chunk)?
	(separate, later_events) = first.feed(suffix)?
	together_events == first_events and later_events.is_empty()
		and together.finish() == separate.finish()
}
