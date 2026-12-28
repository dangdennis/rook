import HttpHeaders
import JsonValue
import http.Header
import http.Response
import Cookie
import Duration
import HeaderName
import LocalUrl
import Status

## An HTTP response:
##
## ```roc
## Res.json({ id: 7, name: "Ann" })
## Res.html(page).with_status(201).add_header("Location", "/users/7")
## Res.redirect("/login")                 # 303 See Other
## Res.too_many_requests(Duration.seconds(30))   # 429, Retry-After: 30
## ```
##
## Literal statuses and header names are checked at compile time. `App.error_response`
## turns common error tags into responses.
Res :: {
	status : Status,
	headers : List(Header),
	body : List(U8),
	route : [Unrouted, Routed(Str)],
}.{
	to_inspect : Res -> Str
	to_inspect = |_| "Res(<redacted>)"

	new : Status -> Res
	new = |code| { status: code, headers: [], body: [], route: Unrouted }

	text : Str -> Res
	text = |content| bytes("text/plain; charset=utf-8", content.to_utf8())

	html : Str -> Res
	html = |content| bytes("text/html; charset=utf-8", content.to_utf8())

	## Encode a JSON response. Values JSON cannot hold, such as NaN, give a 500.
	json : _ -> Res
	json = |value|
		match Json.to_str_try(value) {
			Ok(encoded) => bytes("application/json", encoded.to_utf8())
			Err(_) => text("the response could not be encoded as JSON").with_status(500)
		}

	## A validation failure as plain text, or as JSON with a list of `{ field, message
	## }`.
	field_errors : Status, List((Str, Str)), [Json, Text] -> Res
	field_errors = |code, fields, format| {
		labelled = fields.map(|(name, message)| if (name.is_empty()) message else "${name} ${message}")
		summary = Str.join_with(labelled, "; ")
		entries = fields.map(|(field, message)| { field, message })
		response = match format {
			Json => json({ error: summary, errors: entries })
			Text => text(summary)
		}
		response.with_status(code).no_store()
	}

	bytes : Str, List(U8) -> Res
	bytes = |content_type, content| {
		status: 200,
		headers: [{ name: "Content-Type", value: header_safe(content_type) }],
		body: content,
		route: Unrouted,
	}

	no_content : () -> Res
	no_content = || new(204)

	## 201 with a `Location`: `Res.created(show.url(id)?)`.
	created : LocalUrl -> Res
	created = |location| new(201).add_header("Location", location.to_str())

	## 303 See Other, for use after a form POST. A `LocalUrl` stays on this site; read
	## one from the request with `LocalUrl.parse(req.query("next") ?? "/") ?? "/"`.
	redirect : LocalUrl -> Res
	redirect = |location| new(303).add_header("Location", location.to_str())

	## 303 See Other to another site, such as an OAuth provider. Never give it a URL
	## from the request: that is an open redirect.
	redirect_external : Str -> Res
	redirect_external = |location| new(303).add_header("Location", location)

	## 307: repeat the same method at another URL.
	redirect_temporary : LocalUrl -> Res
	redirect_temporary = |location| new(307).add_header("Location", location.to_str())

	## 308: repeat the same method there from now on.
	redirect_permanent : LocalUrl -> Res
	redirect_permanent = |location| new(308).add_header("Location", location.to_str())

	bad_request : Str -> Res
	bad_request = |message| text(message).with_status(400)

	unauthorized : Str -> Res
	unauthorized = |challenge|
		text("unauthorized").with_status(401).add_header("WWW-Authenticate", challenge)

	forbidden : () -> Res
	forbidden = || text("forbidden").with_status(403)

	not_found : () -> Res
	not_found = || text("not found").with_status(404)

	method_not_allowed : List(Str) -> Res
	method_not_allowed = |allowed|
		text("method not allowed")
			.with_status(405)
			.add_header("Allow", Str.join_with(allowed, ", "))

	conflict : Str -> Res
	conflict = |message| text(message).with_status(409)

	too_large : () -> Res
	too_large = || text("request body too large").with_status(413)

	unprocessable : Str -> Res
	unprocessable = |message| text(message).with_status(422)

	too_many_requests : Duration -> Res
	too_many_requests = |wait| text("too many requests").with_status(429).retry_after(wait)

	server_error : () -> Res
	server_error = || text("internal server error").with_status(500)

	unavailable : () -> Res
	unavailable = || text("service unavailable").with_status(503)

	with_status : Res, Status -> Res
	with_status = |res, code| { ..res, status: code }

	## Add a header, keeping any of the same name. Control characters are removed from
	## the value, so request text cannot inject another header.
	add_header : Res, HeaderName, Str -> Res
	add_header = |res, name, value| if (protected_cache(res, name.to_str())) res else append_header(res, name.to_str(), value)

	## Replace every header with this name.
	set_header : Res, HeaderName, Str -> Res
	set_header = |res, name, value| if protected_cache(res, name.to_str()) {
		res
	} else {
		{ ..res, headers: HttpHeaders.replace(res.headers, name.to_str(), header_safe(value)) }
	}

	remove_header : Res, Str -> Res
	remove_header = |res, name| if protected_cache(res, name) {
		res
	} else {
		{ ..res, headers: HttpHeaders.remove(res.headers, name) }
	}

	## Set the header only if the response does not have it.
	default_header : Res, HeaderName, Str -> Res
	default_header = |res, name, value| { ..res, headers: add_default(res.headers, name, value) }

	## Set each header that the response does not have, skipping empty values.
	default_headers : Res, List((HeaderName, Str)) -> Res
	default_headers = |res, pairs| {
		var $fields = res.headers
		for (name, value) in pairs {
			if !value.is_empty() {
				$fields = add_default($fields, name, value)
			}
		}
		{ ..res, headers: $fields }
	}

	## Add a request header name to `Vary`, merging it with the fields already there.
	add_vary : Res, Str -> Res
	add_vary = |res, field| {
		name = field.trim()
		existing = res.header_all("Vary")
		if name.is_empty() {
			res
		} else if existing.is_empty() {
			res.add_header("Vary", name)
		} else {
			combined = Str.join_with(existing, ", ")
			present = combined.split_on(",").any(
				|item| {
					listed = item.trim()
					listed == "*" or listed.caseless_ascii_equals(name)
				},
			)
			if (present) res else res.set_header("Vary", "${combined}, ${name}")
		}
	}

	with_body : Res, List(U8) -> Res
	with_body = |res, content| { ..res, body: content }

	with_text : Res, Str -> Res
	with_text = |res, content| { ..res, body: content.to_utf8() }

	with_content_type : Res, Str -> Res
	with_content_type = |res, content_type| set_header(res, "Content-Type", content_type)

	## Add a cookie, after the checks of `Cookie.to_header`. This is the only way to set
	## one. It forces `Cache-Control: no-store`, even if a later layer asks for caching.
	##
	## ```roc
	## logout! = |_req, _ctx| Res.redirect("/").with_cookie(Cookie.delete("user_id"))
	## ```
	with_cookie : Res, Cookie -> Try(Res, [InvalidCookie(Str)])
	with_cookie = |res, cookie| {
		set_cookie = Cookie.to_header(cookie)?
		Ok(append_header(res.no_store(), "Set-Cookie", set_cookie))
	}

	no_store : Res -> Res
	no_store = |res| set_header(res, "Cache-Control", "no-store")

	## Let any cache keep the response for `time`.
	cache_for : Res, Duration -> Res
	cache_for = |res, time| {
		seconds = time.to_seconds()
		kept = if (seconds > 0) seconds else 0
		set_header(res, "Cache-Control", "public, max-age=${kept.to_str()}")
	}

	## Cache for a year without revalidation, for a file whose URL changes with its
	## content.
	immutable : Res -> Res
	immutable = |res| set_header(res, "Cache-Control", "public, max-age=31536000, immutable")

	## Ask the client to wait, in whole seconds rounded up and at least 1.
	retry_after : Res, Duration -> Res
	retry_after = |res, wait| {
		seconds = wait.to_seconds_rounded_up()
		set_header(res, "Retry-After", (if (seconds > 1) seconds else 1).to_str())
	}

	status : Res -> Status
	status = |res| res.status

	headers : Res -> List(Header)
	headers = |res| res.headers

	header : Res, Str -> Try(Str, [Missing])
	header = |res, name| HttpHeaders.first(res.headers, name)

	header_all : Res, Str -> List(Str)
	header_all = |res, name| HttpHeaders.all(res.headers, name)

	body : Res -> List(U8)
	body = |res| res.body

	## The pattern of the route that answered, or `Missing` if no route did.
	route : Res -> Try(Str, [Missing])
	route = |res|
		match res.route {
			Routed(pattern) => Ok(pattern)
			Unrouted => Err(Missing)
		}

	with_route : Res, Str -> Res
	with_route = |res, pattern| { ..res, route: Routed(pattern) }

	## The body as text, with invalid UTF-8 replaced.
	body_text : Res -> Str
	body_text = |res| Str.from_utf8_lossy(res.body)

	body_json : Res -> Try(_, [InvalidJson(Str)])
	body_json = |res| match JsonValue.parse_typed(body_text(res)) {
		Ok(value) => Ok(value)
		Err(TooDeep) => Err(InvalidJson("arrays and objects nested more than ${JsonValue.typed_depth_limit.to_str()} deep"))
		Err(InvalidJson(detail)) => Err(InvalidJson(detail))
	}

	is_success : Res -> Bool
	is_success = |res| res.status.to_u16() >= 200 and res.status.to_u16() < 300

	is_redirect : Res -> Bool
	is_redirect = |res| res.status.to_u16() >= 300 and res.status.to_u16() < 400

	## Every way into a `Res` has already removed control characters from headers.
	to_response : Res -> Response
	to_response = |res|
		Response.from_status(res.status.to_u16()).with_headers(res.headers).with_body(res.body)

	## Control characters are removed, but imported header names and cookie attributes
	## are not checked. A status outside 100 to 599 is `InvalidStatus`.
	from_response : Response -> Try(Res, [InvalidStatus])
	from_response = |response| {
		code = Status.from_u16(response.status())?
		fields = response.headers().map(
			|field| { name: header_safe(field.name), value: header_safe(field.value) },
		)
		safe = if HttpHeaders.first(fields, "Set-Cookie").is_ok() {
			HttpHeaders.replace(fields, "Cache-Control", "no-store")
		} else {
			fields
		}
		Ok({ status: code, headers: safe, body: response.body(), route: Unrouted })
	}

	## The standard reason phrase of a status, or the name of its class.
	reason : Status -> Str
	reason = |status_code|
		match status_code.to_u16() {
			100 => "Continue"
			101 => "Switching Protocols"
			200 => "OK"
			201 => "Created"
			202 => "Accepted"
			204 => "No Content"
			206 => "Partial Content"
			301 => "Moved Permanently"
			302 => "Found"
			303 => "See Other"
			304 => "Not Modified"
			307 => "Temporary Redirect"
			308 => "Permanent Redirect"
			400 => "Bad Request"
			401 => "Unauthorized"
			403 => "Forbidden"
			404 => "Not Found"
			405 => "Method Not Allowed"
			406 => "Not Acceptable"
			408 => "Request Timeout"
			409 => "Conflict"
			410 => "Gone"
			411 => "Length Required"
			412 => "Precondition Failed"
			413 => "Content Too Large"
			415 => "Unsupported Media Type"
			422 => "Unprocessable Content"
			428 => "Precondition Required"
			429 => "Too Many Requests"
			500 => "Internal Server Error"
			501 => "Not Implemented"
			502 => "Bad Gateway"
			503 => "Service Unavailable"
			504 => "Gateway Timeout"
			code if code < 200 => "Informational"
			code if code < 300 => "Success"
			code if code < 400 => "Redirection"
			code if code < 500 => "Client Error"
			_ => "Server Error"
		}
}

