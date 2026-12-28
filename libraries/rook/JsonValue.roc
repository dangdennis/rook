import Text
import Codec

## Parse JSON without a fixed schema. Numbers retain their spelling and
## objects preserve field order. Nesting is limited to 128 levels.
##
## ```roc
## schema : JsonValue
## schema = Object([
##     ("type", String("object")),
##     ("properties", Object([("city", Object([("type", String("string"))]))])),
##     ("required", Array([String("city")])),
## ])
## city = JsonValue.parse(arguments)?.get("city")?.as_str()?
## ```
JsonValue := [
	Null,
	Bool(Bool),
	Number(Str),
	String(Str),
	Array(List(JsonValue)),
	Object(List((Str, JsonValue))),
].{

	## Field order and the spelling of numbers count.
	is_eq : JsonValue, JsonValue -> Bool
	is_eq = |a, b|
		match (a, b) {
			(Null, Null) => True
			(Bool(x), Bool(y)) => x == y
			(Number(x), Number(y)) => x == y
			(String(x), String(y)) => x == y
			(Array(xs), Array(ys)) =>
				xs.len() == ys.len() and List.map2(xs, ys, is_eq).all(|same| same)

			(Object(xs), Object(ys)) => {
				same_field = |(xk, xv), (yk, yv)| xk == yk and is_eq(xv, yv)
				xs.len() == ys.len() and List.map2(xs, ys, same_field).all(|same| same)
			}

			_ => False
		}

	## The nesting limit before typed `Json.parse` calls.
	typed_depth_limit : U64
	typed_depth_limit = 512

	## Decode a known type from external text. The nesting limit also covers skipped fields.
	## Annotate the result to select the type. Use `parse` for an unknown schema.
	parse_typed : Str -> Try(_, [TooDeep, InvalidJson(Str)])
	parse_typed = |text|
		if exceeds_depth(text.to_utf8(), typed_depth_limit) {
			Err(TooDeep)
		} else {
			Ok(Json.parse(text)?)
		}

	## Scan nesting without recursion. The decoder still checks syntax.
	exceeds_depth : List(U8), U64 -> Bool
	exceeds_depth = |bytes, limit| {
		var $depth = 0
		var $in_string = False
		var $escaped = False
		for byte in bytes {
			if $in_string {
				if $escaped {
					$escaped = False
				} else if byte == '\\' {
					$escaped = True
				} else if byte == '"' {
					$in_string = False
				}
			} else if byte == '"' {
				$in_string = True
			} else if byte == '[' or byte == '{' {
				$depth = $depth + 1
				if $depth > limit {
					return True
				}
			} else if (byte == ']' or byte == '}') and $depth > 0 {
				$depth = $depth - 1
			}
		}
		False
	}

	max_depth : U64
	max_depth = 128

	## Parse one JSON document.
	parse : Str -> Try(JsonValue, [InvalidJson(Str)])
	parse = |text| {
		bytes = text.to_utf8()
		parsed = parse_value(bytes, skip_space(bytes, 0), 0)?
		end = skip_space(bytes, parsed.next)
		if end == bytes.len() {
			Ok(parsed.value)
		} else {
			Err(InvalidJson("unexpected text after the value at byte ${end.to_str()}"))
		}
	}

	to_str : JsonValue -> Str
	to_str = |value| Str.from_utf8_lossy(write([], value))

	## The value of an object field. `null` counts as missing, and the last of repeated
	## fields applies.
	get : JsonValue, Str -> Try(JsonValue, [Missing])
	get = |value, name|
		match value {
			Object(fields) => {
				var $found = Err(Missing)
				for (key, field) in fields {
					if key == name {
						$found = if (field == Null) Err(Missing) else Ok(field)
					}
				}
				$found
			}
			_ => Err(Missing)
		}

	## Set or replace a field. A value that is not an object does not change.
	with_field : JsonValue, Str, JsonValue -> JsonValue
	with_field = |value, name, field|
		match value {
			Object(fields) => Object(fields.drop_if(|(key, _)| key == name).append((name, field)))
			_ => value
		}

	as_str : JsonValue -> Try(Str, [WrongType])
	as_str = |value|
		match value {
			String(text) => Ok(text)
			_ => Err(WrongType)
		}

	as_bool : JsonValue -> Try(Bool, [WrongType])
	as_bool = |value|
		match value {
			Bool(b) => Ok(b)
			_ => Err(WrongType)
		}

	as_list : JsonValue -> Try(List(JsonValue), [WrongType])
	as_list = |value|
		match value {
			Array(items) => Ok(items)
			_ => Err(WrongType)
		}

	as_u64 : JsonValue -> Try(U64, [WrongType])
	as_u64 = |value|
		match value {
			Number(text) => U64.from_str(text).map_err(|_| WrongType)
			_ => Err(WrongType)
		}

	as_i64 : JsonValue -> Try(I64, [WrongType])
	as_i64 = |value|
		match value {
			Number(text) => I64.from_str(text).map_err(|_| WrongType)
			_ => Err(WrongType)
		}
}

