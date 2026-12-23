import HttpHeaders
import http.Header
import http.Method
import http.Request
import ClientAddress
import CookieName
import Instant
import JsonValue
import MediaRange
import MediaType
import Pairs
import Uri

## An HTTP request with a buffered body. Use `?` to turn `BadRequest` errors into 400
## responses.
##
## ```roc
## req = Req.post("/users").with_json({ name: "Ann" })
## user : { name : Str }
## user = req.json()?
## ```
Req :: {
	method : Method,
	path : Str,
	query : Str,
	headers : List(Header),
	body : List(U8),
	params : List((Str, Str)),
	pattern : [Unrouted, Routed(Str)],
	request_id : Try(Str, [Missing]),
	nonce : List(U8),
	time : Try(Instant, [NoClock]),
	client : Try(ClientAddress, [Missing]),
}.{
	to_inspect : Req -> Str
	to_inspect = |_| "Req(<redacted>)"

	new : Method, Str -> Req
	new = |verb, resource| {
		parts = Uri.split_target(resource)
		{
			method: verb,
			path: parts.path,
			query: parts.query,
			headers: [],
			body: [],
			params: [],
			pattern: Unrouted,
			request_id: Err(Missing),
			nonce: [],
			time: Err(NoClock),
			client: Err(Missing),
		}
	}

	## Adapt a buffered roc-lang/http request for local dispatch. An absolute URI is
	## routed on its path and query, and the timeout has no effect.
	from_request : Request -> Req
	from_request = |request| {
		req = new(request.method(), request.uri())
		routing_path = match req.path.split_first("://") {
			Ok({ before, after }) if is_http_scheme(before) =>
				match after.split_first("/") {
					Ok(parts) => "/${parts.after}"
					Err(_) => "/"
				}
			_ => req.path
		}
		{ ..req, path: routing_path, headers: request.headers(), body: request.body() }
	}

	get : Str -> Req
	get = |resource| new(GET, resource)

	## For tests, like the other methods here. Add a body with `with_form`, `with_json`
	## or `with_text`.
	post : Str -> Req
	post = |resource| new(POST, resource)

	put : Str -> Req
	put = |resource| new(PUT, resource)

	patch : Str -> Req
	patch = |resource| new(PATCH, resource)

	delete : Str -> Req
	delete = |resource| new(DELETE, resource)

	head : Str -> Req
	head = |resource| new(HEAD, resource)

	options : Str -> Req
	options = |resource| new(OPTIONS, resource)

	## Add a header, keeping any of the same name.
	with_header : Req, Str, Str -> Req
	with_header = |req, name, value| { ..req, headers: req.headers.append({ name, value }) }

	with_headers : Req, List(Header) -> Req
	with_headers = |req, value| { ..req, headers: value }

	with_body : Req, List(U8) -> Req
	with_body = |req, value| { ..req, body: value }

	with_text : Req, Str -> Req
	with_text = |req, raw| encoded_body(req, raw, "text/plain; charset=utf-8")

	with_json : Req, _ -> Req
	with_json = |req, value| {
		raw = Json.to_str_try(value) ?? "null"
		encoded_body(req, raw, "application/json")
	}

	with_form : Req, List((Str, Str)) -> Req
	with_form = |req, fields|
		encoded_body(req, Uri.build_query(fields), "application/x-www-form-urlencoded")

	with_cookie : Req, CookieName, Str -> Req
	with_cookie = |req, cookie_name, value| {
		name = cookie_name.to_str()
		values = req.header_all("Cookie").append("${name}=${value}")
		replace_header(req, "Cookie", Str.join_with(values, "; "))
	}

	## Replace the path and the query.
	with_path : Req, Str -> Req
	with_path = |req, resource| {
		parts = Uri.split_target(resource)
		if resource.contains("?") {
			{ ..req, path: parts.path, query: parts.query }
		} else {
			{ ..req, path: parts.path }
		}
	}

	## Set by the router.
	with_params : Req, List((Str, Str)) -> Req
	with_params = |req, value| { ..req, params: value }

	## Set by the router: the pattern that matched, such as `/users/:id`.
	with_pattern : Req, Str -> Req
	with_pattern = |req, value| { ..req, pattern: Routed(value) }

	with_method : Req, Method -> Req
	with_method = |req, new_method| { ..req, method: new_method }

	## Set by the edge.
	with_request_id : Req, Str -> Req
	with_request_id = |req, id| { ..req, request_id: Ok(id) }

	request_id : Req -> Try(Str, [Missing])
	request_id = |req| req.request_id

	## Set by the server adapter: per-request bytes for CSRF masks and request ids.
	with_nonce : Req, List(U8) -> Req
	with_nonce = |req, value| { ..req, nonce: value }

	## Set by the server adapter: when the request arrived. `Session` and
	## `Cookie.read_signed` need it, so set it in tests that use them.
	with_time : Req, Instant -> Req
	with_time = |req, received| { ..req, time: Ok(received) }

	## Set by the edge from the header that `proxy` names.
	with_client_address : Req, ClientAddress -> Req
	with_client_address = |req, address| { ..req, client: Ok(address) }

	method : Req -> Method
	method = |req| req.method

	method_str : Req -> Str
	method_str = |req| req.method.to_str()

	## The path, still percent-encoded.
	path : Req -> Str
	path = |req| req.path

	## The raw query string without `?`.
	query_str : Req -> Str
	query_str = |req| req.query

	## The path and query as sent.
	target : Req -> Str
	target = |req| if (req.query.is_empty()) req.path else "${req.path}?${req.query}"

	## The decoded, non-empty path segments.
	segments : Req -> List(Str)
	segments = |req| Uri.segments(req.path).map(|s| Uri.percent_decode(s) ?? s)

	## The route pattern that matched, or `Missing` before routing.
	pattern : Req -> Try(Str, [Missing])
	pattern = |req|
		match req.pattern {
			Routed(matched) => Ok(matched)
			Unrouted => Err(Missing)
		}

	nonce : Req -> List(U8)
	nonce = |req| req.nonce

	time : Req -> Try(Instant, [NoClock])
	time = |req|
		# Rebuilding the error avoids a Roc 0.1.0 layout mismatch.
		match req.time {
			Ok(received) => Ok(received)
			Err(NoClock) => Err(NoClock)
		}

	## The client's address, or `Missing` when no trusted proxy gave one or the request
	## did not pass the edge.
	client_address : Req -> Try(ClientAddress, [Missing])
	client_address = |req|
		match req.client {
			Ok(address) => Ok(address)
			Err(Missing) => Err(Missing)
		}

	## The decoded path parameters, in pattern order.
	params : Req -> List((Str, Str))
	params = |req| req.params

	param : Req, Str -> Try(Str, [BadRequest(Str)])
	param = |req, name|
		Pairs.first(req.params, name).map_err(|_| BadRequest("missing path parameter `${name}`"))

	## The decoded query parameters in order, with repeated keys.
	query_params : Req -> List((Str, Str))
	query_params = |req| Uri.parse_query(req.query)

	## The first value of a query parameter.
	query : Req, Str -> Try(Str, [Missing])
	query = |req, name| Pairs.first(query_params(req), name)

	query_all : Req, Str -> List(Str)
	query_all = |req, name| Pairs.all(query_params(req), name)

	## Whether the parameter is bare, or its first value is `1`, `true`, `yes` or `on`.
	query_flag : Req, Str -> Bool
	query_flag = |req, name|
		match query(req, name) {
			Ok(value) =>
				List.contains(["", "1", "true", "yes", "on"], value.with_ascii_lowercased())
			Err(_) => False
		}

	headers : Req -> List(Header)
	headers = |req| req.headers

	header : Req, Str -> Try(Str, [Missing])
	header = |req, name| HttpHeaders.first(req.headers, name)

	header_all : Req, Str -> List(Str)
	header_all = |req, name| HttpHeaders.all(req.headers, name)

	## The media type without parameters, or `Missing` if it is absent or invalid.
	content_type : Req -> Try(MediaType, [Missing])
	content_type = |req|
		match header(req, "Content-Type") {
			Ok(value) => MediaType.from_header(value).map_err(|_| Missing)
			Err(_) => Err(Missing)
		}

	## Whether `Accept` allows a media type. The most specific range decides (RFC 9110,
	## section 12.5.1), so `application/json;q=0, */*` refuses JSON. No header accepts
	## everything.
	accepts : Req, MediaType -> Bool
	accepts = |req, wanted| {
		accepted = header_all(req, "Accept")
		if accepted.is_empty() {
			True
		} else {
			items = accepted.join_map(|value| value.split_on(","))
			best = items.fold(
				{ rank: 0.U8, allowed: False },
				|prior, item| {
					rank = match MediaRange.parse(HttpHeaders.before_params(item)) {
						Ok(range) => range.specificity(wanted)
						Err(_) => 0
					}
					if rank == 0 or rank < prior.rank {
						prior
					} else {
						tied_and_allowed = rank == prior.rank and prior.allowed
						{ rank, allowed: tied_and_allowed or quality(item) == Accepted }
					}
				},
			)
			best.allowed
		}
	}

	## Whether the client prefers JSON over HTML.
	wants_json : Req -> Bool
	wants_json = |req|
		match header(req, "Accept") {
			Ok(value) => {
				first = value.split_on(",").first() ?? ""
				json_first = MediaType.from_header(first) == Ok("application/json")
				json_not_html = value.contains("application/json") and !value.contains("text/html")
				(json_first or json_not_html) and accepts(req, "application/json")
			}

			Err(_) => content_type(req) == Ok("application/json")
		}

	is_htmx : Req -> Bool
	is_htmx = |req| (header(req, "HX-Request") ?? "") == "true"

	## Requires exactly one `Authorization` header with a nonempty bearer token.
	bearer_token : Req -> Try(Str, [Unauthorized])
	bearer_token = |req| match HttpHeaders.authorization(req.headers) {
		Ok(Bearer(token)) => Ok(token)
		_ => Err(Unauthorized)
	}

	## Keeps the first cookie per name. Use `__Host-` to prevent subdomain overrides.
	cookies : Req -> Dict(Str, Str)
	cookies = |req|
		header_all(req, "Cookie")
			.join_map(|line| line.split_on(";"))
			.fold(
				Dict.empty(),
				|dict, piece|
					match piece.trim().split_first("=") {
						Ok({ before, after }) => {
							name = before.trim()
							if name.is_empty() or dict.contains(name) {
								dict
							} else {
								dict.insert(name, unquote(after.trim()))
							}
						}

						Err(_) => dict
					},
			)

	cookie : Req, CookieName -> Try(Str, [Missing])
	cookie = |req, cookie_name|
		match cookies(req).get(cookie_name.to_str()) {
			Ok(value) => Ok(value)
			Err(_) => Err(Missing)
		}

	body : Req -> List(U8)
	body = |req| req.body

	text : Req -> Try(Str, [BadRequest(Str)])
	text = |req|
		match Str.from_utf8(req.body) {
			Ok(s) => Ok(s)
			Err(_) => Err(BadRequest("the request body is not valid UTF-8"))
		}

	is_json : Req -> Bool
	is_json = |req|
		match content_type(req) {
			Ok(media) => media.is_json()
			Err(Missing) => False
		}

	## Decode a JSON body with at most 512 nesting levels. Annotate the result:
	##
	## ```roc
	## input : { title : Str, done : Bool }
	## input = req.json()?
	## ```
	json : Req -> Try(_, [BadRequest(Str)])
	json = |req| {
		if !req.is_json() {
			return Err(BadRequest("the body must be JSON, sent with Content-Type: application/json"))
		}
		body_text = text(req)?
		if JsonValue.exceeds_depth(req.body, JsonValue.typed_depth_limit) {
			limit = JsonValue.typed_depth_limit.to_str()
			return Err(BadRequest("the JSON body nests arrays and objects more than ${limit} deep"))
		}
		match Json.parse(body_text) {
			Ok(value) => Ok(value)
			Err(problem) => Err(BadRequest(json_error(problem)))
		}
	}

	## Decode a URL-encoded body in order, keeping repeated keys. It does not check
	## `Content-Type`, and more than 1,000 fields is a `BadRequest`.
	form_list : Req -> Try(List((Str, Str)), [BadRequest(Str)])
	form_list = |req| {
		body_text = text(req)?
		if has_more_fields(req.body, max_form_fields) {
			return Err(BadRequest("the form has more than ${max_form_fields.to_str()} fields"))
		}
		Ok(Uri.parse_query(body_text))
	}

	## The form fields by name; a repeated field keeps its last value.
	form : Req -> Try(Dict(Str, Str), [BadRequest(Str)])
	form = |req| {
		fields = form_list(req)?
		Ok(Dict.from_list(fields))
	}

}

