## A short name for a URL or a key: 1 to 64 bytes of `a`-`z`, `0`-`9` and `-`. Always
## one path segment. Literals are checked at compile time; use `parse` for run-time
## text.
Slug :: Str.{

	## What a slug is, for error messages.
	rule : Str
	rule = "a slug: 1 to 64 bytes of a-z, 0-9 and -"

	from_quote : Str -> Try(Slug, [BadQuotedBytes(Str)])
	from_quote = |text| parse(text).map_err(|InvalidSlug| BadQuotedBytes(Slug.rule))

	parse : Str -> Try(Slug, [InvalidSlug])
	parse = |text| if (is_slug(text)) Ok(Slug.(text)) else Err(InvalidSlug)

	to_str : Slug -> Str
	to_str = |Slug.(text)| text

	is_eq : Slug, Slug -> Bool
	is_eq = |Slug.(a), Slug.(b)| a == b

	json_schema : { type : Str, pattern : Str }
	json_schema = { type: "string", pattern: "^[a-z0-9-]{1,64}$" }

	## Lets a slug be a field of a named capture's record, as in `params({ id:
	## Route.slug })`.
	parser_for : encoding -> (state -> Try({ value : Slug, rest : state }, [BadRequest(Str)]))
		where [
			encoding.parse_str : encoding, state -> Try({ value : Str, rest : state }, [BadRequest(Str)]),
		]
	parser_for = |encoding| |state| {
		read = encoding.parse_str(state)?
		slug = parse(read.value) ? |InvalidSlug| BadRequest("Expected ${Slug.rule}")
		Ok({ value: slug, rest: read.rest })
	}

	encoder_for : encoding -> (Slug, state -> Try(state, err))
		where [encoding.encode_str : Str, state -> Try(state, err)]
	encoder_for = |_| {
		Encoding : encoding
		|Slug.(text), state| Encoding.encode_str(text, state)
	}
}

is_slug : Str -> Bool
is_slug = |text| {
	length = text.count_utf8_bytes()
	length >= 1 and length <= 64 and text.to_utf8().all(is_slug_byte)
}

is_slug_byte : U8 -> Bool
is_slug_byte = |byte| (byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9') or byte == '-'

expect Slug.parse("order-1").map_ok(Slug.to_str) == Ok("order-1")
expect ["a", Str.repeat("a", 64), "0-9-z"].all(|text| Slug.parse(text).is_ok())
expect ["", Str.repeat("a", 65)].all(|text| Slug.parse(text) == Err(InvalidSlug))

expect
	["Order-1", "order_1", "order 1", "order.1", "a/b", "..", "é", "order-1\n"]
		.all(|text| Slug.parse(text) == Err(InvalidSlug))

expect Slug.parse("order-1") == Ok("order-1") and Slug.parse("order-1") != Ok("order-2")
expect Slug.from_quote("Bad Name") == Err(BadQuotedBytes(Slug.rule))
expect Json.to_str(Slug.json_schema) == "{\"pattern\":\"^[a-z0-9-]{1,64}$\",\"type\":\"string\"}"