# Cookies install no-store. It must stay until the last Set-Cookie is removed.
protected_cache : Res, Str -> Bool
protected_cache = |res, name| name.caseless_ascii_equals("Cache-Control") and res.header("Set-Cookie").is_ok()

append_header : Res, Str, Str -> Res
append_header = |res, key, value|
	{ ..res, headers: res.headers.append({ name: key, value: header_safe(value) }) }

add_default : List(Header), HeaderName, Str -> List(Header)
add_default = |fields, name, value| {
	key = name.to_str()
	if fields.any(|field| field.name.caseless_ascii_equals(key)) {
		fields
	} else {
		fields.append({ name: key, value: header_safe(value) })
	}
}

## Drop control characters except tab, so a value cannot start another header.
header_safe : Str -> Str
header_safe = |text|
	if text.to_utf8().any(is_control) {
		Str.from_utf8_lossy(text.to_utf8().drop_if(is_control))
	} else {
		text
	}

is_control : U8 -> Bool
is_control = |byte| (byte < 0x20 and byte != '\t') or byte == 0x7F

expect Str.inspect({ value: Res.text("fixture").set_header("Location", "/private") }) == "{ value: Res(<redacted>) }"

expect Res.text("hi").status() == 200
expect Res.bytes("text/plain\r\nSet-Cookie: x=1", []).to_response().headers() == [{ name: "Content-Type", value: "text/plainSet-Cookie: x=1" }]
expect Res.from_response(Response.from_status(200).with_headers([{ name: "X-A\n", value: "b\r\nX-Evil: 1" }])).map_ok(|res| res.to_response().headers()) == Ok([{ name: "X-A", value: "bX-Evil: 1" }])
expect Res.from_response(Response.from_status(99)).is_err()
expect Res.from_response(Response.from_status(600)).is_err()
expect Res.text("hi").header("content-type") == Ok("text/plain; charset=utf-8")
expect Res.text("hi").body_text() == "hi"
expect Res.html("<p>x</p>").header("Content-Type") == Ok("text/html; charset=utf-8")
expect Res.json({ id: 7.U64, name: "Ann" }).body_text() == "{\"id\":7,\"name\":\"Ann\"}"
expect Res.json({ id: 7.U64 }).header("Content-Type") == Ok("application/json")
expect Res.json([1.I64, 2]).body_text() == "[1,2]"
expect Res.json(F64.nan).status() == 500
expect Res.redirect("/login").status() == 303
expect Res.redirect("/login").header("Location") == Ok("/login")
expect Res.created("/users/7").status() == 201
expect Res.no_content().status() == 204 and Res.no_content().body() == []
expect Res.method_not_allowed(["GET", "POST"]).header("Allow") == Ok("GET, POST")
expect Res.unauthorized("Bearer").header("WWW-Authenticate") == Ok("Bearer")
expect Res.too_many_requests(Duration.seconds(30)).header("Retry-After") == Ok("30")
expect Res.too_many_requests(Duration.seconds(30)).status() == 429