replace_header : Req, Str, Str -> Req
replace_header = |req, name, value|
	{ ..req, headers: HttpHeaders.replace(req.headers, name, value) }

encoded_body : Req, Str, Str -> Req
encoded_body = |req, raw, content_type|
	replace_header(req.with_body(raw.to_utf8()), "Content-Type", content_type)

is_http_scheme : Str -> Bool
is_http_scheme = |scheme|
	scheme.caseless_ascii_equals("http") or scheme.caseless_ascii_equals("https")

max_form_fields : U64
max_form_fields = 1_000

has_more_fields : List(U8), U64 -> Bool
has_more_fields = |bytes, limit| {
	if bytes.len() < limit {
		return False
	}
	var $separators = 0
	for byte in bytes {
		if byte == '&' {
			$separators = $separators + 1
			if $separators >= limit {
				return True
			}
		}
	}
	False
}

unquote : Str -> Str
unquote = |value|
	if value.count_utf8_bytes() >= 2 and value.starts_with("\"") and value.ends_with("\"") {
		value.drop_prefix("\"").drop_suffix("\"")
	} else {
		value
	}

## `Refused` when a media range has `q=0` (RFC 9110, section 12.4.2).
quality : Str -> [Refused, Accepted]
quality = |item| {
	params = item.split_on(";").drop_first(1)
	if (params.any(is_zero_quality)) Refused else Accepted
}

