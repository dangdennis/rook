import PathSegment
import Uri

## The value of a trailing wildcard such as `/files/*`: zero or more path segments.
PathTail :: { parts : List(PathSegment) }.{

	## Split decoded text at `/`. An empty, `.` or `..` segment is `BadRequest`, so a
	## tail cannot climb out of its directory.
	parse : Str -> Try(PathTail, [BadRequest(Str)])
	parse = |text| {
		if text.is_empty() {
			return Ok(PathTail.{ parts: [] })
		}
		parts = text.split_on("/").map_try(PathSegment.parse)?
		Ok(PathTail.{ parts })
	}

	to_str : PathTail -> Str
	to_str = |tail| Str.join_with(tail.parts.map(PathSegment.to_str), "/")

	## The segments percent-encoded and joined by `/`.
	encoded : PathTail -> Str
	encoded = |tail|
		Str.join_with(tail.parts.map(|segment| Uri.percent_encode(segment.to_str())), "/")
}

expect PathTail.parse("").map_ok(PathTail.to_str) == Ok("")
expect PathTail.parse("docs/a b.txt").map_ok(PathTail.to_str) == Ok("docs/a b.txt")
expect PathTail.parse("docs/a b.txt").map_ok(PathTail.encoded) == Ok("docs/a%20b.txt")
expect ["/", "a/", "/a", "a//b", "..", "a/../b", "a/./b"].all(|text| PathTail.parse(text).is_err())
