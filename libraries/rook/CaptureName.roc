## The name of a path capture or wildcard, such as `id`: ASCII letters, digits and `_`.
## Literals are checked at compile time; use `parse` for run-time text.
CaptureName :: Str.{
	from_quote : Str -> Try(CaptureName, [BadQuotedBytes(Str)])
	from_quote = |text| parse(text).map_err(|InvalidCaptureName(reason)| BadQuotedBytes(reason))

	parse : Str -> Try(CaptureName, [InvalidCaptureName(Str)])
	parse = |text|
		if !text.is_empty() and text.to_utf8().all(is_name_byte) {
			Ok(CaptureName.(text))
		} else {
			Err(InvalidCaptureName("a capture name has one or more letters, digits and _: ${Str.inspect(text)}"))
		}

	to_str : CaptureName -> Str
	to_str = |CaptureName.(text)| text

	is_eq : CaptureName, CaptureName -> Bool
	is_eq = |CaptureName.(a), CaptureName.(b)| a == b

	to_inspect : CaptureName -> Str
	to_inspect = |CaptureName.(text)| Str.inspect(text)
}

is_name_byte : U8 -> Bool
is_name_byte = |byte|
	(byte >= 'a' and byte <= 'z')
		or (byte >= 'A' and byte <= 'Z')
		or (byte >= '0' and byte <= '9')
		or byte == '_'

expect CaptureName.parse("post_id2").map_ok(CaptureName.to_str) == Ok("post_id2")
expect ["", "post-id", "a b", ":id", "*rest", "é"].all(|text| CaptureName.parse(text).is_err())
