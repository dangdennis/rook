import App
import Cookie
import CookieName
import Csrf
import Instant
import Req
import Res
import Secret
import KeyRing
import Session
import Status

## Test handlers and middleware in process with the app's real state. Run tests with
## `Serve.test_program` or `Testing.run!`.
##
## ```roc
## Testing.test("home", |client| {
##     res = client.get!("/")
##     Testing.status(res, 200)?
##     Testing.body_contains(res, "Welcome")
## })
## ```
Testing :: [].{

	Client(ctx, err) :: { web : App(ctx, err), context : ctx }.{

		## Send a request through the whole app. A request without a `Host` gets
		## `localhost`, one without a nonce gets one derived from its contents, and one
		## without a clock gets a fixed time. Use `with_time` to test expiry.
		send! : Client(ctx, err), Req => Res
		send! = |c, req| c.web.handle!(with_test_metadata(req), c.context)

		get! : Client(ctx, err), Str => Res
		get! = |c, target| send!(c, Req.get(target))

		delete! : Client(ctx, err), Str => Res
		delete! = |c, target| send!(c, Req.delete(target))

		post_form! : Client(ctx, err), Str, List((Str, Str)) => Res
		post_form! = |c, target, fields| send!(c, Req.post(target).with_form(fields))

		post_json! : Client(ctx, err), Str, _ => Res
		post_json! = |c, target, value|
			send!(c, Req.post(target).with_json(value).with_header("Accept", "application/json"))

		context : Client(ctx, err) -> ctx
		context = |c| c.context
	}

	Test(ctx, err) : { name : Str, run! : Client(ctx, err) => Try({}, Str) }

	test : Str, (Client(ctx, err) => Try({}, Str)) -> Test(ctx, err)
	test = |name, check!| { name, run!: check! }

	client : App(ctx, err), ctx -> Client(ctx, err)
	client = |web, context| { web, context }

	## Run tests in order and log results and totals.
	run! : App(ctx, err), ctx, List(Test(ctx, err)), (Str => {}) => { passed : U64, failed : U64 }
	run! = |web, context, tests, log!| {
		c = client(web, context)
		var $passed = 0
		var $failed = 0
		for t in tests {
			match (t.run!)(c) {
				Ok({}) => {
					$passed = $passed + 1
					log!("ok - ${t.name}")
				}

				Err(message) => {
					$failed = $failed + 1
					log!("FAIL - ${t.name}: ${message}")
				}
			}
		}
		log!("${$passed.to_str()} passed, ${$failed.to_str()} failed")
		{ passed: $passed, failed: $failed }
	}

	status : Res, Status -> Try({}, Str)
	status = |res, expected|
		if res.status() == expected {
			Ok({})
		} else {
			Err("expected status ${expected.to_str()}, got ${res.status().to_str()} with body: ${preview(res.body_text())}")
		}

	header : Res, Str, Str -> Try({}, Str)
	header = |res, name, expected|
		match res.header(name) {
			Ok(value) if value == expected => Ok({})
			Ok(value) => Err("expected header ${name}: ${expected}, got ${name}: ${value}")
			Err(Missing) => Err("expected header ${name}: ${expected}, but it is missing")
		}

	has_header : Res, Str -> Try({}, Str)
	has_header = |res, name|
		match res.header(name) {
			Ok(_) => Ok({})
			Err(Missing) => Err("expected a ${name} header, but it is missing")
		}

	lacks_header : Res, Str -> Try({}, Str)
	lacks_header = |res, name|
		match res.header(name) {
			Ok(value) => Err("expected no ${name} header, got ${name}: ${value}")
			Err(Missing) => Ok({})
		}

	body : Res, Str -> Try({}, Str)
	body = |res, expected|
		if res.body_text() == expected {
			Ok({})
		} else {
			Err("expected body ${Str.inspect(expected)}, got ${Str.inspect(preview(res.body_text()))}")
		}

	body_contains : Res, Str -> Try({}, Str)
	body_contains = |res, fragment|
		if res.body_text().contains(fragment) {
			Ok({})
		} else {
			Err("expected the body to contain ${Str.inspect(fragment)}, got ${Str.inspect(preview(res.body_text()))}")
		}

	body_lacks : Res, Str -> Try({}, Str)
	body_lacks = |res, fragment|
		if res.body_text().contains(fragment) {
			Err("expected the body not to contain ${Str.inspect(fragment)}")
		} else {
			Ok({})
		}

	## Compare the body to the JSON encoding of the expected value.
	json : Res, _ -> Try({}, Str)
	json = |res, expected|
		match Json.to_str_try(expected) {
			Ok(text) =>
				if res.body_text() == text {
					Ok({})
				} else {
					Err("expected JSON ${text}, got ${preview(res.body_text())}")
				}

			Err(_) => Err("the expected value cannot be encoded as JSON")
		}

	redirects_to : Res, Str -> Try({}, Str)
	redirects_to = |res, location|
		if res.is_redirect() {
			header(res, "Location", location)
		} else {
			Err("expected a redirect to ${location}, got status ${res.status().to_str()}")
		}

	equal : a, a -> Try({}, Str) where [a.is_eq : a, a -> Bool]
	equal = |actual, expected|
		if actual == expected {
			Ok({})
		} else {
			Err("expected ${Str.inspect(expected)}, got ${Str.inspect(actual)}")
		}

	## The message says what should have been true.
	that : Bool, Str -> Try({}, Str)
	that = |condition, message| if (condition) Ok({}) else Err(message)

	## The cookies that a page set and the CSRF token of its form.
	FormSession :: { cookies : List((CookieName, Str)), token : Str }.{
		to_inspect : FormSession -> Str
		to_inspect = |_| "Testing.FormSession(<redacted>)"

		## A form POST with the token and the page's cookies, as a browser sends it.
		post_form : FormSession, Str, List((Str, Str)) -> Req
		post_form = |form, target, fields| {
			signed_fields = fields.append((Csrf.field_name, form.token))
			with_cookies(Req.post(target).with_form(signed_fields), form.cookies)
		}

		## Add the cookies and the `X-CSRF-Token` header, as htmx and `fetch` do.
		sign : FormSession, Req -> Req
		sign = |form, req| with_cookies(req.with_header(Csrf.header_name, form.token), form.cookies)
	}

	## Load a page and keep its cookies and CSRF token, for `post_form` and `sign`:
	##
	## ```roc
	## form = Testing.form_session!(client, "/")?
	## res = client.send!(form.post_form("/todos", [("title", "Milk")]))
	## row = client.send!(form.sign(Req.post("/todos/7/toggle").with_header("HX-Request", "true")))
	## ```
	form_session! : Client(ctx, err), Str => Try(FormSession, Str)
	form_session! = |c, path| {
		page = c.get!(path)
		cookies = set_cookies(page)
		if cookies.is_empty() {
			return Err("expected ${path} to set a cookie")
		}
		token = hidden_field(page.body_text(), Csrf.field_name) ? |_| "expected a ${Csrf.field_name} field on ${path}"
		Ok(FormSession.{ cookies, token })
	}

	## The value of a cookie that the response sets.
	set_cookie : Res, CookieName -> Try(Str, Str)
	set_cookie = |res, cookie_name| {
		name = cookie_name.to_str()
		match res.header_all("Set-Cookie").keep_oks(|line| cookie_value(line, name)).first() {
			Ok(value) => Ok(value)
			Err(_) => Err("expected the response to set the cookie ${name}")
		}
	}

	## A CSRF token for tests that render a form. No running app accepts it: to post a
	## form, use `form_session!`.
	csrf_token : Csrf.Token
	csrf_token = {
		config = Csrf.config(Session.config(KeyRing.single(token_secret)))
		match Csrf.token(Req.get("/").with_nonce(List.repeat(7, 32)), Session.empty(), config) {
			Ok((token, _)) => token
			Err(MissingNonce) => crash "Testing.csrf_token: a nonce of 32 bytes is long enough"
		}
	}
}

