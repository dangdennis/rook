import UriSyntax
import Codec

## Percent-encoding, query strings and paths, as the router reads them.
##
## ```roc
## Uri.build_query([("q", "a&b")])  # "q=a%26b"
## ```
Uri :: [].{

	## Decode `%XX` escapes and leave `+` alone. Invalid UTF-8 is an error.
	percent_decode : Str -> Try(Str, [BadPercentEncoding])
	percent_decode = |text| decode_bytes(text.to_utf8(), False)

	## Decode a query or form component, where `+` is a space.
	decode_component : Str -> Try(Str, [BadPercentEncoding])
	decode_component = |text| decode_bytes(text.to_utf8(), True)

	## Escape every byte except the RFC 3986 unreserved characters.
	percent_encode : Str -> Str
	percent_encode = |text| UriSyntax.escape(text, |byte| !is_unreserved(byte))

	## The decoded pairs of a query string in order. A component that does not decode is
	## kept as written.
	parse_query : Str -> List((Str, Str))
	parse_query = |query|
		raw_pairs(query).map(|(key, value)| (decoded_or_raw(key), decoded_or_raw(value)))

	## The first value of each key. A value that does not decode is kept as its error,
	## so a form can report it; a key that does not decode is skipped.
	first_query_values : Str -> Dict(Str, Try(Str, [BadPercentEncoding]))
	first_query_values = |query| raw_pairs(query).fold(
		Dict.empty(),
		|values, (raw_key, raw_value)| {
			key = decode_component(raw_key) ?? (return values)
			if values.contains(key) {
				values
			} else {
				values.insert(key, decode_component(raw_value))
			}
		},
	)

	build_query : List((Str, Str)) -> Str
	build_query = |pairs|
		pairs
			.map(|(key, value)| "${percent_encode(key)}=${percent_encode(value)}")
			|> Str.join_with("&")

	## Separate the path and query, dropping the fragment.
	split_target : Str -> { path : Str, query : Str }
	split_target = |target| {
		without_fragment =
			match target.split_first("#") {
				Ok({ before, .. }) => before
				Err(_) => target
			}
		match without_fragment.split_first("?") {
			Ok({ before, after }) => { path: if (before.is_empty()) "/" else before, query: after }
			Err(_) if without_fragment.is_empty() => { path: "/", query: "" }
			Err(_) => { path: without_fragment, query: "" }
		}
	}

	## The non-empty segments of a path, still percent-encoded.
	segments : Str -> List(Str)
	segments = |path| path.split_on("/").keep_if(|segment| !segment.is_empty())

	## The non-empty segments as the router decodes them, so middleware scoped to a path
	## sees what the router sees. A segment that does not decode is kept as written.
	route_segments : Str -> List(Str)
	route_segments = |path| {
		raw = segments(path)
		if (path.contains("%")) raw.map(|segment| percent_decode(segment) ?? segment) else raw
	}

	join_segments : List(Str) -> Str
	join_segments = |parts| "/${Str.join_with(parts, "/")}"

	## One leading slash, no empty segments, no trailing slash.
	normalize_path : Str -> Str
	normalize_path = |path| join_segments(segments(path))
}

is_unreserved : U8 -> Bool
is_unreserved = |byte|
	(byte >= 'a' and byte <= 'z')
		or (byte >= 'A' and byte <= 'Z')
		or (byte >= '0' and byte <= '9')
		or byte == '-'
		or byte == '.'
		or byte == '_'
		or byte == '~'

decode_bytes : List(U8), Bool -> Try(Str, [BadPercentEncoding])
decode_bytes = |bytes, plus_is_space| {
	var $out = List.with_capacity(bytes.len())
	var $index = 0
	while $index < bytes.len() {
		byte = bytes.get($index) ?? 0
		if byte == '%' {
			$out = $out.append(escaped_byte(bytes, $index + 1)?)
			$index = $index + 3
		} else {
			$out = $out.append(if (plus_is_space and byte == '+') ' ' else byte)
			$index = $index + 1
		}
	}
	Str.from_utf8($out).map_err(|_| BadPercentEncoding)
}

