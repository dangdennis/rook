import RoutePath

## A URL on this site, such as `/login` or `/todos?page=2`, so a redirect cannot send a
## user elsewhere. It refuses what browsers read as another origin: `//evil.example`,
## `/\evil.example`, and tabs or newlines, which they drop.
##
## Literals are checked at compile time. For a URL from the request, choose a fallback:
##
## ```roc
## next = LocalUrl.parse(req.query("next") ?? "/") ?? "/"
## Res.redirect(next)
## ```
LocalUrl :: Str.{
	from_quote : Str -> Try(LocalUrl, [BadQuotedBytes(Str)])
	from_quote = |text|
		parse(text).map_err(
			|NotLocal|
				BadQuotedBytes("a local URL starts with one /, and has no \\, spaces or control characters: ${text}"),
		)

	parse : Str -> Try(LocalUrl, [NotLocal])
	parse = |text|
		if is_local(text) {
			Ok(LocalUrl.(text))
		} else {
			Err(NotLocal)
		}

	from_path : RoutePath -> LocalUrl
	from_path = |path| LocalUrl.(path.to_str())

	to_str : LocalUrl -> Str
	to_str = |LocalUrl.(text)| text

	is_eq : LocalUrl, LocalUrl -> Bool
	is_eq = |LocalUrl.(a), LocalUrl.(b)| a == b

	to_inspect : LocalUrl -> Str
	to_inspect = |LocalUrl.(text)| Str.inspect(text)
}

is_local : Str -> Bool
is_local = |text|
	text.starts_with("/")
		and !text.starts_with("//")
		and !text.contains("\\")
		and text.to_utf8().all(|byte| byte > 0x20 and byte != 0x7F)

expect
	["/", "/login", "/todos?page=2&next=%2F%2Fx", "/#join", "/caf\u(e9)"]
		.all(|text| LocalUrl.parse(text).map_ok(LocalUrl.to_str) == Ok(text))

expect
	[
		"",
		"login",
		"//evil.example",
		"/\\evil.example",
		"/a\\b",
		"https://evil.example",
		"https:evil.example",
		"javascript:alert(1)",
		"/\t/evil.example",
		"/a b",
		"/a\r\nSet-Cookie: x=1",
		"/\u(7f)",
	]
		.all(|text| LocalUrl.parse(text) == Err(NotLocal))

expect {
	path : RoutePath
	path = "/api/v1"
	LocalUrl.from_path(path).to_str() == "/api/v1"
}

expect {
	home : LocalUrl
	home = "/#join"
	home.to_str() == "/#join"
}
