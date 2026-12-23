import Layer
import App
import Attr
import Codec
import Html
import Instant
import Middleware
import PathPrefix
import Req
import Res
import Secret
import KeyRing
import Session
import Submitted

## Protection against cross-site request forgery with a synchronizer token kept in the
## signed session. Each unsafe request (not `GET`, `HEAD`, `OPTIONS` or `TRACE`) must
## send the token back. A new session gets a new token.
##
## Put the middleware after `Serve.edge`, which refuses the writes that browsers mark as
## cross-site:
##
## ```roc
## # At startup, in the app's context:
## #   session = Session.config(keys), csrf = Csrf.config(session)
##
## app = App.new(actions) |> App.with_layer(Serve.edge(Edge.defaults).then(Csrf.middleware(|ctx| ctx.csrf)))
##
## edit_form! = |req, ctx| {
##     (token, session) = Csrf.token(req, Session.load(req, ctx.session), ctx.csrf)?
##     page = Html.form([Attr.method("post"), Attr.action("/profile")], [Csrf.hidden_input(token), ...])
##     Session.save(Html.response(page), session, ctx.session)   # keeps the token
## }
## ```
##
## Scripts send the token in the `X-CSRF-Token` header, for example with
## `Htmx.headers([(Csrf.header_name, token.to_str())])`. Forms send the `_csrf` field;
## multipart forms must use the header.
##
## The token on the page is masked with a new pad for each request, so a compression
## side channel (BREACH) cannot find it.
##
## Exempt only paths that authenticate without cookies, such as an API with bearer
## tokens. Never exempt a route that relies on the session.
Csrf :: [].{

	## Where tokens are kept, and the path prefixes that need none. Build one with
	## `Csrf.config`.
	Config : {
		session : Session.Config,
		exempt : List(PathPrefix),
	}

	## A masked token. Only `token` and `submitted` make one, so a string cannot take
	## its place by mistake.
	Token :: Str.{

		to_str : Token -> Str
		to_str = |Token.(text)| text
	}

	field_name : Str
	field_name = "_csrf"

	header_name : Str
	header_name = "X-CSRF-Token"

	## Settings for sessions stored with `session_config`, with no exempt paths:
	##
	## ```roc
	## { ..Csrf.config(session_config), exempt: ["/api", "/webhooks"] }
	## ```
	config : Session.Config -> Config
	config = |session_config| { session: session_config, exempt: [] }

	## The token for a form or page, and the session holding its secret, which must be
	## saved with the response. The secret is an HMAC of the request's nonce under the
	## app's key, created on the first call for a session.
	##
	## The server adapter sets the nonce. One under 16 bytes gives `MissingNonce`. Tests
	## set it with `Req.with_nonce`.
	token : Req, Session, Config -> Try((Token, Session), [MissingNonce])
	token = |req, session, cfg| {
		nonce = req.nonce()
		if nonce.len() < 16 {
			return Err(MissingNonce)
		}
		keys = cfg.session.keys
		(raw, updated) =
			match stored_token(session) {
				Ok(existing) => (existing, session)
				Err(_) => {
					fresh = keys.sign("rook.csrf", nonce).to_bytes()
					(fresh, session.insert(session_key, Codec.base64url_encode(fresh)))
				}
			}
		pad = keys.sign("rook.csrf.mask", nonce).to_bytes()
		Ok((Token.(Codec.base64url_encode(pad.concat(xor_bytes(pad, raw)))), updated))
	}

	hidden_input : Token -> Html
	hidden_input = |csrf_token|
		Html.input([Attr.type_("hidden"), Attr.name(field_name), Attr.value(csrf_token.to_str())])

	## The token that a request sent, unchecked: from the `X-CSRF-Token` header, or else
	## the `_csrf` form field.
	submitted : Req -> Try(Token, [Missing])
	submitted = |req| Submitted.value(req, header_name, field_name).map_ok(|value| Token.(value))

	## Check the session token for unsafe methods, without exemptions. `check` handles
	## those.
	verify : Req, Session -> Try({}, [Forbidden])
	verify = |req, session|
		if Middleware.is_safe_method(req) {
			Ok({})
		} else {
			match (stored_token(session), submitted(req)) {
				(Ok(expected), Ok(sent)) =>
					if (token_matches(sent.to_str(), expected)) Ok({}) else Err(Forbidden)
				_ => Err(Forbidden)
			}
		}

	## Everything `middleware` checks, as a pure function. The edge checks `Origin` and
	## `Sec-Fetch-Site`.
	check : Req, Config -> Try({}, [Forbidden])
	check = |req, cfg|
		if Middleware.is_safe_method(req) or cfg.exempt.any(|prefix| prefix.covers(req.path())) {
			Ok({})
		} else {
			verify(req, Session.load(req, cfg.session))
		}

	## Answer 403 to every request that fails `check`. The config comes from the context
	## because its secret is read at startup.
	middleware : (ctx -> Config) -> Layer(ctx, ctx)
	middleware = |config_of| Layer.new(
		|next!| |req, ctx|
			match check(req, config_of(ctx)) {
				Ok(_) => next!(req, ctx)
				Err(_) => App.error_response(req, Forbidden)
			},
	)
}

