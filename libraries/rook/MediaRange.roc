import MediaType

## A concrete type, a family such as `image/*`, or `*/*`. Used by
## `Req.accepts` and `Middleware.require_content_type`.
MediaRange :: Str.{
	from_quote : Str -> Try(MediaRange, [BadQuotedBytes(Str)])
	from_quote = |text|
		MediaRange.parse(text).map_err(
			|InvalidMediaRange| BadQuotedBytes("a media range is type/subtype, type/* or */*, such as application/json or image/*"),
		)

	## Parse one entry of an `Accept` header, without parameters such as `;q=0.8`.
	parse : Str -> Try(MediaRange, [InvalidMediaRange])
	parse = |text| {
		lower = text.trim().with_ascii_lowercased()
		match lower.split_first("/") {
			Ok({ before, after }) if is_range(before, after) => Ok(MediaRange.(lower))
			_ => Err(InvalidMediaRange)
		}
	}

	to_str : MediaRange -> Str
	to_str = |MediaRange.(text)| text

	## How closely the range names `actual`: 3 for the same type, 2 for its family, 1
	## for `*/*` and 0 for no match.
	specificity : MediaRange, MediaType -> U8
	specificity = |MediaRange.(range), actual|
		if range == actual.to_str() {
			3
		} else if range == "*/*" {
			1
		} else if range.ends_with("/*") and actual.to_str().starts_with(range.drop_suffix("*")) {
			2
		} else {
			0
		}
}

is_range : Str, Str -> Bool
is_range = |family, subtype|
	if family == "*" {
		subtype == "*"
	} else {
		MediaType.is_name(family) and (subtype == "*" or MediaType.is_name(subtype))
	}

expect MediaRange.parse(" Text/* ").map_ok(MediaRange.to_str) == Ok("text/*")

expect
	["", "text", "*/html", "text/*+json", "a/b/c", "text/html;q=1"]
		.all(|s| MediaRange.parse(s).is_err())

expect MediaRange.specificity("text/*", "textual/x") == 0
expect MediaRange.specificity("*/*", "text/html") == 1
expect MediaRange.specificity("text/*", "text/html") == 2
expect MediaRange.specificity("text/html", "text/html") == 3
