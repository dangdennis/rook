import Uri

## The literal path of a route or a mount, such as `/users`. Segments are not empty, `.`
## or `..`, and have only letters, digits, `-`, `.`, `_` and `~`. For captures, use
## `RoutePattern`. Literals are checked at compile time; use `parse` for run-time text.
RoutePath :: Str.{

	from_quote : Str -> Try(RoutePath, [BadQuotedBytes(Str)])
	from_quote = |text|
		match parse(text) {
			Ok(path) => Ok(path)
			Err(InvalidRoutePath(reason)) => Err(BadQuotedBytes(reason))
		}

	parse : Str -> Try(RoutePath, [InvalidRoutePath(Str)])
	parse = |text|
		if !text.starts_with("/") {
			Err(InvalidRoutePath("A route path starts with /: ${text}"))
		} else if text == "/" {
			Ok(RoutePath.(text))
		} else if text.ends_with("/") {
			Err(InvalidRoutePath("A route path does not end with /: ${text}"))
		} else {
			segments = text.drop_prefix("/").split_on("/")
			if segments.any(|segment| segment.is_empty()) {
				Err(InvalidRoutePath("A route path has no empty segments: ${text}"))
			} else if segments.any(|segment| segment == "." or segment == "..") {
				Err(InvalidRoutePath("A route path has no . or .. segments: ${text}"))
			} else if segments.any(|segment| Uri.percent_encode(segment) != segment) {
				Err(InvalidRoutePath("A route path has only letters, digits, -, ., _ and ~ in its segments. Use RoutePattern for captures: ${text}"))
			} else {
				Ok(RoutePath.(text))
			}
		}

	to_str : RoutePath -> Str
	to_str = |RoutePath.(text)| text

	is_eq : RoutePath, RoutePath -> Bool
	is_eq = |RoutePath.(a), RoutePath.(b)| a == b

	to_inspect : RoutePath -> Str
	to_inspect = |RoutePath.(text)| Str.inspect(text)

	join : RoutePath, RoutePath -> RoutePath
	join = |RoutePath.(prefix), RoutePath.(suffix)|
		if suffix == "/" {
			RoutePath.(prefix)
		} else if prefix == "/" {
			RoutePath.(suffix)
		} else {
			RoutePath.(prefix.concat(suffix))
		}
}

expect RoutePath.parse("/").map_ok(RoutePath.to_str) == Ok("/")
expect RoutePath.parse("/api/v1.2/users_~x-y").map_ok(RoutePath.to_str) == Ok("/api/v1.2/users_~x-y")

expect
	[
		"",
		"users",
		"/users/",
		"//users",
		"/a//b",
		"/a/..",
		"/./a",
		"/users/:id",
		"/files/*",
		"/a?b",
		"/a#b",
		"/a b",
		"/{id}",
		"/caf\u(e9)",
	]
		.all(|text| RoutePath.parse(text).is_err())

expect {
	api : RoutePath
	api = "/api"
	users : RoutePath
	users = "/users"
	api.join(users).to_str() == "/api/users"
}

expect {
	api : RoutePath
	api = "/api"
	root : RoutePath
	root = "/"
	api.join(root).to_str() == "/api"
}

expect {
	users : RoutePath
	users = "/users"
	root : RoutePath
	root = "/"
	root.join(users).to_str() == "/users"
}