is_zero_quality : Str -> Bool
is_zero_quality = |param| {
	compact = param.trim().with_ascii_lowercased().replace_each(" ", "")
	List.contains(["q=0", "q=0.0", "q=0.00", "q=0.000"], compact)
}

expect Req.get("/users/7?page=2").path() == "/users/7"
expect Req.get("/users/7?page=2").query_str() == "page=2"
expect Req.get("/users/7?page=2").target() == "/users/7?page=2"
expect Req.get("/a/b%20c/").segments() == ["a", "b c"]
expect Req.post("/x").method() == POST
expect Req.delete("/x").method_str() == "DELETE"

expect {
	req = Req.post("/items/3?x=1").with_form([("_method", "DELETE")]).with_method(DELETE)
	req.method() == DELETE and req.target() == "/items/3?x=1" and req.form_list() == Ok([("_method", "DELETE")])
}

expect {
	req = Req.get("/").with_params([("id", "42"), ("slug", "hi")])
	req.param("id") == Ok("42") and req.param("nope") == Err(BadRequest("missing path parameter `nope`"))
}

expect {
	req = Req.get("/search?q=roc+lang&tag=a&tag=b&page=3&debug")
	req.query("q") == Ok("roc lang")
		and req.query_all("tag") == ["a", "b"]
		and req.query_flag("debug")
		and !req.query_flag("verbose")
		and (req.query("sort") ?? "new") == "new"
		and req.query("x") == Err(Missing)
}