expect Res.too_many_requests(Duration.millis(1_001)).header("Retry-After") == Ok("2")
expect Res.too_many_requests(Duration.millis(29_999)).header("Retry-After") == Ok("30")
expect Res.too_many_requests(Duration.minutes(15)).header("Retry-After") == Ok("900")

expect
	[
		Duration.zero,
		Duration.millis(1),
		Duration.millis(999),
		Duration.millis(1_000),
		Duration.seconds(-5),
	]
		.all(|wait| Res.too_many_requests(wait).header("Retry-After") == Ok("1"))

expect Res.too_many_requests(Duration.millis(9_223_372_036_854_775_807)).header("Retry-After") == Ok("9223372036854776")

expect Res.unavailable().retry_after(Duration.millis(2_500)).header("Retry-After") == Ok("3")
expect Res.html("<p>slow down</p>").with_status(429).retry_after(Duration.seconds(-1)).header_all("Retry-After") == ["1"]
expect Res.too_many_requests(Duration.seconds(5)).retry_after(Duration.seconds(9)).header_all("Retry-After") == ["9"]
expect Res.not_found().status() == 404 and Res.forbidden().status() == 403
expect Res.server_error().status() == 500

expect {
	res = Res.text("x").add_header("X-A", "1").add_header("x-a", "2").with_status(418)
	res.status() == 418 and res.header_all("X-A") == ["1", "2"]
}

