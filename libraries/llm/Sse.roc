## Read a Server-Sent Events stream chunk by chunk. Chunks can end anywhere, even inside
## a character or between `\r` and `
## `.
##
## ```roc
## var $parser = Sse.new
## (parser, messages) = $parser.feed(chunk)?
## $parser = parser
## for message in messages { ... message.event, message.data ... }
## ```
##
## As the specification says, a message with no `data` is dropped, several `data` lines
## join with `
## `, and `id` carries over to later messages. Comments, `retry` and unknown fields are
## ignored.
Sse :: {
	line : Line,
	skip_lf : Bool,
	event : Str,
	data : List(Str),
	data_bytes : U64,
	id : Str,
}.{

	## `event` is "message" when the stream named none.
	Message : { event : Str, data : Str, id : Str }

	Error : [LineTooLong, EventTooLarge]

	## The most bytes in a line, without its ending.
	max_line_bytes : U64
	max_line_bytes = 4 * 1024 * 1024

	new : Sse
	new = Sse.{ line: empty_line, skip_lf: False, event: "", data: [], data_bytes: 0, id: "" }

	## Read every message that this chunk completes. An event has at most 4 MiB of
	## joined data in 4,096 lines.
	feed : Sse, List(U8) -> Try((Sse, List(Message)), Error)
	feed = |parser, chunk| {
		var $state = parser
		var $cursor = 0
		var $messages = []
		while $cursor < chunk.len() {
			(next, cursor, found) = feed_next($state, chunk, $cursor)?
			$state = next
			$cursor = cursor
			match found {
				Message(message) => {
					$messages = $messages.append(message)
				}
				More => {}
			}
		}
		Ok(($state, $messages))
	}

	## Read up to one event. After `Message`, resume at the returned cursor in the same
	## chunk; after `More`, start a new chunk at zero.
	feed_next : Sse, List(U8), U64 -> Try((Sse, U64, [More, Message(Message)]), Error)
	feed_next = |Sse.(parser), bytes, from| {
		var $state = Sse.(parser)
		var $line = parser.line
		var $at = from
		var $start = from
		var $skip_lf = parser.skip_lf
		while $at < bytes.len() {
			byte = bytes.get($at) ?? 0
			if $skip_lf and byte == '\n' {
				$at = $at + 1
				$start = $at
				$skip_lf = False
			} else if byte == '\r' or byte == '\n' {
				fragment = bytes.sublist({ start: $start, len: $at - $start })
				line = append_fragment($line, fragment)?
				(next, message) = finish_line($state, line)?
				$at = $at + 1
				$start = $at
				$skip_lf = byte == '\r'
				$state = next
				$line = empty_line
				match message {
					Message(value) => return Ok((with_line($state, empty_line, $skip_lf), $at, Message(value)))
					More => {}
				}
			} else {
				$at = $at + 1
				$skip_lf = False
				if $at - $start > max_line_bytes - $line.size {
					return Err(LineTooLong)
				}
			}
		}
		tail = bytes.sublist({ start: $start, len: $at - $start })
		line = append_fragment($line, tail)?
		Ok((with_line($state, line, $skip_lf), $at, More))
	}

	with_line : Sse, Line, Bool -> Sse
	with_line = |Sse.(parser), line, skip_lf| Sse.{ ..parser, line, skip_lf }
}

# Only the small tail grows byte by byte. Sealing full blocks keeps a chunk boundary
# from copying or rescanning a long partial line.
Blocks := [NoBlocks, Block(List(U8), Box(Blocks))]

Line : { blocks : Blocks, tail : List(U8), size : U64 }

empty_line : Line
empty_line = { blocks: NoBlocks, tail: [], size: 0 }

append_fragment : Line, List(U8) -> Try(Line, [LineTooLong])
append_fragment = |line, fragment| {
	if fragment.is_empty() {
		return Ok(line)
	}
	if fragment.len() > Sse.max_line_bytes - line.size {
		return Err(LineTooLong)
	}
	size = line.size + fragment.len()
	if fragment.len() >= 4096 {
		before = if (line.tail.is_empty()) line.blocks else Block(line.tail, Box.box(line.blocks))
		Ok({ size, tail: [], blocks: Block(fragment, Box.box(before)) })
	} else {
		tail = line.tail.concat(fragment)
		if tail.len() >= 4096 {
			Ok({ size, tail: [], blocks: Block(tail, Box.box(line.blocks)) })
		} else {
			Ok({ ..line, size, tail })
		}
	}
}

line_bytes : Line -> List(U8)
line_bytes = |line| {
	if line.size == line.tail.len() {
		return line.tail
	}
	var $remaining = line.blocks
	var $reverse = []
	while True {
		match $remaining {
			NoBlocks => break
			Block(bytes, rest) => {
				$reverse = $reverse.append(bytes)
				$remaining = Box.unbox(rest)
			}
		}
	}
	var $bytes = List.with_capacity(line.size)
	var $index = $reverse.len()
	while $index > 0 {
		$index = $index - 1
		$bytes = $bytes.concat($reverse.get($index) ?? [])
	}
	$bytes.concat(line.tail)
}

