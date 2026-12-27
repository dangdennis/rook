import UriSyntax
import Origin

## An absolute `http` or `https` URL in one normal form, so two spellings of an address
## are equal: the scheme and host are in lower case, a default port, the fragment and
## `.` segments are gone, and unsafe bytes are percent-encoded.
##
## Literals are checked at compile time; use `parse` for run-time text. User information
## (`https://user@host`) is refused. Compare where a URL goes with `url.origin()`, not
## with string prefixes.
Url :: { origin : Origin, path : Str, query : Str }.{

	from_quote : Str -> Try(Url, [BadQuotedBytes(Str)])
	from_quote = |text| Url.parse(text).map_err(|InvalidUrl| BadQuotedBytes(quote_rule))

	parse : Str -> Try(Url, [InvalidUrl])
	parse = |text| parse_absolute(text).map_err(|Invalid| InvalidUrl)

	## Resolve a link against the page's URL (or its `<base href>`), as a browser does:
	## tabs and newlines are dropped and `\` counts as `/`. Another scheme, such as
	## `javascript:`, is `NotHttp`.
	resolve : Url, Str -> Try(Url, [NotHttp, Invalid])
	resolve = |page, link| {
		cleaned = clean_link(link)
		target = cleaned.split_first("#").map_ok(|part| part.before) ?? cleaned
		if target.is_empty() {
			return Ok(page)
		}
		match scheme_of(target) {
			Ok(scheme) => {
				if scheme != "http" and scheme != "https" {
					return Err(NotHttp)
				}
				parse_absolute(slashes(target))
			}
			Err(_) => {
				fixed = slashes(target)
				if fixed.starts_with("//") {
					parse_absolute("${page.origin.scheme()}:${fixed}")
				} else if fixed.starts_with("/") {
					Ok(Url.{ origin: page.origin, path: path_of(fixed), query: query_of(fixed) })
				} else if fixed.starts_with("?") {
					Ok(Url.{ origin: page.origin, path: page.path, query: query_of(fixed) })
				} else {
					directory = match page.path.split_last("/") {
						Ok(part) => part.before.concat("/")
						Err(_) => "/"
					}
					joined = path_of(directory.concat(fixed))
					Ok(Url.{ origin: page.origin, path: joined, query: query_of(fixed) })
				}
			}
		}
	}

	origin : Url -> Origin
	origin = |url| url.origin

	host : Url -> Str
	host = |url| url.origin.host()

	path : Url -> Str
	path = |url| url.path

	## The query with its `?`, or `""`.
	query : Url -> Str
	query = |url| url.query

	to_str : Url -> Str
	to_str = |url| "${url.origin.to_str()}${url.path}${url.query}"

	is_eq : Url, Url -> Bool
	is_eq = |a, b| a.origin == b.origin and a.path == b.path and a.query == b.query

	to_inspect : Url -> Str
	to_inspect = |url| "Url(${Url.to_str(url)})"
}

quote_rule : Str
quote_rule = "a URL is absolute http:// or https://, such as https://example.com/page, with no user information"

parse_absolute : Str -> Try(Url, [Invalid])
parse_absolute = |text| {
	parts = text.split_first("://") ? |_| Invalid
	scheme = parts.before.with_ascii_lowercased()
	if scheme != "http" and scheme != "https" {
		return Err(Invalid)
	}
	rest = parts.after.split_first("#").map_ok(|part| part.before) ?? parts.after
	bytes = rest.to_utf8()
	split = bytes.find_first_index(|byte| byte == '/' or byte == '?') ?? bytes.len()
	authority = Str.from_utf8_lossy(bytes.take_first(split))
	after = Str.from_utf8_lossy(bytes.drop_first(split))
	if authority.is_empty() {
		return Err(Invalid)
	}
	origin = Origin.parse("${scheme}://${authority}") ? |_| Invalid
	Ok(Url.{ origin, path: path_of(after), query: query_of(after) })
}

path_of : Str -> Str
path_of = |target| {
	raw = target.split_first("?").map_ok(|part| part.before) ?? target
	escaped(without_dots(if (raw.starts_with("/")) raw else "/".concat(raw)))
}

query_of : Str -> Str
query_of = |target|
	match target.split_first("?") {
		Ok(part) => escaped("?".concat(part.after))
		Err(_) => ""
	}

escaped : Str -> Str
escaped = |text| UriSyntax.escape(text, needs_escape)

## Bytes that are not safe in a request line or an HTML attribute.
needs_escape : U8 -> Bool
needs_escape = |byte|
	byte <= 32 or byte >= 127 or byte == '"' or byte == '<' or byte == '>' or byte == '`'