expect Res.text("x").set_header("content-type", "text/csv").header_all("Content-Type") == ["text/csv"]
expect Res.text("x").remove_header("Content-Type").headers() == []
expect Res.text("x").default_header("Content-Type", "a/b").header("Content-Type") == Ok("text/plain; charset=utf-8")
expect Res.new(200).default_header("Content-Type", "a/b").header("Content-Type") == Ok("a/b")
expect Res.text("x").add_vary("Cookie").header_all("Vary") == ["Cookie"]
expect Res.text("x").add_vary("Cookie").add_vary("Cookie").header_all("Vary") == ["Cookie"]
expect Res.text("x").add_header("Vary", "origin").add_vary("Origin").header_all("Vary") == ["origin"]
expect Res.text("x").add_header("Vary", "*").add_vary("Origin").header_all("Vary") == ["*"]
expect Res.text("x").add_header("Vary", "A").add_header("Vary", "B").add_vary("Origin").header_all("Vary") == ["A, B, Origin"]
expect Res.text("x").add_header("Vary", "Accept, Cookie").add_vary("cookie").header_all("Vary") == ["Accept, Cookie"]
expect Res.text("x").add_vary(" ").headers() == Res.text("x").headers()

expect {
	res = Res.text("ok")
	match res.with_cookie(Cookie.new("a", "1")) {
		Ok(with_a) =>
			match with_a.with_cookie(Cookie.new("b", "2").allow_http()) {
				Ok(with_both) => with_both.header_all("Set-Cookie") == ["a=1; Path=/; Secure; HttpOnly; SameSite=Lax", "b=2; Path=/; HttpOnly; SameSite=Lax"] and with_both.body_text() == "ok"
				Err(_) => Bool.False
			}

		Err(_) => Bool.False
	}
}

