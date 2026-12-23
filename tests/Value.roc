Value := [Null, Boolean(Bool), Number(Str), Text(Str), Array(List(Value)), Object(List((Str, Value)))].{
	parse : Str -> Try(Value, Str)
	parse = |json| {
		bytes = json.to_utf8()
		(value, end) = parse_value(bytes, space(bytes, 0))?
		if space(bytes, end) == bytes.len() {
			Ok(value)
		} else {
			Err("Unexpected text at byte ${end.to_str()} of the JSON document")
		}
	}

	at : Value, List(Str) -> Try(Value, Str)
	at = |value, path|
		path.fold_try(
			value,
			|current, key|
				match current {
					Object(fields) =>
						match fields.find_last(|(name, _)| name == key) {
							Ok((_, field)) => Ok(field)
							Err(_) => Err("No ${Str.inspect(key)} in ${Str.inspect(path)}")
						}
					Array(elements) =>
						match U64.from_str(key) {
							Ok(index) => elements.get(index).map_err(|_| "No item ${key} in ${Str.inspect(path)}")
							Err(_) => Err("${Str.inspect(path)}: ${key} indexes an array")
						}
					_ => Err("${Str.inspect(path)}: ${key} looks into a scalar")
				},
		)

	defines : Value, List(Str) -> Bool
	defines = |value, path| at(value, path).is_ok()

	text_at : Value, List(Str) -> Str
	text_at = |value, path|
		match at(value, path) {
			Ok(Text(string)) => string
			_ => ""
		}

	matches : Value, List(Str), Str -> Bool
	matches = |value, path, json|
		match at(value, path) {
			Ok(found) => is(found, json)
			Err(_) => Bool.False
		}

	parses_as : Str, Str -> Bool
	parses_as = |document, json|
		match parse(document) {
			Ok(value) => is(value, json)
			Err(_) => Bool.False
		}

	parses_with : Str, List(Str), Str -> Bool
	parses_with = |document, path, json|
		match parse(document) {
			Ok(value) => matches(value, path, json)
			Err(_) => Bool.False
		}

	keys : Value -> List(Str)
	keys = |value|
		match value {
			Object(fields) => fields.map(|(name, _)| name)
			_ => []
		}

	items : Value -> List(Value)
	items = |value|
		match value {
			Array(list) => list
			_ => []
		}

	text : Value -> Try(Str, [NotText])
	text = |value|
		match value {
			Text(string) => Ok(string)
			_ => Err(NotText)
		}

	same : Value, Value -> Bool
	same = |a, b|
		match (a, b) {
			(Null, Null) => Bool.True
			(Boolean(x), Boolean(y)) => x == y
			(Number(x), Number(y)) => x == y or (I64.from_str(x) == I64.from_str(y) and I64.from_str(x).is_ok())
			(Text(x), Text(y)) => x == y
			(Array(xs), Array(ys)) => xs.len() == ys.len() and List.map2(xs, ys, |x, y| same(x, y)).all(|ok| ok)
			(Object(xs), Object(ys)) =>
				xs.len() == ys.len()
					and xs.all(
						|(name, x)|
							match ys.find_first(|(other, _)| other == name) {
								Ok((_, y)) => same(x, y)
								Err(_) => Bool.False
							},
					)
			_ => Bool.False
		}

	is : Value, Str -> Bool
	is = |value, json|
		match parse(json) {
			Ok(expected) => same(value, expected)
			Err(_) => Bool.False
		}

	to_inspect : Value -> Str
	to_inspect = |value| render(value)
}

render : Value -> Str
render = |value|
	match value {
		Null => "null"
		Boolean(b) => if (b) "true" else "false"
		Number(n) => n
		Text(t) => Json.to_str(t)
		Array(items) => "[${Str.join_with(items.map(render), ", ")}]"
		Object(fields) => "{${Str.join_with(fields.map(|(name, field)| "${Json.to_str(name)}: ${render(field)}"), ", ")}}"
	}