Parsed : { value : JsonValue, next : U64 }

invalid : Str, U64 -> [InvalidJson(Str)]
invalid = |problem, at| InvalidJson("${problem} at byte ${at.to_str()}")

skip_space : List(U8), U64 -> U64
skip_space = |bytes, start| {
	var $at = start
	while $at < bytes.len() {
		match bytes.get($at) {
			Ok(byte) if byte == ' ' or byte == '\n' or byte == '\r' or byte == '\t' => {
				$at = $at + 1
			}
			_ => break
		}
	}
	$at
}

parse_value : List(U8), U64, U64 -> Try(Parsed, [InvalidJson(Str)])
parse_value = |bytes, at, depth|
	match bytes.get(at) {
		Err(_) => Err(invalid("the text ended where a value was expected", at))
		Ok(byte) =>
			if byte == '{' {
				parse_object(bytes, at, depth + 1)
			} else if byte == '[' {
				parse_array(bytes, at, depth + 1)
			} else if byte == '"' {
				read = parse_string(bytes, at)?
				Ok({ value: String(read.text), next: read.next })
			} else if byte == 't' {
				literal(bytes, at, "true", Bool(True))
			} else if byte == 'f' {
				literal(bytes, at, "false", Bool(False))
			} else if byte == 'n' {
				literal(bytes, at, "null", Null)
			} else if byte == '-' or is_digit(byte) {
				parse_number(bytes, at)
			} else {
				Err(invalid("unexpected character", at))
			}
	}

literal : List(U8), U64, Str, JsonValue -> Try(Parsed, [InvalidJson(Str)])
literal = |bytes, at, word, value| {
	expected = word.to_utf8()
	if bytes.sublist({ start: at, len: expected.len() }) == expected {
		Ok({ value, next: at + expected.len() })
	} else {
		Err(invalid("expected ${word}", at))
	}
}

is_digit : U8 -> Bool
is_digit = |byte| byte >= '0' and byte <= '9'

digits_from : List(U8), U64 -> U64
digits_from = |bytes, start| {
	var $at = start
	while $at < bytes.len() and is_digit(bytes.get($at) ?? 0) {
		$at = $at + 1
	}
	$at
}

parse_number : List(U8), U64 -> Try(Parsed, [InvalidJson(Str)])
parse_number = |bytes, start| {
	var $at = if (bytes.get(start) == Ok('-')) start + 1 else start
	match bytes.get($at) {
		Ok('0') => {
			$at = $at + 1
		}
		Ok(byte) if is_digit(byte) => {
			$at = digits_from(bytes, $at)
		}
		_ => return Err(invalid("expected a digit", $at))
	}
	if bytes.get($at) == Ok('.') {
		after = digits_from(bytes, $at + 1)
		if after == $at + 1 {
			return Err(invalid("expected a digit after the decimal point", after))
		}
		$at = after
	}
	if bytes.get($at) == Ok('e') or bytes.get($at) == Ok('E') {
		$at = $at + 1
		if bytes.get($at) == Ok('+') or bytes.get($at) == Ok('-') {
			$at = $at + 1
		}
		after = digits_from(bytes, $at)
		if after == $at {
			return Err(invalid("expected a digit in the exponent", after))
		}
		$at = after
	}
	text = Str.from_utf8(bytes.sublist({ start, len: $at - start })) ? |_| invalid("a number that is not text", start)
	Ok({ value: Number(text), next: $at })
}