expect {
	req = Req.get("/").with_header("content-type", "Application/JSON; charset=utf-8").with_header("X-A", "1").with_header("x-a", "2")
	req.header("Content-Type") == Ok("Application/JSON; charset=utf-8")
		and req.content_type() == Ok("application/json")
		and req.header_all("X-A") == ["1", "2"]
		and req.header("missing") == Err(Missing)
}

expect Req.get("/").content_type() == Err(Missing)
expect Req.get("/").with_header("Content-Type", "json").content_type() == Err(Missing)

expect {
	req = Req.post("/").with_header("content-TYPE", "image/png").with_header("X-A", "1").with_text("old").with_header("x-a", "2").with_json({ a: 1.U8 })
	form = req.with_form([("k", "v")])
	req.header_all("Content-Type") == ["application/json"] and req.header_all("X-A") == ["1", "2"] and form.header_all("Content-Type") == ["application/x-www-form-urlencoded"] and form.form_list() == Ok([("k", "v")]) and form.with_text("ok").header_all("Content-Type") == ["text/plain; charset=utf-8"]
}

expect Req.get("/").with_header("Cookie", "a=1").with_header("cookie", "b=2").with_cookie("c", "3").header_all("Cookie") == ["a=1; b=2; c=3"]

expect Req.get("/").with_header("Accept", "*/json, bogus").with_header("Accept", "TEXT/*").accepts("text/html")
expect !Req.get("/").with_header("Accept", "*/*, text/html;q=0").accepts("text/html")
expect Req.get("/").with_header("Accept", "text/html, text/html;q=0").accepts("text/html")
expect Req.get("/").accepts("text/html")
expect Req.get("/").with_header("Accept", "text/html,application/xhtml+xml,*/*;q=0.8").accepts("application/json")
expect !Req.get("/").with_header("Accept", "text/html").accepts("application/json")
expect Req.get("/").with_header("Accept", "image/*").accepts("image/png")
expect !Req.get("/").with_header("Accept", "application/json;q=0, text/html").accepts("application/json")
expect !Req.get("/").with_header("Accept", "application/json;q=0, */*").accepts("application/json")
expect Req.get("/").with_header("Accept", "application/json;q=0, */*").accepts("text/html")
expect !Req.get("/").with_header("Accept", "text/*;q=0, */*").accepts("text/plain")
expect Req.get("/").with_header("Accept", "text/*;q=0, text/html").accepts("text/html")
expect !Req.get("/").with_header("Accept", "image/png").with_header("Accept", "*/*;q=0").accepts("text/html")
expect !Req.get("/").with_header("Accept", "application/json;q=0").wants_json()
expect !Req.get("/").with_header("Accept", "application/json;q=0, text/html").wants_json()
expect Req.get("/").with_header("Accept", "application/json").wants_json()
expect !Req.get("/").with_header("Accept", "text/html,application/json").wants_json()
expect !Req.get("/").with_header("Accept", "*/*").wants_json()
expect Req.post("/").with_json({ a: 1.U8 }).wants_json()

