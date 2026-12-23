import HttpHeaders

## A media type in lower case without parameters, such as `application/json` (RFC 6838,
## section 4.2). Literals are checked at compile time; use `parse` for run-time text and
## `from_header` for a `Content-Type` value.
MediaType :: Str.{
	from_quote : Str -> Try(MediaType, [BadQuotedBytes(Str)])
	from_quote = |text|
		if text != text.with_ascii_lowercased() {
			Err(BadQuotedBytes("write a media type in lower case: ${text}"))
		} else {
			parse(text).map_err(
				|InvalidMediaType|
					BadQuotedBytes("a media type is type/subtype, such as application/json, with no parameters: ${text}"),
			)
		}

	## Accepts any case, but no parameters or spaces.
	parse : Str -> Try(MediaType, [InvalidMediaType])
	parse = |text| {
		lower = text.with_ascii_lowercased()
		match lower.split_first("/") {
			Ok({ before, after }) if is_name(before) and is_name(after) => Ok(MediaType.(lower))
			_ => Err(InvalidMediaType)
		}
	}

	## The media type of a `Content-Type` value, ignoring its parameters.
	from_header : Str -> Try(MediaType, [InvalidMediaType])
	from_header = |value| parse(HttpHeaders.before_params(value))

	to_str : MediaType -> Str
	to_str = |MediaType.(text)| text

	is_eq : MediaType, MediaType -> Bool
	is_eq = |MediaType.(a), MediaType.(b)| a == b

	to_inspect : MediaType -> Str
	to_inspect = |MediaType.(text)| Str.inspect(text)

	## The top-level type: `application` in `application/json`.
	family : MediaType -> Str
	family = |MediaType.(text)|
		match text.split_first("/") {
			Ok({ before, .. }) => before
			Err(_) => text
		}

	## Whether the type is `application/json` or ends in `+json`.
	is_json : MediaType -> Bool
	is_json = |MediaType.(text)|
		text == "application/json" or (text.starts_with("application/") and text.ends_with("+json"))

	is_name : Str -> Bool
	is_name = |name| {
		bytes = name.to_utf8()
		match bytes {
			[first, ..] if bytes.len() <= 127 and is_alphanumeric(first) => bytes.all(is_name_byte)
			_ => False
		}
	}

	encoder_for : encoding -> (MediaType, state -> Try(state, err))
		where [encoding.encode_str : Str, state -> Try(state, err)]
	encoder_for = |_| {
		Encoding : encoding
		|MediaType.(text), state| Encoding.encode_str(text, state)
	}
}

is_name_byte : U8 -> Bool
is_name_byte = |byte|
	is_alphanumeric(byte) or List.contains(['!', '#', '$', '&', '-', '^', '_', '.', '+'], byte)

is_alphanumeric : U8 -> Bool
is_alphanumeric = |byte| (byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9')

expect MediaType.parse("Application/Problem+JSON").map_ok(MediaType.to_str) == Ok("application/problem+json")
expect MediaType.from_header("Text/HTML; charset=utf-8") == Ok("text/html")
expect MediaType.from_header(" application/json ") == Ok("application/json")
expect MediaType.from_header("multipart/form-data;boundary=x") == Ok("multipart/form-data")
expect MediaType.from_header("image/png") == Ok("image/png")

expect
	["", "; charset=utf-8", "text", "text/html, image/png", "*/*", "text/ html; charset=utf-8"]
		.all(|value| MediaType.from_header(value) == Err(InvalidMediaType))

expect
	["", "json", "text/", "/html", "text/html; charset=utf-8", "text/*", "*/*", "text/ html", "text/html/x", "-text/html"]
		.all(|text| MediaType.parse(text).is_err())

expect MediaType.parse(Str.repeat("a", 127).concat("/json")).is_ok()
expect MediaType.parse(Str.repeat("a", 128).concat("/json")).is_err()
expect MediaType.from_quote("Text/HTML") == Err(BadQuotedBytes("write a media type in lower case: Text/HTML"))

expect {
	json : MediaType
	json = "application/json"
	problem : MediaType
	problem = "application/problem+json"
	html : MediaType
	html = "text/html"
	json.is_json()
		and problem.is_json()
		and !html.is_json()
		and html.family() == "text"
		and Json.to_str({ media: json }) == "{\"media\":\"application/json\"}"
}