expect Res.text("x").with_cookie(Cookie.new("__Host-sid", "x").with_path("/app")).is_err()
expect Res.text("x").with_cookie(Cookie.new("sid", "1; Domain=evil.example")).is_err()
expect Res.text("x").cache_for(Duration.minutes(1)).header("Cache-Control") == Ok("public, max-age=60")
expect Res.text("x").cache_for(Duration.days(1)).header("Cache-Control") == Ok("public, max-age=86400")

expect Res.text("x").cache_for(Duration.millis(1_999)).header("Cache-Control") == Ok("public, max-age=1")

expect
	[Duration.zero, Duration.millis(999), Duration.seconds(-5)]
		.all(|time| Res.text("x").cache_for(time).header("Cache-Control") == Ok("public, max-age=0"))

expect Res.text("x").cache_for(Duration.seconds(5)).cache_for(Duration.seconds(9)).header_all("Cache-Control") == ["public, max-age=9"]
expect Res.text("x").no_store().header("Cache-Control") == Ok("no-store")
expect Res.text("x").cache_for(Duration.days(1)).immutable().header_all("Cache-Control") == ["public, max-age=31536000, immutable"]
expect Res.text("x").with_text("y").body_text() == "y"
expect Res.redirect("/").is_redirect() and !Res.redirect("/").is_success()
expect Res.created("/").is_success()

expect {
	decoded : Try({ ok : Bool }, _)
	decoded = Res.json({ ok: Bool.True }).body_json()
	decoded == Ok({ ok: Bool.True })
}