expect Req.get("/").with_header("HX-Request", "true").is_htmx()
expect Req.get("/").with_header("Authorization", "Bearer abc.def").bearer_token() == Ok("abc.def")
expect Req.get("/").with_header("Authorization", "Basic xyz").bearer_token() == Err(Unauthorized)
expect Req.get("/").bearer_token() == Err(Unauthorized)

expect Req.get("/").with_header("X-Real-IP", "203.0.113.9").with_header("X-Forwarded-For", "203.0.113.9").client_address() == Err(Missing)

expect
	match ClientAddress.parse("203.0.113.9") {
		Ok(address) => Req.get("/").with_client_address(address).client_address() == Ok(address)
		Err(_) => Bool.False
	}

expect {
	req = Req.get("/").with_header("Cookie", "a=1; b=\"two\"").with_header("Cookie", "c=3;  ;a=9")
	req.cookie("a") == Ok("1") and req.cookie("b") == Ok("two") and req.cookie("c") == Ok("3") and req.cookie("d") == Err(Missing)
}

expect Req.get("/").with_cookie("sid", "x").with_cookie("theme", "dark").cookies() == Dict.from_list([("sid", "x"), ("theme", "dark")])

expect {
	req = Req.get("/").with_header("Cookie", "a=\"abc; b=abc\"; c=\"; d=\"\"; e=\"x\"")
	req.cookie("a") == Ok("\"abc") and req.cookie("b") == Ok("abc\"") and req.cookie("c") == Ok("\"") and req.cookie("d") == Ok("") and req.cookie("e") == Ok("x")
}