at_byte : List(U8), U64 -> U8
at_byte = |bytes, index| bytes.get(index) ?? 0

space : List(U8), U64 -> U64
space = |bytes, from| {
	var $at = from
	while $at < bytes.len() and (at_byte(bytes, $at) == ' ' or at_byte(bytes, $at) == '\n' or at_byte(bytes, $at) == '\t' or at_byte(bytes, $at) == '\r') {
		$at = $at + 1
	}
	$at
}

literal : List(U8), U64, Str -> Bool
literal = |bytes, from, word| bytes.sublist({ start: from, len: word.count_utf8_bytes() }) == word.to_utf8()

parse_value : List(U8), U64 -> Try((Value, U64), Str)
parse_value = |bytes, from| {
	byte = at_byte(bytes, from)
	if byte == '{' {
		parse_object(bytes, space(bytes, from + 1))
	} else if byte == '[' {
		parse_array(bytes, space(bytes, from + 1))
	} else if byte == '"' {
		(string, end) = parse_string(bytes, from + 1)?
		Ok((Text(string), end))
	} else if literal(bytes, from, "true") {
		Ok((Boolean(Bool.True), from + 4))
	} else if literal(bytes, from, "false") {
		Ok((Boolean(Bool.False), from + 5))
	} else if literal(bytes, from, "null") {
		Ok((Null, from + 4))
	} else {
		var $end = from
		while $end < bytes.len() and is_number_byte(at_byte(bytes, $end)) {
			$end = $end + 1
		}
		if $end == from {
			Err("Unexpected JSON at byte ${from.to_str()}")
		} else {
			Ok((Number(Str.from_utf8_lossy(bytes.sublist({ start: from, len: $end - from }))), $end))
		}
	}
}

is_number_byte : U8 -> Bool
is_number_byte = |b| (b >= '0' and b <= '9') or b == '-' or b == '+' or b == '.' or b == 'e' or b == 'E'

parse_array : List(U8), U64 -> Try((Value, U64), Str)
parse_array = |bytes, from| {
	if at_byte(bytes, from) == ']' {
		return Ok((Array([]), from + 1))
	}
	var $items = []
	var $at = from
	while Bool.True {
		(item, end) = parse_value(bytes, space(bytes, $at))?
		$items = $items.append(item)
		next = space(bytes, end)
		if at_byte(bytes, next) == ',' {
			$at = next + 1
		} else if at_byte(bytes, next) == ']' {
			return Ok((Array($items), next + 1))
		} else {
			return Err("Expected , or ] at byte ${next.to_str()}")
		}
	}
}

parse_object : List(U8), U64 -> Try((Value, U64), Str)
parse_object = |bytes, from| {
	if at_byte(bytes, from) == '}' {
		return Ok((Object([]), from + 1))
	}
	var $fields = []
	var $at = from
	while Bool.True {
		key_start = space(bytes, $at)
		if at_byte(bytes, key_start) != '"' {
			return Err("Expected a key at byte ${key_start.to_str()}")
		}
		(key, key_end) = parse_string(bytes, key_start + 1)?
		colon = space(bytes, key_end)
		if at_byte(bytes, colon) != ':' {
			return Err("Expected : at byte ${colon.to_str()}")
		}
		(field, end) = parse_value(bytes, space(bytes, colon + 1))?
		$fields = $fields.append((key, field))
		next = space(bytes, end)
		if at_byte(bytes, next) == ',' {
			$at = next + 1
		} else if at_byte(bytes, next) == '}' {
			return Ok((Object($fields), next + 1))
		} else {
			return Err("Expected , or } at byte ${next.to_str()}")
		}
	}
}