session_key : Str
session_key = "_csrf"

stored_token : Session -> Try(List(U8), [Missing])
stored_token = |session|
	match session.get(session_key) {
		Ok(text) =>
			match Codec.base64url_decode(text) {
				Ok(bytes) => if (bytes.len() == 32) Ok(bytes) else Err(Missing)
				Err(_) => Err(Missing)
			}

		Err(_) => Err(Missing)
	}

token_matches : Str, List(U8) -> Bool
token_matches = |submitted, expected|
	if submitted.count_utf8_bytes() > 128 {
		Bool.False
	} else {
		match Codec.base64url_decode(submitted) {
			Ok(bytes) =>
				if bytes.len() == 64 {
					{ before: pad, others: masked } = bytes.split_at(32)
					Codec.constant_time_eq(xor_bytes(pad, masked), expected)
				} else {
					Bool.False
				}

			Err(_) => Bool.False
		}
	}

xor_bytes : List(U8), List(U8) -> List(U8)
xor_bytes = |a, b| List.map2(a, b, |x, y| x.bitwise_xor(y))

test_secret : Secret
test_secret = "an example secret of 32+ bytes!!"

test_config : Csrf.Config
test_config = Csrf.config(Session.config(KeyRing.single(test_secret)))

nonce_a : List(U8)
nonce_a = List.repeat(0xA1, 32)

nonce_b : List(U8)
nonce_b = List.repeat(0xB2, 32)

issue : Session, List(U8) -> (Str, Session)
issue = |session, nonce|
	match Csrf.token(Req.get("/form").with_nonce(nonce), session, test_config) {
		Ok((csrf_token, updated)) => (csrf_token.to_str(), updated)
		Err(_) => ("", Session.empty())
	}

issue_token : List(U8) -> Csrf.Token
issue_token = |nonce|
	match Csrf.token(Req.get("/form").with_nonce(nonce), Session.empty(), test_config) {
		Ok((csrf_token, _)) => csrf_token
		Err(_) => crash "Csrf tests: the nonce is long enough"
	}

session_cookie : Session -> Str
session_cookie = |session|
	match Session.save(Res.text(""), session, test_config.session) {
		Ok(res) =>
			match res.header("Set-Cookie") {
				Ok(header) => ((header.split_first(";") ?? { before: "", after: "" }).before.split_first("=") ?? { before: "", after: "" }).after
				Err(_) => ""
			}

		Err(_) => ""
	}

expect Csrf.token(Req.get("/"), Session.empty(), test_config).is_err()
expect Csrf.token(Req.get("/").with_nonce(List.repeat(1, 15)), Session.empty(), test_config).is_err()

expect
	match Csrf.token(Req.get("/"), Session.empty(), test_config) {
		Err(MissingNonce) => Bool.True
		Ok(_) => Bool.False
	}

expect {
	(csrf_token, session) = issue(Session.empty(), nonce_a)
	csrf_token.count_utf8_bytes() == 86 and (session.get("_csrf") ?? "").count_utf8_bytes() == 43
}

expect {
	(first, session) = issue(Session.empty(), nonce_a)
	(second, same_session) = issue(session, nonce_b)
	(again, _) = issue(session, nonce_a)
	first != second and first == again and same_session.to_list() == session.to_list()
}

expect {
	(csrf_token, session) = issue(Session.empty(), nonce_a)
	!csrf_token.contains(session.get("_csrf") ?? "missing")
}

expect {
	(_, one) = issue(Session.empty(), nonce_a)
	(_, two) = issue(Session.empty(), nonce_b)
	one.get("_csrf") != two.get("_csrf")
}

