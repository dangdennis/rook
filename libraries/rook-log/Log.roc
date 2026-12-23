## A structured event, built from fields you select and rendered as a line for your
## sink.
Log :: { name : Str, fields : List((Str, Value)) }.{

	## `Text` over 512 bytes becomes `[oversize]`, for values that must be whole or
	## absent. `Excerpt` keeps the first 512 bytes, marked with `…`, for free text.
	Value : [Text(Str), Excerpt(Str), Number(I128), Flag(Bool)]

	## A field name: 1 to 64 bytes, and not `event`. Literals are checked at compile
	## time; use `parse` for run-time text.
	Key :: Str.{

		from_quote : Str -> Try(Key, [BadQuotedBytes(Str)])
		from_quote = |text|
			Key.parse(text).map_err(|_| BadQuotedBytes("a log field name has 1 to 64 bytes and is not \"event\""))

		parse : Str -> Try(Key, [InvalidKey])
		parse = |text|
			if text == "event" or text.is_empty() or text.count_utf8_bytes() > 64 {
				Err(InvalidKey)
			} else {
				Ok(Key.(text))
			}

		to_str : Key -> Str
		to_str = |Key.(text)| text
	}

	event : Str -> Log
	event = |name| Log.{ name: bounded(name), fields: [] }

	## Add or replace a field.
	field : Log, Key, Value -> Log
	field = |entry, key, value| {
		label = key.to_str()
		kept = match value {
			Text(text) => Text(bounded(text))
			Excerpt(text) => Text(excerpt(text))
			other => other
		}
		match entry {
			Log.{ name, fields } => {
				others = fields.drop_if(|(k, _)| k == label)
				Log.{ name, fields: others.append((label, kept)) }
			}
		}
	}

	## Render JSON for a collector, or key-value text for a console.
	line : Log, [Json, Text] -> Str
	line = |entry, format| {
		match format {
			Json => {
				fields = entry.fields.map(|(key, value)| "${quote(key)}:${encode(value)}")
				parts = ["\"event\":${quote(entry.name)}"].concat(fields)
				"{${Str.join_with(parts, ",")}}"
			}
			Text => {
				fields = entry.fields.map(|(key, value)| "${atom(key)}=${encode(value)}")
				Str.join_with([atom(entry.name)].concat(fields), " ")
			}
		}
	}
}

bounded : Str -> Str
bounded = |s| if (s.count_utf8_bytes() > 512) "[oversize]" else s

excerpt : Str -> Str
excerpt = |s| {
	bytes = s.to_utf8()
	if bytes.len() <= 512 {
		return s
	}
	var $end = 509
	# Step back over UTF-8 continuation bytes (10xxxxxx) to a character start.
	while $end > 0 and ((bytes.get($end) ?? 0).bitwise_and(0xC0) == 0x80) {
		$end = $end - 1
	}
	"${Str.from_utf8_lossy(bytes.take_first($end))}…"
}

atom : Str -> Str
atom = |s| if (!s.is_empty() and s.to_utf8().all(is_atom_byte)) s else quote(s)

is_atom_byte : U8 -> Bool
is_atom_byte = |b|
	(b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z') or (b >= '0' and b <= '9') or b == '.' or b == '_'

quote : Str -> Str
quote = |s| Json.to_str(s)

encode : Log.Value -> Str
encode = |v| match v {
	Text(s) | Excerpt(s) => quote(s)
	Number(n) => n.to_str()
	Flag(b) => if b {
		"true"
	} else {
		"false"
	}
}

expect Log.event("worker").field("tries", Number(2)).field("ready", Flag(Bool.True)).line(Json) == "{\"event\":\"worker\",\"tries\":2,\"ready\":true}"
expect Log.event("a").field("id", Number(1)).field("id", Number(2)).line(Json) == "{\"event\":\"a\",\"id\":2}"
expect Log.event("a").field("message", Text("one\ntwo")).line(Text) == "a message=\"one\\ntwo\""
expect Log.event("a").field("message", Text(Str.repeat("a", 513))).line(Json).contains("[oversize]")
expect Log.event("a").field("reply", Excerpt("short")).line(Json) == "{\"event\":\"a\",\"reply\":\"short\"}"
expect {
	line = Log.event("a").field("reply", Excerpt(Str.repeat("é", 300))).line(Text)
	line.starts_with("a reply=\"é") and line.ends_with("é…\"") and line.count_utf8_bytes() <= 530
}

expect Log.Key.parse("user_id").map_ok(|key| key.to_str()) == Ok("user_id")
expect Log.Key.parse("event").is_err()
expect Log.Key.parse("").is_err()
expect Log.Key.parse(Str.repeat("k", 65)).is_err()

expect
	match Log.Key.parse(Str.repeat("k", 64)) {
		Ok(key) => Log.event("a").field(key, Flag(Bool.False)).line(Text) == "a ${Str.repeat("k", 64)}=false"
		Err(_) => False
	}
