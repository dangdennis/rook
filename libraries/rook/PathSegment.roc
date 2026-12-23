import Slug

## The decoded text of one path segment. It is never empty, `.` or `..`, because
## browsers drop or resolve those. Literals are checked at compile time; use `parse` for
## run-time text.
PathSegment :: { value : Str }.{
	from_quote : Str -> Try(PathSegment, [BadQuotedBytes(Str)])
	from_quote = |value| parse(value).map_err(|BadRequest(reason)| BadQuotedBytes(reason))

	## The error is `BadRequest`, because a router reads segments from request paths.
	parse : Str -> Try(PathSegment, [BadRequest(Str)])
	parse = |value|
		if value.is_empty() or value == "." or value == ".." {
			Err(BadRequest("Expected a non-empty path segment other than . or .."))
		} else {
			Ok(PathSegment.{ value })
		}

	from_slug : Slug -> PathSegment
	from_slug = |slug| PathSegment.{ value: slug.to_str() }

	from_u64 : U64 -> PathSegment
	from_u64 = |n| PathSegment.{ value: n.to_str() }

	from_i64 : I64 -> PathSegment
	from_i64 = |n| PathSegment.{ value: n.to_str() }

	to_str : PathSegment -> Str
	to_str = |segment| segment.value

	is_eq : PathSegment, PathSegment -> Bool
	is_eq = |a, b| a.value == b.value

	## Lets a segment be a field of a named capture's record, as in `params({ name:
	## Route.text })`.
	parser_for : encoding -> (state -> Try({ value : PathSegment, rest : state }, [BadRequest(Str)]))
		where [
			encoding.parse_str : encoding, state -> Try({ value : Str, rest : state }, [BadRequest(Str)]),
		]
	parser_for = |encoding| |state| {
		read = encoding.parse_str(state)?
		Ok({ value: parse(read.value)?, rest: read.rest })
	}

	encoder_for : encoding -> (PathSegment, state -> Try(state, err))
		where [encoding.encode_str : Str, state -> Try(state, err)]
	encoder_for = |_| {
		Encoding : encoding
		|segment, state| Encoding.encode_str(segment.value, state)
	}
}

expect {
	books : PathSegment
	books = "books"
	books.to_str() == "books" and PathSegment.parse("books") == Ok(books) and books != "pages"
}

expect PathSegment.parse("") == Err(BadRequest("Expected a non-empty path segment other than . or .."))
expect PathSegment.parse(".").is_err() and PathSegment.parse("..").is_err()
expect PathSegment.parse("...").is_ok()
expect PathSegment.from_quote("..") == Err(BadQuotedBytes("Expected a non-empty path segment other than . or .."))
expect PathSegment.from_u64(16).to_str() == "16" and PathSegment.from_i64(-16).to_str() == "-16"
expect PathSegment.from_i64(I64.lowest).to_str() == "-9223372036854775808"
expect PathSegment.from_slug(Slug.parse("order-1") ?? "a").to_str() == "order-1"