code_unit : List(U8), U64 -> Try(U32, [InvalidJson(Str)])
code_unit = |bytes, at| {
	var $unit = 0
	for i in (0.U64).until(4) {
		byte = bytes.get(at + i) ?? 0
		digit = Codec.hex_value(byte) ? |_| invalid("expected four hex digits after \\u", at)
		$unit = $unit * 16 + digit.to_u32()
	}
	Ok($unit)
}

parse_string : List(U8), U64 -> Try({ text : Str, next : U64 }, [InvalidJson(Str)])
parse_string = |bytes, start| {
	var $out = []
	var $at = start + 1
	while True {
		byte = bytes.get($at) ? |_| invalid("the text ended inside a string", start)
		if byte == '"' {
			break
		} else if byte < 0x20 {
			return Err(invalid("a control character inside a string", $at))
		} else if byte == '\\' {
			escape = bytes.get($at + 1) ? |_| invalid("the text ended inside a string", start)
			if escape == 'u' {
				first = code_unit(bytes, $at + 2)?
				$at = $at + 6
				is_high = first >= 0xD800 and first <= 0xDBFF
				if is_high and bytes.get($at) == Ok('\\') and bytes.get($at + 1) == Ok('u') {
					second = code_unit(bytes, $at + 2)?
					if second >= 0xDC00 and second <= 0xDFFF {
						# A UTF-16 surrogate pair: 10 bits from each half.
						code_point = 0x10000 + (first - 0xD800) * 1024 + (second - 0xDC00)
						$out = $out.concat(Text.encode_code_point(code_point))
						$at = $at + 6
					} else {
						$out = $out.concat(Text.encode_code_point(0xFFFD))
					}
				} else if first >= 0xD800 and first <= 0xDFFF {
					$out = $out.concat(Text.encode_code_point(0xFFFD))
				} else {
					$out = $out.concat(Text.encode_code_point(first))
				}
			} else {
				decoded = match escape {
					'"' => '"'
					'\\' => '\\'
					'/' => '/'
					'b' => 8
					'f' => 12
					'n' => '\n'
					'r' => '\r'
					't' => '\t'
					_ => return Err(invalid("an unknown escape", $at))
				}
				$out = $out.append(decoded)
				$at = $at + 2
			}
		} else {
			$out = $out.append(byte)
			$at = $at + 1
		}
	}
	text = Str.from_utf8($out) ? |_| invalid("a string that is not UTF-8", start)
	Ok({ text, next: $at + 1 })
}

nesting_error : U64 -> [InvalidJson(Str)]
nesting_error = |start| {
	limit = JsonValue.max_depth.to_str()
	invalid("arrays and objects nested more than ${limit} deep", start)
}

parse_array : List(U8), U64, U64 -> Try(Parsed, [InvalidJson(Str)])
parse_array = |bytes, start, depth| {
	if depth > JsonValue.max_depth {
		return Err(nesting_error(start))
	}
	var $items = []
	var $at = skip_space(bytes, start + 1)
	if bytes.get($at) == Ok(']') {
		return Ok({ value: Array([]), next: $at + 1 })
	}
	while True {
		item = parse_value(bytes, $at, depth)?
		$items = $items.append(item.value)
		$at = skip_space(bytes, item.next)
		match bytes.get($at) {
			Ok(',') => {
				$at = skip_space(bytes, $at + 1)
			}
			Ok(']') => break
			_ => return Err(invalid("expected , or ]", $at))
		}
	}
	Ok({ value: Array($items), next: $at + 1 })
}

parse_object : List(U8), U64, U64 -> Try(Parsed, [InvalidJson(Str)])
parse_object = |bytes, start, depth| {
	if depth > JsonValue.max_depth {
		return Err(nesting_error(start))
	}
	var $fields = []
	var $at = skip_space(bytes, start + 1)
	if bytes.get($at) == Ok('}') {
		return Ok({ value: Object([]), next: $at + 1 })
	}
	while True {
		if bytes.get($at) != Ok('"') {
			return Err(invalid("expected a field name", $at))
		}
		key = parse_string(bytes, $at)?
		$at = skip_space(bytes, key.next)
		if bytes.get($at) != Ok(':') {
			return Err(invalid("expected :", $at))
		}
		field = parse_value(bytes, skip_space(bytes, $at + 1), depth)?
		$fields = $fields.append((key.text, field.value))
		$at = skip_space(bytes, field.next)
		match bytes.get($at) {
			Ok(',') => {
				$at = skip_space(bytes, $at + 1)
			}
			Ok('}') => break
			_ => return Err(invalid("expected , or }", $at))
		}
	}
	Ok({ value: Object($fields), next: $at + 1 })
}