## Remove `.` and `..` segments (RFC 3986, section 5.2.4). A `..` at the root stays
## there, and a trailing `.` or `..` keeps the `/`.
without_dots : Str -> Str
without_dots = |path| {
	segments = path.split_on("/").drop_first(1)
	last = segments.len()
	var $kept = []
	var $index = 0.U64
	for segment in segments {
		$index = $index + 1
		if segment == "." or segment == ".." {
			if segment == ".." {
				$kept = $kept.drop_last(1)
			}
			if $index == last {
				$kept = $kept.append("")
			}
		} else {
			$kept = $kept.append(segment)
		}
	}
	"/".concat(Str.join_with($kept, "/"))
}

## Browsers drop tabs and newlines anywhere, and spaces and controls at the ends.
clean_link : Str -> Str
clean_link = |link| {
	bytes = link.to_utf8().drop_if(|byte| byte == '\t' or byte == '\n' or byte == '\r')
	first = bytes.find_first_index(|byte| byte > 32) ?? bytes.len()
	last = bytes.find_last_index(|byte| byte > 32) ?? 0
	if first >= bytes.len() {
		""
	} else {
		Str.from_utf8_lossy(bytes.sublist({ start: first, len: last + 1 - first }))
	}
}

scheme_of : Str -> Try(Str, [NoScheme])
scheme_of = |link| {
	part = link.split_first(":") ? |_| NoScheme
	scheme = part.before.with_ascii_lowercased()
	if (UriSyntax.is_scheme(scheme.to_utf8())) Ok(scheme) else Err(NoScheme)
}

## Read each `\` before the query as `/`, as browsers do.
slashes : Str -> Str
slashes = |link|
	match link.split_first("?") {
		Ok(part) => part.before.replace_each("\\", "/").concat("?").concat(part.after)
		Err(_) => link.replace_each("\\", "/")
	}

test_page : Str -> Url
test_page = |text| Url.parse(text) ?? crash "Url tests: the page URL is valid"

resolved : Str, Str -> Try(Str, [NotHttp, Invalid])
resolved = |base, link| Url.resolve(test_page(base), link).map_ok(|url| url.to_str())

expect resolved("https://example.com", "/a") == Ok("https://example.com/a")
expect resolved("https://example.com", "//cdn.example.com/a") == Ok("https://cdn.example.com/a")
expect resolved("https://example.com", "a") == Ok("https://example.com/a")
expect
	resolved("https://Example.com:443/series/one/list?page=2#top", "../two/ch-1.html?x=1#p")
		== Ok("https://example.com/series/two/ch-1.html?x=1")
expect resolved("https://example.com/a/b", "  /c\n/d\t ") == Ok("https://example.com/c/d")
expect resolved("https://example.com/a/b", "?p=2") == Ok("https://example.com/a/b?p=2")
expect resolved("https://example.com/a/b#x", "#y") == Ok("https://example.com/a/b")
expect resolved("https://example.com/a/", "./c/./d/..") == Ok("https://example.com/a/c/")
expect resolved("https://example.com/a/", "\\\\cdn.example.com\\img\\1.png") == Ok("https://cdn.example.com/img/1.png")
expect resolved("https://example.com/", "HTTP://WWW.Example.com:80") == Ok("http://www.example.com/")
expect resolved("https://example.com/", "/../../x") == Ok("https://example.com/x")
expect resolved("https://example.com/", "javascript:go('/x')") == Err(NotHttp)
expect resolved("https://example.com/", "mailto:a@example.com") == Err(NotHttp)
expect resolved("https://example.com/", "https://user@evil.example/") == Err(Invalid)
expect resolved("https://example.com/", "https:///path") == Err(Invalid)

expect resolved("https://example.com/", "/a b/\"é\"?q=<x>") == Ok("https://example.com/a%20b/%22%C3%A9%22?q=%3Cx%3E")
expect resolved("https://example.com/", "1http://x") == Ok("https://example.com/1http://x")
expect resolved("https://example.com/", "Web+App:x") == Err(NotHttp)

expect Url.parse("https://example.com").map_ok(|url| url.to_str()) == Ok("https://example.com/")

expect
	Url.parse("https://Example.com:8443/a?b#c").map_ok(|url| (url.host(), url.path(), url.query(), url.origin().to_str()))
		== Ok(("example.com", "/a", "?b", "https://example.com:8443"))

expect
	[
		"/relative",
		"ftp://example.com/",
		"https://",
		"https://user@example.com/",
		"https://exa mple.com/",
		"https://example.com:99999/",
	]
		.all(|text| Url.parse(text) == Err(InvalidUrl))

expect Url.from_quote("example.com") == Err(BadQuotedBytes(quote_rule))

expect Url.parse("HTTPS://EXAMPLE.COM:443/a/./b/../c") == Url.parse("https://example.com/a/c")

expect {
	good = test_page("https://good.example/").origin()
	others = [
		"https://good.example.evil.test/",
		"https://good.example@evil.test/",
		"http://good.example/",
		"https://good.example:444/",
	]
	others.all(|text| Url.parse(text).map_ok(|url| url.origin() != good) ?? Bool.True)
}