expect Req.post("/").with_text("héllo").text() == Ok("héllo")
expect Req.post("/").with_body([0xFF]).text() == Err(BadRequest("the request body is not valid UTF-8"))

json_body : Str -> Req
json_body = |body| Req.post("/").with_body(body.to_utf8()).with_header("Content-Type", "application/json")

expect {
	parsed : Try({ title : Str, done : Bool }, [BadRequest(Str)])
	parsed = Req.post("/todos").with_json({ title: "Write docs", done: Bool.False }).json()
	parsed == Ok({ title: "Write docs", done: Bool.False })
}

expect {
	parsed : Try({ title : Str }, [BadRequest(Str)])
	parsed = json_body("{\"name\": 1}").json()
	parsed == Err(BadRequest("the JSON body is missing the field `title`"))
}

expect {
	parsed : Try({ title : Str }, [BadRequest(Str)])
	parsed = json_body("{oops").json()
	match parsed {
		Err(BadRequest(message)) => message.starts_with("invalid JSON body")
		Ok(_) => False
	}
}

expect {
	parse = |body| {
		parsed : Try({ title : Str }, [BadRequest(Str)])
		parsed = json_body(body).json()
		parsed
	}
	nested = |open, close, n| "{\"title\":\"x\",\"junk\":${Str.repeat(open, n)}${Str.repeat(close, n)}}"
	refused = Err(BadRequest("the JSON body nests arrays and objects more than 512 deep"))
	parse(nested("[", "]", 20_000)) == refused
		and parse(nested("{\"a\":", "}", 20_000).replace_each(":}", ":1}")) == refused
		and parse(nested("[", "]", 512)) == refused
		and parse(nested("[", "]", 511)) == Ok({ title: "x" })
		and parse("{\"title\":\"${Str.repeat("[{\\\"", 1_000)}\"}") == Ok({ title: Str.repeat("[{\"", 1_000) })
		and parse("]]]]{\"title\":\"x\"}").is_err()
}

expect {
	parse = |req| {
		parsed : Try({ title : Str }, [BadRequest(Str)])
		parsed = req.json()
		parsed
	}
	body = "{\"title\":\"x\"}"
	refused = Err(BadRequest("the body must be JSON, sent with Content-Type: application/json"))
	with_type = |media| Req.post("/").with_body(body.to_utf8()).with_header("Content-Type", media)
	parse(Req.post("/").with_text(body)) == refused
		and parse(Req.post("/").with_body(body.to_utf8())) == refused
		and parse(with_type("application/x-www-form-urlencoded")) == refused
		and parse(with_type("multipart/form-data; boundary=x")) == refused
		and parse(with_type("text/json")) == refused
		and parse(with_type("application/jsonx")) == refused
		and parse(with_type("application/json")) == Ok({ title: "x" })
		and parse(with_type("Application/JSON; charset=utf-8")) == Ok({ title: "x" })
		and parse(with_type("application/merge-patch+json")) == Ok({ title: "x" })
		and parse(Req.post("/").with_json({ title: "x" })) == Ok({ title: "x" })
}