with_test_metadata : Req -> Req
with_test_metadata = |input| {
	addressed = if (input.header_all("Host").is_empty()) input.with_header("Host", "localhost") else input
	req =
		match addressed.time() {
			Ok(_) => addressed
			Err(NoClock) => addressed.with_time(Instant.from_unix_seconds(1_800_000_000))
		}
	if req.nonce().is_empty() {
		material = "${req.method_str()} ${req.target()}".to_utf8().concat(req.body())
		req.with_nonce(Crypto.SHA256.hash(material).to_bytes())
	} else {
		req
	}
}

token_secret : Secret
token_secret = "the secret of Testing.csrf_token, for tests only"

with_cookies : Req, List((CookieName, Str)) -> Req
with_cookies = |req, cookies|
	cookies.fold(req, |acc, (cookie_name, value)| acc.with_cookie(cookie_name, value))

set_cookies : Res -> List((CookieName, Str))
set_cookies = |res|
	res.header_all("Set-Cookie").fold(
		[],
		|kept, line| {
			pieces = line.split_on(";")
			match (pieces.first() ?? "").split_first("=") {
				Ok({ before, after }) =>
					match CookieName.parse(before.trim()) {
						Ok(cookie_name) => {
							others = kept.drop_if(|(name, _)| name == cookie_name)
							removed = pieces.drop_first(1).any(|attribute| attribute.trim().caseless_ascii_equals("Max-Age=0"))
							if (removed) others else others.append((cookie_name, after.trim()))
						}

						Err(_) => kept
					}

				Err(_) => kept
			}
		},
	)

cookie_value : Str, Str -> Try(Str, [NoMatch])
cookie_value = |line, name| {
	first = line.split_on(";").first() ?? ""
	match first.split_first("=") {
		Ok({ before, after }) => if (before.trim() == name) Ok(after.trim()) else Err(NoMatch)
		Err(_) => Err(NoMatch)
	}
}