escaped_byte : List(U8), U64 -> Try(U8, [BadPercentEncoding])
escaped_byte = |bytes, start|
	match (bytes.get(start), bytes.get(start + 1)) {
		(Ok(high), Ok(low)) =>
			match (Codec.hex_value(high), Codec.hex_value(low)) {
				(Ok(high_value), Ok(low_value)) => Ok(high_value * 16 + low_value)
				_ => Err(BadPercentEncoding)
			}

		_ => Err(BadPercentEncoding)
	}

decoded_or_raw : Str -> Str
decoded_or_raw = |component| Uri.decode_component(component) ?? component

raw_pairs : Str -> List((Str, Str))
raw_pairs = |query|
	query
		.drop_prefix("?")
		.split_on("&")
		.keep_if(|piece| !piece.is_empty())
		.map(
			|piece|
				match piece.split_first("=") {
					Ok({ before, after }) => (before, after)
					Err(_) => (piece, "")
				},
		)

expect Uri.percent_decode("a%20b%2Fc") == Ok("a b/c")
expect Uri.percent_decode("caf%C3%A9") == Ok("café")
expect Uri.percent_decode("100%") == Err(BadPercentEncoding)
expect Uri.percent_decode("%zz") == Err(BadPercentEncoding)
expect Uri.percent_decode("%FF") == Err(BadPercentEncoding)
expect Uri.percent_decode("a+b") == Ok("a+b")
expect Uri.decode_component("a+b%2B") == Ok("a b+")
expect Uri.percent_encode("a b/c?d=é~") == "a%20b%2Fc%3Fd%3D%C3%A9~"
expect Uri.percent_encode("") == ""
expect Uri.percent_decode(Uri.percent_encode("¿x y&z=1/2?")) == Ok("¿x y&z=1/2?")

expect Uri.percent_decode("%") == Err(BadPercentEncoding)
expect Uri.percent_decode("%4") == Err(BadPercentEncoding)
expect Uri.percent_decode("%e9") == Err(BadPercentEncoding)
expect Uri.percent_decode("%c3%a9") == Ok("é")

expect
	Uri.parse_query("q=roc+lang&page=2&tag=a&tag=b")
		== [("q", "roc lang"), ("page", "2"), ("tag", "a"), ("tag", "b")]

expect {
	values = Uri.first_query_values("a=1&a=2&b=%zz&%zz=3")
	values.get("a") == Ok(Ok("1"))
		and values.get("b") == Ok(Err(BadPercentEncoding))
		and values.len() == 2
}
expect Uri.parse_query("?flag&&x=1=2") == [("flag", ""), ("x", "1=2")]
expect Uri.parse_query("") == []
expect Uri.parse_query("bad=%zz") == [("bad", "%zz")]
expect Uri.build_query([("q", "a&b"), ("n", "1 2")]) == "q=a%26b&n=1%202"
expect Uri.parse_query(Uri.build_query([("k=", "v&w"), ("é", "+")])) == [("k=", "v&w"), ("é", "+")]

expect Uri.split_target("/a/b?x=1#frag") == { path: "/a/b", query: "x=1" }
expect Uri.split_target("/a/b") == { path: "/a/b", query: "" }
expect Uri.split_target("?x=1") == { path: "/", query: "x=1" }
expect Uri.split_target("") == { path: "/", query: "" }
expect Uri.segments("/users//42/") == ["users", "42"]
expect Uri.segments("/") == []
expect Uri.join_segments([]) == "/"
expect Uri.normalize_path("//a/b/") == "/a/b"

expect Uri.route_segments("//%61dmin//users/") == ["admin", "users"]
expect Uri.route_segments("/a%2Fb/c") == ["a/b", "c"]
expect Uri.route_segments("/100%/x") == ["100%", "x"]