parse_string : List(U8), U64 -> Try((Str, U64), Str)
parse_string = |bytes, from| {
	var $out = []
	var $at = from
	while $at < bytes.len() {
		byte = at_byte(bytes, $at)
		if byte == '"' {
			return Ok((Str.from_utf8_lossy($out), $at + 1))
		} else if byte == '\\' {
			escape = at_byte(bytes, $at + 1)
			if escape == 'u' {
				first = hex4(bytes, $at + 2)?
				if first >= 0xD800 and first < 0xDC00 and at_byte(bytes, $at + 6) == '\\' and at_byte(bytes, $at + 7) == 'u' {
					second = hex4(bytes, $at + 8)?
					$out = $out.concat(utf8(0x10000 + (first - 0xD800) * 0x400 + (second - 0xDC00)))
					$at = $at + 12
				} else {
					$out = $out.concat(utf8(first))
					$at = $at + 6
				}
			} else {
				decoded = match escape {
					'n' => '\n'
					't' => '\t'
					'r' => '\r'
					'b' => 8
					'f' => 12
					other => other
				}
				$out = $out.append(decoded)
				$at = $at + 2
			}
		} else {
			$out = $out.append(byte)
			$at = $at + 1
		}
	}
	Err("Unterminated JSON string at byte ${from.to_str()}")
}

hex4 : List(U8), U64 -> Try(U32, Str)
hex4 = |bytes, from|
	bytes.sublist({ start: from, len: 4 }).fold_try(
		0,
		|total, b|
			if b >= '0' and b <= '9' {
				Ok(total * 16 + (b - '0').to_u32())
			} else if b >= 'a' and b <= 'f' {
				Ok(total * 16 + (b - 'a' + 10).to_u32())
			} else if b >= 'A' and b <= 'F' {
				Ok(total * 16 + (b - 'A' + 10).to_u32())
			} else {
				Err("Bad \\u escape at byte ${from.to_str()}")
			},
	)

utf8 : U32 -> List(U8)
utf8 = |code|
	if code < 0x80 {
		[code.to_u8_wrap()]
	} else if code < 0x800 {
		[(0xC0 + code // 64).to_u8_wrap(), (0x80 + code % 64).to_u8_wrap()]
	} else if code < 0x10000 {
		[(0xE0 + code // 4096).to_u8_wrap(), (0x80 + (code // 64) % 64).to_u8_wrap(), (0x80 + code % 64).to_u8_wrap()]
	} else {
		[(0xF0 + code // 262144).to_u8_wrap(), (0x80 + (code // 4096) % 64).to_u8_wrap(), (0x80 + (code // 64) % 64).to_u8_wrap(), (0x80 + code % 64).to_u8_wrap()]
	}

expect {
	parsed = Value.parse("{\"a\": [1, {\"in\": \"caf\\u00e9 \\ud83d\\ude00\"}], \"b\": true, \"c\": null}")
	match parsed {
		Ok(value) => Value.at(value, ["a", "1", "in"]).map_ok(Value.text) == Ok(Ok("café 😀")) and Value.is(value, "{\"c\": null, \"b\": true, \"a\": [1, {\"in\": \"café 😀\"}]}")
		Err(_) => Bool.False
	}
}

expect Value.parse("[1, 2").is_err()

expect
	match Value.parse("{\"x\": {\"y\": 2}}") {
		Ok(value) => Value.keys(value) == ["x"] and !Value.defines(value, ["x", "z"]) and Value.is(Value.at(value, ["x"]) ?? Null, "{\"y\":2}")
		Err(_) => Bool.False
	}

expect
	match Value.parse("[{\"name\": \"a\", \"in\": \"path\"}]") {
		Ok(value) => Value.text_at(value, ["0", "name"]) == "a" and Value.matches(value, ["0", "in"], "\"path\"") and !Value.matches(value, ["0", "x"], "1")
		Err(_) => Bool.False
	}

expect Value.parses_as("{\"page\": 7, \"text\": \"hello\"}", "{\"text\":\"hello\",\"page\":7}")
expect !Value.parses_as("{\"page\": 7, \"text\": \"hello\", \"x\": 1}", "{\"text\":\"hello\",\"page\":7}")
expect Value.parses_with("{\"page\": 1, \"text\": \"x\"}", ["page"], "1")