expect {
	res = Res.json({ a: 1.U8 }).with_status(201)
	back = Res.from_response(res.to_response())?
	back.status() == 201 and back.body_text() == "{\"a\":1}" and back.header("Content-Type") == Ok("application/json")
}

expect Res.text("x").route() == Err(Missing)
expect Res.text("x").with_route("/a/:b").route() == Ok("/a/:b")
expect Res.reason(404) == "Not Found"
expect Res.reason(299) == "Success" and Res.reason(103) == "Informational"
expect Res.reason(399) == "Redirection"
expect Res.reason(499) == "Client Error" and Res.reason(599) == "Server Error"
expect Res.new(599).status() == 599 and Res.new(100).status() == 100

expect {
	from_upstream = |code| Status.from_u16(code).map_ok(|status_code| Res.new(status_code).status())
	from_upstream(502) == Ok(502) and from_upstream(4040) == Err(InvalidStatus)
}

expect Res.redirect_external("https://files.example/a\r\nSet-Cookie: admin=1").header_all("Location") == ["https://files.example/aSet-Cookie: admin=1"]
expect Res.redirect_external("https://files.example/a").status() == 303
expect Res.redirect_temporary("/a").status() == 307
expect Res.redirect_permanent("/a").header("Location") == Ok("/a")

expect {
	location = |target| Res.redirect(LocalUrl.parse(target) ?? "/home").header("Location")
	local = ["/", "/todos?page=2#top", "/a//b", "/caf%C3%A9", "/.//x", "/é"]
	offsite = ["//evil.example", "///evil.example", "/\\evil.example", "/a\\b", "\\\\evil.example", "https://evil.example", "https:evil.example", "HTTP://evil.example", "javascript:alert(1)", "java\nscript:alert(1)", "/\t/evil.example", "/\n/evil.example", " /evil", "/ /x", "evil.example", "", "/\r\nSet-Cookie: a=1", "/\u(0)"]
	local.all(|target| location(target) == Ok(target))
		and offsite.all(|target| location(target) == Ok("/home"))
}

expect Res.text("x").set_header("X-A", "a\nb\u(0)c\td").header("X-A") == Ok("abc\td")
expect Res.text("x").default_headers([("Content-Type", "a/b"), ("X-A", "1"), ("X-B", "")]).headers().map(|h| h.name) == ["Content-Type", "X-A"]

expect {
	named = |text| HeaderName.parse(text).map_ok(|name| Res.text("x").add_header(name, "1").header(text))
	named("X-Trace") == Ok(Ok("1")) and named("X-A\r\nEvil").is_err() and named("Set-Cookie").is_err()
}

expect {
	res = Res.text("ok").with_route("/a").with_status(201).default_header("X-A", "").default_headers([("x-a", "ignored"), ("X-B", "one"), ("x-b", "two")])
	res.header_all("X-A") == [""] and res.header_all("x-b") == ["one"] and res.body_text() == "ok" and res.status() == 201 and res.route() == Ok("/a")
}

expect {
	match Res.text("private").immutable().with_cookie(Cookie.new("sid", "test")) {
		Err(_) => Bool.False
		Ok(res) => {
			later = res.remove_header("cache-control").add_header("Cache-Control", "public").cache_for(Duration.days(1)).immutable()
			later.header_all("cache-control") == ["no-store"] and later.remove_header("set-cookie").cache_for(Duration.seconds(5)).header_all("Cache-Control") == ["public, max-age=5"]
		}
	}
}

expect {
	raw = Response.from_status(200).with_headers([{ name: "cache-control", value: "public" }, { name: "SeT-Cookie", value: "sid=x" }, { name: "Cache-Control", value: "immutable" }])
	match Res.from_response(raw) {
		Err(_) => Bool.False
		Ok(res) => res.header_all("Cache-Control") == ["no-store"] and res.header("Set-Cookie") == Ok("sid=x")
	}
}