hidden_field : Str, Str -> Try(Str, [Missing])
hidden_field = |html, field| {
	{ before, after } = html.split_first("name=\"${field}\"") ? |_| Missing
	tag_start = (before.split_last("<") ? |_| Missing).after
	tag_end = (after.split_first(">") ? |_| Missing).before
	if !tag_start.starts_with("input ") {
		return Err(Missing)
	}
	value_start = ("${tag_start} ${tag_end}".split_first(" value=\"") ? |_| Missing).after
	Ok((value_start.split_first("\"") ? |_| Missing).before)
}

preview : Str -> Str
preview = |text| {
	bytes = text.to_utf8()
	if (bytes.len() <= 200) text else "${Str.from_utf8_lossy(bytes.take_first(200))}..."
}

expect Testing.status(Res.text("x"), 200) == Ok({})
expect Testing.status(Res.text("nope").with_status(404), 200) == Err("expected status 200, got 404 with body: nope")
expect Testing.header(Res.text("x"), "content-type", "text/plain; charset=utf-8") == Ok({})
expect Testing.header(Res.text("x"), "X-A", "1") == Err("expected header X-A: 1, but it is missing")
expect Testing.has_header(Res.redirect("/"), "Location") == Ok({})
expect Testing.lacks_header(Res.text("x"), "Location") == Ok({})
expect Testing.body(Res.text("hi"), "hi") == Ok({})
expect Testing.body_contains(Res.html("<h1>Welcome</h1>"), "Welcome") == Ok({})
expect Testing.body_lacks(Res.html("<h1>Welcome</h1>"), "<script>") == Ok({})
expect Testing.json(Res.json({ id: 1.U64, name: "Ann" }), { name: "Ann", id: 1.U64 }) == Ok({})
expect Testing.redirects_to(Res.redirect("/todos"), "/todos") == Ok({})
expect Testing.redirects_to(Res.text("x"), "/todos") == Err("expected a redirect to /todos, got status 200")
expect Testing.equal(3.U64, 3) == Ok({})
expect Testing.equal("a", "b") == Err("expected \"b\", got \"a\"")
expect Testing.that(Bool.False, "it should hold") == Err("it should hold")
expect (Res.text("x").with_cookie(Cookie.new("sid", "abc")) ?? Res.text("x")).with_cookie(Cookie.new("theme", "dark")).map_ok(|res| Testing.set_cookie(res, "sid")) == Ok(Ok("abc"))
expect Testing.set_cookie(Res.text("x"), "sid") == Err("expected the response to set the cookie sid")

setting : List(Cookie) -> Res
setting = |cookies| cookies.fold(Res.text("x"), |res, cookie| res.with_cookie(cookie) ?? res)

expect {
	res = setting([Cookie.new("session", "v1.a"), Cookie.new("theme", "dark"), Cookie.delete("old"), Cookie.new("session", "v1.b")])
	set_cookies(res).map(|(cookie_name, value)| (cookie_name.to_str(), value)) == [("theme", "dark"), ("session", "v1.b")]
}

expect set_cookies(setting([Cookie.new("a", "1"), Cookie.delete("a")])) == []
expect set_cookies(Res.text("x")) == []

expect {
	form = Testing.FormSession.{ cookies: [("session", "v1.abc"), ("theme", "dark")], token: "tok" }
	req = form.post_form("/todos", [("title", "Milk")])
	req.method() == POST
		and req.path() == "/todos"
		and req.form_list() == Ok([("title", "Milk"), ("_csrf", "tok")])
		and req.header("Cookie") == Ok("session=v1.abc; theme=dark")
		and req.header("X-CSRF-Token") == Err(Missing)
}

expect {
	form = Testing.FormSession.{ cookies: [("session", "v1.abc")], token: "tok" }
	req = form.sign(Req.delete("/todos/7").with_header("HX-Request", "true"))
	req.method() == DELETE and req.header("X-CSRF-Token") == Ok("tok") and req.cookie("session") == Ok("v1.abc") and req.header("HX-Request") == Ok("true")
}

expect {
	html = Csrf.hidden_input(Testing.csrf_token).render()
	html.starts_with("<input type=\"hidden\" name=\"_csrf\" value=\"") and Testing.csrf_token.to_str().count_utf8_bytes() == 86
}

expect hidden_field("<form><input type=\"hidden\" name=\"_csrf\" value=\"abc-_1\"><input name=\"title\"></form>", "_csrf") == Ok("abc-_1")
expect hidden_field("<input value=\"v1\" name=\"_csrf\" type=\"hidden\">", "_csrf") == Ok("v1")
expect hidden_field("<input name=\"title\" value=\"x\">", "_csrf") == Err(Missing)
expect hidden_field("<meta name=\"_csrf\" content=\"x\">", "_csrf") == Err(Missing)
expect hidden_field("<input name=\"_csrf\">", "_csrf") == Err(Missing)
expect hidden_field("<input type=\"hidden\" name=\"_csrf\" value=\"\">", "_csrf") == Ok("")

expect Str.inspect({ value: Testing.FormSession.{ cookies: [("session", "fixture")], token: "fixture" } }) == "{ value: Testing.FormSession(<redacted>) }"