expect {
	csrf_token = issue_token(nonce_a)
	Html.render(Csrf.hidden_input(csrf_token)) == "<input type=\"hidden\" name=\"_csrf\" value=\"${csrf_token.to_str()}\">"
}

expect {
	forged = Req.post("/").with_header("X-CSRF-Token", "\"><script>alert('x')</script>&")
	match Csrf.submitted(forged) {
		Ok(sent) => Html.render(Csrf.hidden_input(sent)) == "<input type=\"hidden\" name=\"_csrf\" value=\"&quot;&gt;&lt;script&gt;alert(&#39;x&#39;)&lt;/script&gt;&amp;\">"
		Err(_) => Bool.False
	}
}

expect {
	csrf_token = issue_token(nonce_a)
	text = csrf_token.to_str()
	from_header = Csrf.submitted(Req.post("/").with_header("x-csrf-token", " ${text} ")).map_ok(|sent| sent.to_str())
	from_form = Csrf.submitted(Req.post("/").with_form([("name", "Ann"), ("_csrf", text)])).map_ok(|sent| sent.to_str())
	both = Csrf.submitted(Req.post("/").with_header("X-CSRF-Token", "from-header").with_form([("_csrf", text)])).map_ok(|sent| sent.to_str())
	from_header == Ok(text) and from_form == Ok(text) and both == Ok("from-header")
}

expect Csrf.submitted(Req.post("/").with_form([("name", "Ann")])).is_err()
expect Csrf.submitted(Req.post("/").with_text("_csrf=abc")).is_err()
expect Csrf.submitted(Req.post("/").with_body("{\"_csrf\":\"abc\"}".to_utf8()).with_header("Content-Type", "application/json")).is_err()
expect Csrf.submitted(Req.get("/")).map_ok(|sent| sent.to_str()) == Err(Missing)
expect Csrf.field_name == "_csrf" and Csrf.header_name == "X-CSRF-Token"

expect Csrf.verify(Req.new(TRACE, "/"), Session.empty()) == Ok({})
expect Csrf.verify(Req.get("/"), Session.empty()) == Ok({})
expect Csrf.verify(Req.head("/"), Session.empty()) == Ok({})
expect Csrf.verify(Req.options("/"), Session.empty()) == Ok({})

expect {
	(csrf_token, session) = issue(Session.empty(), nonce_a)
	Csrf.verify(Req.post("/profile").with_form([("name", "Ann"), ("_csrf", csrf_token)]), session) == Ok({})
		and Csrf.verify(Req.post("/profile").with_header("X-CSRF-Token", csrf_token), session) == Ok({})
		and Csrf.verify(Req.post("/profile").with_header("x-csrf-token", " ${csrf_token} "), session) == Ok({})
		and Csrf.verify(Req.put("/profile").with_header("X-CSRF-Token", csrf_token), session) == Ok({})
		and Csrf.verify(Req.delete("/profile").with_header("X-CSRF-Token", csrf_token), session) == Ok({})
}

expect {
	(first, session) = issue(Session.empty(), nonce_a)
	(second, _) = issue(session, nonce_b)
	Csrf.verify(Req.post("/").with_header("X-CSRF-Token", first), session) == Ok({}) and Csrf.verify(Req.post("/").with_header("X-CSRF-Token", second), session) == Ok({})
}

expect {
	(_, session) = issue(Session.empty(), nonce_a)
	[Req.post("/"), Req.put("/"), Req.patch("/"), Req.delete("/"), Req.new(Unknown("PURGE"), "/"), Req.new(Unknown("get"), "/"), Req.new(CONNECT, "/")]
		.all(|req| Csrf.verify(req, session) == Err(Forbidden))
}

expect {
	(_, mine) = issue(Session.empty(), nonce_a)
	(theirs, _) = issue(Session.empty(), nonce_b)
	Csrf.verify(Req.post("/").with_header("X-CSRF-Token", theirs), mine) == Err(Forbidden)
}

expect {
	(csrf_token, session) = issue(Session.empty(), nonce_a)
	Csrf.verify(Req.post("/").with_header("X-CSRF-Token", csrf_token), session.clear()) == Err(Forbidden)
		and Csrf.verify(Req.post("/").with_header("X-CSRF-Token", csrf_token), Session.empty()) == Err(Forbidden)
}