finish_line : Sse, Line -> Try((Sse, [More, Message(Sse.Message)]), Sse.Error)
finish_line = |Sse.(parser), line| {
	if line.size == 0 {
		next = { ..parser, line: empty_line, event: "", data: [], data_bytes: 0 }
		if parser.data.is_empty() {
			return Ok((Sse.(next), More))
		}
		name = if (parser.event.is_empty()) "message" else parser.event
		return Ok((Sse.(next), Message({ event: name, data: Str.join_with(parser.data, "\n"), id: parser.id })))
	}
	bytes = line_bytes(line)
	next = { ..parser, line: empty_line }
	if bytes.first() == Ok(':') {
		return Ok((Sse.(next), More))
	}
	(field, value) = split_field(bytes)
	state = match field {
		"event" => { ..next, event: value }
		"id" if !value.contains("\u(0)") => { ..next, id: value }
		"data" => {
			separator = if (parser.data.is_empty()) 0 else 1
			size = parser.data_bytes + value.to_utf8().len() + separator
			if parser.data.len() >= max_event_lines or size > max_event_bytes {
				return Err(EventTooLarge)
			}
			{ ..next, data: parser.data.append(value), data_bytes: size }
		}
		_ => next
	}
	Ok((Sse.(state), More))
}

max_event_bytes : U64
max_event_bytes = 4 * 1024 * 1024

max_event_lines : U64
max_event_lines = 4_096

split_field : List(U8) -> (Str, Str)
split_field = |line|
	match line.find_first_index(|c| c == ':') {
		Ok(colon) => {
			rest = line.drop_first(colon + 1)
			value = if (rest.first() == Ok(' ')) rest.drop_first(1) else rest
			(Str.from_utf8_lossy(line.take_first(colon)), Str.from_utf8_lossy(value))
		}
		Err(_) => (Str.from_utf8_lossy(line), "")
	}

feed_all : List(Str) -> Try(List(Sse.Message), [LineTooLong, EventTooLarge])
feed_all = |chunks| {
	var $parser = Sse.new
	var $messages = []
	for chunk in chunks {
		(parser, messages) = $parser.feed(chunk.to_utf8())?
		$parser = parser
		$messages = $messages.concat(messages)
	}
	Ok($messages)
}

# Anthropic's own format: an `event` line, one `data` line, a blank line.
expect
	feed_all(["event: session.status_running\ndata: {\"type\":\"session.status_running\"}\n\nevent: agent.message\ndata: {\"a\":1}\n\n"])
		== Ok([{ event: "session.status_running", data: "{\"type\":\"session.status_running\"}", id: "" }, { event: "agent.message", data: "{\"a\":1}", id: "" }])

# Chunks split mid-field, mid-line, and between `\r` and `\n`.
expect
	feed_all(["ev", "ent: x\r", "\ndata: one\r", "\n", "\r\n"])
		== Ok([{ event: "x", data: "one", id: "" }])

# A UTF-8 character split across chunks arrives whole.
expect {
	first = "data: caf".to_utf8().append(0xC3)
	second = [0xA9].concat("\n\n".to_utf8())
	match Sse.new.feed(first) {
		Ok((parser, [])) =>
			match parser.feed(second) {
				Ok((_, messages)) => messages == [{ event: "message", data: "café", id: "" }]
				Err(_) => False
			}
		_ => False
	}
}

# Comments (heartbeats) and unknown fields are ignored; data lines join with `\n`.
expect
	feed_all([": ping\n\ndata: a\nretry: 10\nfoo: bar\ndata: b\n\n"])
		== Ok([{ event: "message", data: "a\nb", id: "" }])

# `id` carries over to later messages; a lone `\r` ends a line.
expect
	feed_all(["id: 7\rdata: x\r\rdata: y\n\n"])
		== Ok([{ event: "message", data: "x", id: "7" }, { event: "message", data: "y", id: "7" }])

# A message whose blank line has not arrived yet is not given out.
expect feed_all(["data: half"]) == Ok([])

# A blank line with no data drops the event name.
expect feed_all(["event: a\n\ndata: b\n\n"]) == Ok([{ event: "message", data: "b", id: "" }])

# No space after the colon, and a field with no colon.
expect feed_all(["data:x\ndata\n\n"]) == Ok([{ event: "message", data: "x\n", id: "" }])

expect {
	long = List.repeat('a', Sse.max_line_bytes + 1)
	match Sse.new.feed(long) {
		Err(LineTooLong) => True
		_ => False
	}
}

expect {
	line = List.repeat('a', Sse.max_line_bytes + 1).append('\n')
	match Sse.new.feed(line) {
		Err(LineTooLong) => True
		_ => False
	}
}

expect {
	batch = Str.join_with(List.repeat("data: x\n", max_event_lines), "").to_utf8()
	(state, messages) = Sse.new.feed(batch)?
	messages == [] and match state.feed("data: y\n".to_utf8()) {
		Err(EventTooLarge) => True
		_ => False
	}
}

expect {
	line = "data: ".to_utf8().concat(List.repeat('a', max_event_bytes / 2)).append('\n')
	(state, _) = Sse.new.feed(line)?
	match state.feed(line) {
		Err(EventTooLarge) => True
		_ => False
	}
}

expect feed_all(["data: value\r\r"]) == Ok([{ event: "message", data: "value", id: "" }])

expect {
	word = Str.join_with(List.repeat("a", 4_097), "")
	chunks = ["data: "].concat(List.repeat("a", 4_097)).append("\n\n")
	feed_all(chunks) == Ok([{ event: "message", data: word, id: "" }])
}
