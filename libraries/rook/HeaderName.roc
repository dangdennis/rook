import HttpHeaders

## The name of a response header: an RFC 9110 token, equal without regard to case.
## Literals are checked at compile time; use `parse` for run-time text. `Set-Cookie` is
## refused, because `Res.with_cookie` must check it.
HeaderName :: Str.{

	from_quote : Str -> Try(HeaderName, [BadQuotedBytes(Str)])
	from_quote = |text| parse(text).map_err(|InvalidHeaderName(reason)| BadQuotedBytes(reason))

	parse : Str -> Try(HeaderName, [InvalidHeaderName(Str)])
	parse = |text|
		match problem(text) {
			Ok({}) => Ok(HeaderName.(text))
			Err(reason) => Err(InvalidHeaderName(reason))
		}

	to_str : HeaderName -> Str
	to_str = |HeaderName.(text)| text

	is_eq : HeaderName, HeaderName -> Bool
	is_eq = |HeaderName.(a), HeaderName.(b)| a.caseless_ascii_equals(b)
}

problem : Str -> Try({}, Str)
problem = |text|
	if !HttpHeaders.is_token(text) {
		Err("a header name is a token: ASCII letters, digits and !#$%&'*+-.^_`|~, with no spaces")
	} else if text.caseless_ascii_equals("Set-Cookie") {
		Err("send a cookie with Res.with_cookie, which checks it")
	} else {
		Ok({})
	}

expect HeaderName.parse("X-Request-Id").map_ok(|name| name.to_str()) == Ok("X-Request-Id")
expect HeaderName.parse("!#$%&'*+-.^_`|~09AZaz").is_ok()
expect HeaderName.from_quote("Content-Type").is_ok()
expect HeaderName.parse("Content-Type") == HeaderName.parse("content-type")
expect HeaderName.parse("").is_err()
expect HeaderName.parse("text/css").is_err()
expect HeaderName.parse("X A").is_err()
expect HeaderName.parse("X-A\r\nEvil").is_err()
expect HeaderName.parse("X-A:").is_err()
expect HeaderName.parse("Résumé").is_err()
expect HeaderName.parse("Set-Cookie").is_err()
expect HeaderName.from_quote("set-cookie").is_err()