expect {
	(csrf_token, session) = issue(Session.empty(), nonce_a)
	raw = session.get("_csrf") ?? ""
	bytes = csrf_token.to_utf8()
	changed = Str.from_utf8_lossy(bytes.update(40, |b| if (b == 'A') 'B' else 'A') ?? bytes)
	truncated = Str.from_utf8_lossy(bytes.drop_last(1))
	padded_pad = Codec.base64url_encode(List.repeat(0, 32).concat(Codec.base64url_decode(raw) ?? []))
	["", raw, changed, truncated, "${csrf_token}A", "${csrf_token}AAAA", Str.repeat("A", 86), Str.repeat("A", 10_000), "not a token"]
		.all(|bad| Csrf.verify(Req.post("/").with_header("X-CSRF-Token", bad), session) == Err(Forbidden))
		and changed != csrf_token
		and Csrf.verify(Req.post("/").with_header("X-CSRF-Token", padded_pad), session) == Ok({})
}

expect {
	(csrf_token, session) = issue(Session.empty(), nonce_a)
	Csrf.verify(Req.post("/").with_header("X-CSRF-Token", "wrong").with_form([("_csrf", csrf_token)]), session) == Err(Forbidden)
		and Csrf.verify(Req.post("/").with_text("_csrf=${csrf_token}"), session) == Err(Forbidden)
		and Csrf.verify(Req.post("/").with_body("{\"_csrf\":\"${csrf_token}\"}".to_utf8()).with_header("Content-Type", "application/json"), session) == Err(Forbidden)
		and Csrf.verify(Req.post("/").with_form([("other", csrf_token)]), session) == Err(Forbidden)
		and Csrf.verify(Req.post("/").with_body([0xFF]).with_header("Content-Type", "application/x-www-form-urlencoded"), session) == Err(Forbidden)
}

expect {
	(csrf_token, session) = issue(Session.load(Req.get("/").with_time(Instant.from_unix_seconds(100)), test_config.session), nonce_a)
	cookie = session_cookie(session)
	with_token = Req.post("/profile").with_time(Instant.from_unix_seconds(101)).with_cookie("session", cookie).with_form([("_csrf", csrf_token)])
	without_token = Req.post("/profile").with_time(Instant.from_unix_seconds(101)).with_cookie("session", cookie).with_form([("name", "x")])
	no_cookie = Req.post("/profile").with_form([("_csrf", csrf_token)])
	Csrf.check(with_token, test_config) == Ok({})
		and Csrf.check(without_token, test_config) == Err(Forbidden)
		and Csrf.check(no_cookie, test_config) == Err(Forbidden)
		and Csrf.check(Req.get("/profile"), test_config) == Ok({})
}

expect {
	cfg = { ..test_config, exempt: ["/api"] }
	Csrf.check(Req.post("/api/hooks"), cfg) == Ok({})
		and Csrf.check(Req.post("/api"), cfg) == Ok({})
		and Csrf.check(Req.post("/apix"), cfg) == Err(Forbidden)
		and Csrf.check(Req.post("/profile"), cfg) == Err(Forbidden)
}

expect {
	(csrf_token, session) = issue(Session.load(Req.get("/").with_time(Instant.from_unix_seconds(100)), test_config.session), nonce_a)
	base = Req.post("/profile").with_time(Instant.from_unix_seconds(101)).with_cookie("session", session_cookie(session)).with_header("X-CSRF-Token", csrf_token).with_header("Host", "app.example.com")
	cross = base.with_header("Sec-Fetch-Site", "cross-site").with_header("Origin", "https://evil.example")
	Csrf.check(base, test_config) == Ok({})
		and Csrf.check(cross, test_config) == Ok({})
		and Middleware.is_cross_site([], cross)
		and !Middleware.is_cross_site([], base)
		and Csrf.check(Req.post("/profile").with_header("Origin", "https://admin.example.com"), test_config) == Err(Forbidden)
}

expect {
	cross = Req.post("/profile").with_header("Sec-Fetch-Site", "cross-site")
	Csrf.check(cross, { ..test_config, exempt: ["/profile"] }) == Ok({}) and Csrf.check(cross, test_config) == Err(Forbidden)
}

expect {
	from_env = |value| { ..test_config, exempt: value.split_on(",").keep_oks(PathPrefix.parse) }
	cross = Req.post("/profile").with_header("Sec-Fetch-Site", "cross-site")
	Csrf.check(cross, from_env("")) == Err(Forbidden)
		and Csrf.check(cross, from_env(" ,api")) == Err(Forbidden)
		and Csrf.check(cross, from_env("/api,/profile")) == Ok({})
}