write : List(U8), JsonValue -> List(U8)
write = |out, value|
	match value {
		Null => out.concat("null".to_utf8())
		Bool(True) => out.concat("true".to_utf8())
		Bool(False) => out.concat("false".to_utf8())
		Number(text) => out.concat(text.to_utf8())
		String(text) => out.concat(Json.to_str(text).to_utf8())
		Array(items) => {
			var $out = out.append('[')
			for item in items {
				if $out.last() != Ok('[') {
					$out = $out.append(',')
				}
				$out = write($out, item)
			}
			$out.append(']')
		}
		Object(fields) => {
			var $out = out.append('{')
			for (key, field) in fields {
				if $out.last() != Ok('{') {
					$out = $out.append(',')
				}
				$out = write($out.concat(Json.to_str(key).to_utf8()).append(':'), field)
			}
			$out.append('}')
		}
	}

round_trip : Str -> Str
round_trip = |text|
	match JsonValue.parse(text) {
		Ok(value) => value.to_str()
		Err(InvalidJson(problem)) => "error: ${problem}"
	}

expect round_trip(" { \"a\" : [1, -2.5e+3, true, false, null, \"x\"], \"b\": {} , \"c\":[]} ") == "{\"a\":[1,-2.5e+3,true,false,null,\"x\"],\"b\":{},\"c\":[]}"
expect round_trip("\"tab\\t quote\\\" slash\\/ \\u00e9 \\ud83d\\ude00 lone \\ud800 end\"") == "\"tab\\t quote\\\" slash/ é 😀 lone \u(FFFD) end\""
expect round_trip("0") == "0"
expect round_trip("[[]]") == "[[]]"
expect round_trip("01") == "error: unexpected text after the value at byte 1"
expect round_trip("[1,]") == "error: unexpected character at byte 3"
expect round_trip("{\"a\" 1}") == "error: expected : at byte 5"
expect round_trip("\"a\nb\"") == "error: a control character inside a string at byte 2"
expect round_trip("1.") == "error: expected a digit after the decimal point at byte 2"
expect round_trip("tru") == "error: expected true at byte 0"
expect round_trip("") == "error: the text ended where a value was expected at byte 0"
expect round_trip("\"\\x\"") == "error: an unknown escape at byte 1"

expect {
	nested = Str.join_with(List.repeat("[", 128), "").concat(Str.join_with(List.repeat("]", 128), ""))
	too_deep = "[${nested}]"
	round_trip(nested) == nested and round_trip(too_deep) == "error: arrays and objects nested more than 128 deep at byte 128"
}

expect {
	doc = JsonValue.parse("{\"n\":3,\"n\":4,\"s\":\"x\",\"z\":null,\"neg\":-7}") ?? Null
	doc.get("n").map_ok(JsonValue.as_u64) == Ok(Ok(4))
		and (doc.get("s") ?? Null).as_str() == Ok("x")
		and doc.get("z") == Err(Missing)
		and doc.get("nope") == Err(Missing)
		and (doc.get("neg") ?? Null).as_i64() == Ok(-7)
		and (doc.get("neg") ?? Null).as_u64() == Err(WrongType)
		and (doc.get("s") ?? Null).get("x") == Err(Missing)
}

expect {
	doc : JsonValue
	doc = Object([("a", Number("1"))])
	doc.with_field("a", Null).with_field("b", String("x")).to_str() == "{\"a\":null,\"b\":\"x\"}"
}

expect {
	limit = JsonValue.typed_depth_limit
	nested = |n| Str.repeat("[", n).concat("0").concat(Str.repeat("]", n)).to_utf8()
	!JsonValue.exceeds_depth(nested(limit), limit) and JsonValue.exceeds_depth(nested(limit + 1), limit)
}

expect {
	decode : Str -> Try({ id : I64 }, [TooDeep, InvalidJson(Str)])
	decode = |source| JsonValue.parse_typed(source)
	nested = |n| "{\"id\":7,\"extra\":${Str.repeat("[", n)}0${Str.repeat("]", n)}}"
	decode(nested(511)) == Ok({ id: 7 })
		and decode(nested(512)) == Err(TooDeep)
		and decode("{}").is_err()
}