expect !JsonValue.exceeds_depth("[[\"]]\\\"[[[\"]]".to_utf8(), 2)
expect JsonValue.exceeds_depth("[[\"]]\\\"[[[\"[]]".to_utf8(), 2)

expect Req.post("/").with_form([("name", "Ann Lee"), ("tag", "a&b")]).form_list() == Ok([("name", "Ann Lee"), ("tag", "a&b")])
expect Req.post("/").with_form([("x", "1"), ("x", "2")]).form() == Ok(Dict.from_list([("x", "2")]))

expect {
	fields = |n| List.from_iter((0.U64).until(n)).map(|i| ("f${i.to_str()}", "v"))
	refused = Err(BadRequest("the form has more than 1000 fields"))
	Req.post("/").with_form(fields(1_000)).form_list().map_ok(|list| list.len()) == Ok(1_000)
		and Req.post("/").with_form(fields(1_001)).form_list() == refused
		and Req.post("/").with_body(Str.repeat("a=1&", 250_000).to_utf8()).form_list() == refused
		and Req.post("/").with_body(Str.repeat("&", 5_000).to_utf8()).form_list() == refused
		and Req.post("/").with_body(Str.repeat("a", 5_000).to_utf8()).form_list() == Ok([(Str.repeat("a", 5_000), "")])
}

expect !has_more_fields("a&b&c".to_utf8(), 3) and has_more_fields("a&b&c&d".to_utf8(), 3)
expect !has_more_fields("&&".to_utf8(), 3)

expect Req.get("/").request_id() == Err(Missing)
expect Req.get("/").with_request_id("test-7").request_id() == Ok("test-7")
expect Req.get("/").time() == Err(NoClock)
expect Req.get("/").with_time(Instant.from_unix_seconds(1_800_000_000)).time() == Ok(Instant.from_unix_seconds(1_800_000_000))
expect Req.from_request(Request.from_method(GET).with_uri("/")).time() == Err(NoClock)
expect Req.get("/a/?q=1").with_path("/a").target() == "/a?q=1"
expect Req.get("/a?q=1").with_path("/b?z=2").target() == "/b?z=2"

json_error : [InvalidJson(Str), MissingRequiredField(Str), ..] -> Str
json_error = |problem|
	match problem {
		MissingRequiredField(field) => "the JSON body is missing the field `${field}`"
		InvalidJson(detail) if detail.starts_with("Missing field: ") => {
			field = detail.drop_prefix("Missing field: ")
			"the JSON body is missing the field `${field}`"
		}
		InvalidJson(detail) => "invalid JSON body: ${detail}"
		other => "invalid JSON body: ${Str.inspect(other)}"
	}

expect {
	request = Request.from_method(POST).with_uri("HTTPS://[::1]:8443/a%2Fb?q=1&q=2#fragment")
		.add_header("X-Tag", "first").add_header("x-tag", "second").with_body([0, 255])
	req = Req.from_request(request)
	req.target() == "/a%2Fb?q=1&q=2" and req.method() == POST and req.body() == [0, 255] and req.header_all("X-Tag") == ["first", "second"]
}

expect {
	request = Request.from_method(GET)
	Req.from_request(request.with_uri("http://example.test?next=/orders")).target() == "/?next=/orders"
		and Req.from_request(request.with_uri("/a://b?x=1")).target() == "/a://b?x=1"
		and Req.from_request(request.with_uri("*")).target() == "*"
}

expect Req.get("/").with_header("Authorization", "Bearer abc").with_header("authorization", "Bearer xyz").bearer_token() == Err(Unauthorized)
expect Req.get("/").with_header("Authorization", "bEaReR   abc  ").bearer_token() == Ok("abc")
expect Req.get("/").with_header("Authorization", "Bearer   ").bearer_token() == Err(Unauthorized)

expect Str.inspect({ value: Req.post("/secret?token=fixture").with_header("Authorization", "Bearer fixture").with_text("fixture") }) == "{ value: Req(<redacted>) }"
