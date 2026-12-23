import Uri

## A path prefix such as `/api`, which covers `/api` and `/api/x`, not `/apix`. `/`
## covers every path. Literals are checked at compile time; use `parse` for run-time
## text:
##
## ```roc
## exempt = Env.var_str!("CSRF_EXEMPT")?.split_on(",").map_try(PathPrefix.parse)?
## ```
##
## Empty text is refused, so a missing variable cannot cover every path.
PathPrefix :: { text : Str }.{

	from_quote : Str -> Try(PathPrefix, [BadQuotedBytes(Str)])
	from_quote = |text|
		PathPrefix.parse(text).map_err(|InvalidPathPrefix| BadQuotedBytes(quote_rule))

	parse : Str -> Try(PathPrefix, [InvalidPathPrefix])
	parse = |text|
		if !text.starts_with("/") or text.to_utf8().any(is_refused_byte) {
			Err(InvalidPathPrefix)
		} else if text != "/" and Uri.segments(text).is_empty() {
			Err(InvalidPathPrefix)
		} else {
			Ok(PathPrefix.{ text })
		}

	## Whether a still-encoded request path is this prefix or below it, as the router
	## sees it: `//admin` and `/%61dmin` are under `/admin`.
	covers : PathPrefix, Str -> Bool
	covers = |prefix, path| Uri.route_segments(path).starts_with(Uri.segments(prefix.text))

	to_str : PathPrefix -> Str
	to_str = |prefix| prefix.text

	is_eq : PathPrefix, PathPrefix -> Bool
	is_eq = |a, b| a.text == b.text

	to_inspect : PathPrefix -> Str
	to_inspect = |prefix| "PathPrefix(${prefix.text})"
}

quote_rule : Str
quote_rule = "a path prefix starts with / and has a segment (or is \"/\"), with no spaces, control characters, ? or #"

is_refused_byte : U8 -> Bool
is_refused_byte = |byte| byte <= ' ' or byte == 0x7F or byte == '?' or byte == '#'

expect {
	prefix : PathPrefix
	prefix = "/api"
	prefix.covers("/api")
		and prefix.covers("/api/hooks")
		and prefix.covers("//api/")
		and prefix.covers("/%61pi")
		and !prefix.covers("/apix")
		and !prefix.covers("/")
}

expect {
	everything : PathPrefix
	everything = "/"
	everything.covers("/") and everything.covers("/anything/at/all")
}

expect PathPrefix.parse("/admin/").map_ok(|p| p.to_str()) == Ok("/admin/")

expect
	["", "api", " /api", "/api ", "//", "///", "/a?b", "/a#b", "/a\tb", "/a\u(0)", "\n"]
		.all(|text| PathPrefix.parse(text) == Err(InvalidPathPrefix))

expect "".split_on(",").map_try(PathPrefix.parse) == Err(InvalidPathPrefix)
expect "/api,/hooks".split_on(",").map_try(PathPrefix.parse).map_ok(|list| list.map(PathPrefix.to_str)) == Ok(["/api", "/hooks"])
expect Str.inspect(PathPrefix.parse("/api")) == "Ok(PathPrefix(/api))"
