import HttpHeaders

## The name of a cookie: a case-sensitive RFC 6265 token. Literals are checked at
## compile time; use `parse` for run-time text. `Cookie.to_header` checks the attributes
## that `__Secure-` and `__Host-` need.
CookieName :: Str.{

	from_quote : Str -> Try(CookieName, [BadQuotedBytes(Str)])
	from_quote = |text| parse(text).map_err(|InvalidCookieName(reason)| BadQuotedBytes(reason))

	parse : Str -> Try(CookieName, [InvalidCookieName(Str)])
	parse = |text|
		match problem(text) {
			Ok({}) => Ok(CookieName.(text))
			Err(reason) => Err(InvalidCookieName(reason))
		}

	to_str : CookieName -> Str
	to_str = |CookieName.(text)| text

	is_eq : CookieName, CookieName -> Bool
	is_eq = |CookieName.(a), CookieName.(b)| a == b
}

problem : Str -> Try({}, Str)
problem = |text|
	if !HttpHeaders.is_token(text) {
		Err("cookie name ${Str.inspect(text)} is not a token: use letters, digits and !#$%&'*+-.^_`|~")
	} else {
		Ok({})
	}

expect CookieName.parse("session").map_ok(|name| name.to_str()) == Ok("session")
expect CookieName.parse("!#$%&'*+-.^_`|~09AZaz").is_ok()
expect CookieName.parse("__Host-sid").is_ok()
expect CookieName.parse("__Secure-sid").is_ok()
expect CookieName.from_quote("session").is_ok()
expect CookieName.parse("sid") == CookieName.parse("sid")
expect CookieName.parse("sid") != CookieName.parse("SID")

expect CookieName.parse("").is_err()
expect CookieName.parse("a b").is_err()
expect CookieName.parse("a;b").is_err()
expect CookieName.parse("a=b").is_err()
expect CookieName.parse("a,b").is_err()
expect CookieName.parse("a:b").is_err()
expect CookieName.parse("(a)").is_err()
expect CookieName.parse("a\"b").is_err()
expect CookieName.parse("a\tb").is_err()
expect CookieName.parse("a\r\nSet-Cookie: evil=1").is_err()
expect CookieName.parse("é").is_err()
expect CookieName.parse("a\u(7F)").is_err()
expect CookieName.parse("my session") == Err(InvalidCookieName("cookie name \"my session\" is not a token: use letters, digits and !#$%&'*+-.^_`|~"))
expect CookieName.from_quote("a b") == Err(BadQuotedBytes("cookie name \"a b\" is not a token: use letters, digits and !#$%&'*+-.^_`|~"))
