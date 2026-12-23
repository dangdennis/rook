import Codec
import Cookie
import CookieName
import CookieValue
import Duration
import Instant
import KeyRing
import PathPrefix
import Req
import Res
import Secret

## Store string values and flash messages in a signed cookie. Anyone who holds the
## cookie can read it, so keep secrets elsewhere. To revoke a copied cookie before it
## expires, check a server-side session id on each request.
##
## ```roc
## session = Session.load(req, config).clear()
##     .insert("user_id", user.id.to_str())
##     .flash({ kind: "notice", message: "Welcome back!" })
## Session.save(Res.redirect("/"), session, config)
## ```
##
## Call `save` on every response after `load`. An invalid or expired cookie loads as
## empty. Saving renews active sessions, removes stale cookies and refuses values that
## do not fit in 4 KB.
Session :: {
	data : Dict(Str, Str),
	flashes : List((Str, Str)),
	had_cookie : Bool,
	now : Try(Instant, [NoClock]),
}.{
	to_inspect : Session -> Str
	to_inspect = |_| "Session(<redacted>)"

	## How sessions are stored and signed. Build one with `Session.config`.
	##
	## `Sliding` counts from the last save. `BrowserSession` sends no `Max-Age`, but the
	## server still enforces `server_max`. A lifetime of zero or less compiles, but
	## every `save` then fails with `InvalidCookie`.
	Config : {
		cookie_name : CookieName,
		keys : KeyRing,
		lifetime : [Sliding(Duration), BrowserSession({ server_max : Duration })],
		secure : Bool,
		same_site : [Strict, Lax, None],
		path : PathPrefix,
	}

	## Secure defaults: the cookie `session` on `/`, kept for 14 days:
	##
	## ```roc
	## dev = { ..Session.config(keys), secure: Bool.False }   # plain-HTTP development
	## hardened = { ..Session.config(keys), cookie_name: "__Host-session" }
	## until_closed = { ..Session.config(keys), lifetime: BrowserSession({ server_max: Duration.hours(12) }) }
	## ```
	##
	## A `__Host-` name stops a sibling subdomain from planting its own session cookie.
	config : KeyRing -> Config
	config = |keys| {
		cookie_name: "session",
		keys,
		lifetime: Sliding(Duration.days(14)),
		secure: Bool.True,
		same_site: Lax,
		path: "/",
	}

	## How long the server accepts a session after its last save, for a store that
	## expires its rows at the same time.
	server_lifetime : Config -> Duration
	server_lifetime = |cfg|
		match cfg.lifetime {
			Sliding(lasts) => lasts
			BrowserSession({ server_max }) => server_max
		}

	## A session with no request clock. To start afresh in a handler, use
	## `Session.load(req, cfg).clear()`, which keeps the request's time.
	empty : () -> Session
	empty = || { data: Dict.empty(), flashes: [], had_cookie: Bool.False, now: Err(NoClock) }

	load : Req, Config -> Session
	load = |req, cfg| {
		now = req.time()
		match req.cookie(cfg.cookie_name) {
			Ok(raw) =>
				match decode_cookie(raw, cfg, now) {
					Ok(payload) =>
						{ data: payload.d, flashes: payload.f, had_cookie: Bool.True, now }
					Err(_) => { data: Dict.empty(), flashes: [], had_cookie: Bool.True, now }
				}

			Err(_) => { data: Dict.empty(), flashes: [], had_cookie: Bool.False, now }
		}
	}

	get : Session, Str -> Try(Str, [Missing])
	get = |session, key|
		match session.data.get(key) {
			Ok(found) => Ok(found)
			Err(_) => Err(Missing)
		}

	insert : Session, Str, Str -> Session
	insert = |session, key, text|
		match session {
			Session.{ data, flashes, had_cookie, now } =>
				{ data: data.insert(key, text), flashes, had_cookie, now }
		}

	remove : Session, Str -> Session
	remove = |session, key|
		match session {
			Session.{ data, flashes, had_cookie, now } =>
				{ data: data.remove(key), flashes, had_cookie, now }
		}

	## Drop all values and flashes, as at login and logout.
	clear : Session -> Session
	clear = |session|
		{ data: Dict.empty(), flashes: [], had_cookie: session.had_cookie, now: session.now }

	to_list : Session -> List((Str, Str))
	to_list = |session| session.data.to_list()

	is_empty : Session -> Bool
	is_empty = |session| session.data.is_empty() and session.flashes.is_empty()

	## Add a message to show on a later request, such as `{ kind: "notice", message:
	## "Saved." }`. It stays until `take_flash` reads it.
	flash : Session, { kind : Str, message : Str } -> Session
	flash = |session, { kind, message }|
		match session {
			Session.{ data, flashes, had_cookie, now } =>
				{ data, flashes: flashes.append((kind, message)), had_cookie, now }
		}

	## The flash messages, oldest first, and the session without them.
	take_flash : Session -> (List((Str, Str)), Session)
	take_flash = |session|
		match session {
			Session.{ data, flashes, had_cookie, now } =>
				(flashes, { data, flashes: [], had_cookie, now })
		}

	## Re-sign an older cookie without extending its expiry or overriding a login or logout.
	rekey : Req, Res, Config -> Res
	rekey = |req, res, cfg| {
		prefix = cfg.cookie_name.to_str().concat("=")
		already_set = res.header_all("Set-Cookie").any(|line| line.starts_with(prefix))
		if !cfg.keys.is_rotating() or already_set {
			return res
		}
		raw = req.cookie(cfg.cookie_name) ?? (return res)
		now = req.time() ?? (return res)
		payload = decode_cookie(raw, cfg, Ok(now)) ?? (return res)
		expires = Instant.from_unix_seconds(payload.e)
		session = Session.{ data: payload.d, flashes: payload.f, now: Ok(now), had_cookie: True }
		value = encode_cookie(session, cfg, expires)
		if value == raw {
			return res
		}
		cookie = with_config(Cookie.new(cfg.cookie_name, value), cfg)
		updated = match cfg.lifetime {
			Sliding(_) => cookie.with_max_age(expires.since(now))
			BrowserSession(_) => cookie
		}
		res.with_cookie(updated) ?? res
	}

	## Write the session to the response's cookies.
	save : Res, Session, Config -> Try(Res, [InvalidCookie(Str)])
	save = |res, session, cfg|
		if is_empty(session) {
			if session.had_cookie {
				res.with_cookie(with_config(Cookie.delete(cfg.cookie_name), cfg))
			} else {
				Ok(res)
			}
		} else {
			limit = server_lifetime(cfg)
			if !limit.is_positive() {
				return Err(InvalidCookie("the session lifetime must be longer than zero"))
			}
			now = session.now ? |NoClock| InvalidCookie(no_clock_message)
			value = encode_cookie(session, cfg, now.plus(limit))
			cookie = with_config(Cookie.new(cfg.cookie_name, value), cfg)
			match cfg.lifetime {
				Sliding(lasts) => res.with_cookie(cookie.with_max_age(lasts))
				BrowserSession(_) => res.with_cookie(cookie)
			}
		}
}

## The cookie's JSON: data, flashes and expiry in Unix seconds. One-letter names keep
## the cookie small.
Payload : { d : Dict(Str, Str), f : List((Str, Str)), e : I64 }

version : Str
version = "v1"

with_config : Cookie, Session.Config -> Cookie
with_config = |cookie, cfg| {
	placed = cookie.with_path(cfg.path).with_same_site(cfg.same_site)
	if (cfg.secure) placed else placed.allow_http()
}

encode_cookie : Session, Session.Config, Instant -> Str
encode_cookie = |session, cfg, expires| {
	payload : Payload
	payload = { d: session.data, f: session.flashes, e: expires.to_unix_seconds() }
	json =
		match Json.to_str_try(payload) {
			Ok(text) => text
			Err(_) => crash "Session.save: strings always encode as JSON"
		}
	CookieValue.sign(cfg.keys, Session, cfg.cookie_name, { prefix: version, text: json })
}

no_clock_message = "a session needs the request time (Req.with_time) to set its expiry"

decode_cookie : Str, Session.Config, Try(Instant, [NoClock]) -> Try(Payload, [Invalid])
decode_cookie = |raw, cfg, clock| {
	now = clock ? |_| Invalid
	{ prefix, payload: encoded } =
		CookieValue.verify(cfg.keys, Session, cfg.cookie_name, raw) ? |_| Invalid
	if prefix != version {
		return Err(Invalid)
	}
	text = CookieValue.decode(encoded) ? |_| Invalid
	# The MAC verified, so this is what `encode_cookie` wrote: trusted, and bounded by
	# the cookie size limit.
	parsed : Try(Payload, _)
	parsed = Json.parse(text)
	payload = parsed.map_err(|_| Invalid)?
	expires = Instant.from_unix_seconds(payload.e)
	if now < expires and now.plus(Session.server_lifetime(cfg)) >= expires {
		Ok(payload)
	} else {
		Err(Invalid)
	}
}

test_secret : Secret
test_secret = "an example secret of 32+ bytes!!"

other_secret : Secret
other_secret = "another example secret, 32 bytes"

test_config : Session.Config
test_config = Session.config(KeyRing.single(test_secret))

saved_headers : Session, Session.Config -> List(Str)
saved_headers = |session, cfg|
	match Session.save(Res.text("page"), session, cfg) {
		Ok(res) => res.header_all("Set-Cookie")
		Err(_) => ["failed"]
	}

next_request : List(Str) -> Req
next_request = |headers|
	headers.fold(
		Req.get("/").with_time(start),
		|req, header| {
			pair = (header.split_first(";") ?? { before: header, after: "" }).before
			match pair.split_first("=") {
				Ok({ before, after }) =>
					match CookieName.parse(before) {
						Ok(cookie_name) if !header.contains("Max-Age=0") => req.with_cookie(cookie_name, after)
						_ => req
					}

				Err(_) => req
			}
		},
	)

round_trip : Session, Session.Config -> Session
round_trip = |session, cfg| Session.load(next_request(saved_headers(session, cfg)), cfg)

cookie_value : Session -> Str
cookie_value = |session|
	match saved_headers(session, test_config).first() {
		Ok(header) => ((header.split_first(";") ?? { before: "", after: "" }).before.split_first("=") ?? { before: "", after: "" }).after
		Err(_) => ""
	}

forge : Str, Str -> Str
forge = |cookie_name, signed_part| {
	mac = Secret.sign(test_secret, "rook.session", Secret.framed(cookie_name, signed_part.to_utf8()))
	"${signed_part}.${mac.to_base64url()}"
}

fresh : Session
fresh = Session.load(Req.get("/").with_time(start), test_config)

expect Str.inspect({ value: Session.empty().insert("token", "fixture") }) == "{ value: Session(<redacted>) }"

expect test_config.cookie_name == "session"
expect Session.server_lifetime(test_config) == Duration.seconds(1_209_600) and test_config.secure
expect test_config.same_site == Lax and test_config.path == "/"
expect !Str.inspect(test_config).contains("example")

expect Session.empty().is_empty() and Session.empty().to_list() == []

expect {
	session = fresh.insert("user_id", "42").insert("theme", "dark").insert("user_id", "7")
	session.get("user_id") == Ok("7") and session.get("theme") == Ok("dark") and session.get("missing") == Err(Missing) and session.to_list().len() == 2
}

expect fresh.insert("a", "1").remove("a").is_empty()
expect fresh.insert("a", "1").remove("nope").get("a") == Ok("1")
expect fresh.insert("a", "1").flash({ kind: "notice", message: "hi" }).clear().is_empty()
expect !fresh.flash({ kind: "notice", message: "hi" }).is_empty()

expect {
	(flashes, rest) = fresh.insert("a", "1").flash({ kind: "notice", message: "Saved" }).flash({ kind: "error", message: "But slowly" }).take_flash()
	flashes == [("notice", "Saved"), ("error", "But slowly")] and rest.get("a") == Ok("1") and rest.take_flash().0 == []
}

expect saved_headers(Session.empty(), test_config) == []
expect saved_headers(Session.load(Req.get("/"), test_config), test_config) == []

expect {
	headers = saved_headers(fresh.insert("user_id", "42"), test_config)
	match headers {
		[header] => header.starts_with("session=v1.") and header.ends_with("; Path=/; Max-Age=1209600; Secure; HttpOnly; SameSite=Lax")
		_ => Bool.False
	}
}

expect {
	cfg = { ..test_config, cookie_name: "__Host-sid", secure: Bool.True, same_site: Strict, lifetime: BrowserSession({ server_max: Duration.hours(12) }) }
	match saved_headers(fresh.insert("a", "1"), cfg) {
		[header] => header.starts_with("__Host-sid=v1.") and header.ends_with("; Path=/; Secure; HttpOnly; SameSite=Strict")
		_ => Bool.False
	}
}

expect {
	cfg = { ..test_config, secure: Bool.False, path: "/app" }
	match saved_headers(fresh.insert("a", "1"), cfg) {
		[header] => header.ends_with("; Path=/app; Max-Age=1209600; HttpOnly; SameSite=Lax")
		_ => Bool.False
	}
}

expect cookie_value(fresh.insert("a", "1")) == "v1.eyJkIjp7ImEiOiIxIn0sImUiOjE4MDEyMDk2MDAsImYiOltdfQ.H-MhiqZQZMU3IvdiHgNSiv7W5J8mQsjQK1UGISxHDAA"

expect {
	loaded = round_trip(fresh.insert("user_id", "42").insert("theme", "dark"), test_config)
	loaded.get("user_id") == Ok("42") and loaded.get("theme") == Ok("dark") and loaded.to_list().len() == 2
}

expect {
	nasty = "a; b=c, \"d\" \\ é 😀 \r\n\t\u(0) </script> %00 +"
	loaded = round_trip(fresh.insert(nasty, nasty).insert("", ""), test_config)
	loaded.get(nasty) == Ok(nasty) and loaded.get("") == Ok("")
}

expect {
	after_post = round_trip(fresh.insert("user_id", "1").flash({ kind: "notice", message: "Saved" }), test_config)
	(flashes, shown) = after_post.take_flash()
	next = round_trip(shown, test_config)
	flashes == [("notice", "Saved")] and next.take_flash().0 == [] and next.get("user_id") == Ok("1")
}

expect {
	stored = round_trip(fresh.flash({ kind: "error", message: "Wrong password" }), test_config)
	(flashes, emptied) = stored.take_flash()
	headers = saved_headers(emptied, test_config)
	flashes == [("error", "Wrong password")] and headers.len() == 1 and (headers.first() ?? "").contains("Max-Age=0")
}

expect {
	stored = round_trip(fresh.insert("user_id", "42"), test_config)
	saved_headers(stored.clear(), test_config) == ["session=; Path=/; Max-Age=0; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Secure; HttpOnly; SameSite=Lax"]
}

expect {
	stored = round_trip(fresh.insert("user_id", "42"), test_config)
	(saved_headers(stored, test_config).first() ?? "").contains("Max-Age=1209600")
}

expect round_trip(fresh.insert("a", "1"), { ..test_config, cookie_name: "sid" }).get("a") == Ok("1")

expect {
	value = cookie_value(fresh.insert("user_id", "42"))
	signature = (value.split_last(".") ?? { before: "", after: "" }).after
	forged_payload = "v1.${Codec.base64url_encode("{\"d\":{\"user_id\":\"1\"},\"e\":1801209600,\"f\":[]}".to_utf8())}"
	loaded = Session.load(Req.get("/").with_time(start).with_cookie("session", "${forged_payload}.${signature}"), test_config)
	loaded.is_empty() and (saved_headers(loaded, test_config).first() ?? "").contains("Max-Age=0")
}

expect {
	value = cookie_value(fresh.insert("role", "user"))
	bytes = value.to_utf8()
	List.from_iter((0.U64).until(bytes.len())).all(
		|i| {
			flipped = bytes.update(i, |b| if (b == 'A') 'B' else 'A') ?? bytes
			tampered = Str.from_utf8_lossy(flipped)
			tampered == value or Session.load(Req.get("/").with_time(start).with_cookie("session", tampered), test_config).is_empty()
		},
	)
}

expect {
	value = cookie_value(fresh.insert("user_id", "42"))
	Session.load(Req.get("/").with_time(start).with_cookie("other", value), { ..test_config, cookie_name: "other" }).is_empty()
}

expect {
	value = cookie_value(fresh.insert("user_id", "42"))
	Session.load(Req.get("/").with_time(start).with_cookie("session", value), Session.config(KeyRing.single(other_secret))).is_empty()
}

expect {
	signed = Cookie.signed("session", "{\"d\":{\"user_id\":\"1\"},\"e\":1801209600,\"f\":[]}", test_config.keys, { now: start, lasts: Duration.days(1) }).value()
	Session.load(Req.get("/").with_time(start).with_cookie("session", signed), test_config).is_empty()
}

expect {
	unknown_version = forge("session", "v2.${Codec.base64url_encode("{\"d\":{},\"e\":1801209600,\"f\":[]}".to_utf8())}")
	not_json = forge("session", "v1.${Codec.base64url_encode("not json".to_utf8())}")
	wrong_shape = forge("session", "v1.${Codec.base64url_encode("{\"d\":[1,2],\"e\":1801209600,\"f\":[]}".to_utf8())}")
	not_base64 = forge("session", "v1.***")
	bad_utf8 = forge("session", "v1.${Codec.base64url_encode([0xFF, 0xFE])}")
	[unknown_version, not_json, wrong_shape, not_base64, bad_utf8].all(|value| Session.load(Req.get("/").with_time(start).with_cookie("session", value), test_config).is_empty())
}

expect {
	value = forge("session", "v1.${Codec.base64url_encode("{\"d\":{\"x\":\"y\"},\"f\":[]}".to_utf8())}")
	Session.load(Req.get("/").with_time(start).with_cookie("session", value), test_config).is_empty()
}

expect {
	value = forge("session", "v1.${Codec.base64url_encode("{\"d\":{\"x\":\"y\"},\"e\":1801209600,\"f\":[]}".to_utf8())}")
	Session.load(Req.get("/").with_time(start).with_cookie("session", value), test_config).get("x") == Ok("y")
}

expect
	["", ".", "v1.", "v1..", "v1.e30.", "garbage", Str.repeat("A", 5000), Str.repeat(".", 100)]
		.all(|value| Session.load(Req.get("/").with_time(start).with_cookie("session", value), test_config).is_empty())

expect Session.load(Req.get("/").with_time(start).with_cookie("session", "garbage"), test_config).had_cookie
expect !Session.load(Req.get("/").with_time(start).with_cookie("other", "x"), test_config).had_cookie

day : Duration
day = Duration.days(1)

start : Instant
start = Instant.from_unix_seconds(1_800_000_000)

aged : Session.Config, Instant, Instant -> Session
aged = |cfg, time, later| {
	signed_in = Session.load(Req.get("/").with_time(time), cfg).insert("user_id", "42")
	Session.load(next_request(saved_headers(signed_in, cfg)).with_time(later), cfg)
}

expect aged(test_config, start, start.plus(day.times(13))).get("user_id") == Ok("42")
expect aged(test_config, start, start.plus(day.times(14)).minus(Duration.seconds(1))).get("user_id") == Ok("42")
expect aged(test_config, start, start.plus(day.times(14))).is_empty()
expect aged(test_config, start, start.plus(day.times(4_000))).is_empty()

expect {
	expired = aged(test_config, start, start.plus(day.times(15)))
	expired.is_empty() and (saved_headers(expired, test_config).first() ?? "").contains("Max-Age=0")
}

expect {
	first = Session.load(Req.get("/").with_time(start), test_config).insert("user_id", "42")
	renewed = Session.load(next_request(saved_headers(first, test_config)).with_time(start.plus(day.times(10))), test_config)
	again = Session.load(next_request(saved_headers(renewed, test_config)).with_time(start.plus(day.times(20))), test_config)
	renewed.get("user_id") == Ok("42") and again.get("user_id") == Ok("42")
}

expect {
	value = cookie_value(Session.load(Req.get("/").with_time(start), test_config).insert("a", "1"))
	payload = ((value.split_first(".") ?? { before: "", after: "" }).after.split_first(".") ?? { before: "", after: "" }).before
	Str.from_utf8_lossy(Codec.base64url_decode(payload) ?? []) == "{\"d\":{\"a\":\"1\"},\"e\":1801209600,\"f\":[]}"
}

expect {
	signed_in = Session.load(Req.get("/").with_time(start), test_config).insert("a", "1").clear().insert("user_id", "7")
	Session.load(next_request(saved_headers(signed_in, test_config)).with_time(start.plus(day.times(15))), test_config).is_empty()
}

expect {
	browser = { ..test_config, lifetime: BrowserSession({ server_max: Duration.hours(12) }) }
	aged(browser, start, start.plus(Duration.hours(11))).get("user_id") == Ok("42")
		and aged(browser, start, start.plus(Duration.hours(12))).is_empty()
		and aged(browser, start, start.plus(day.times(4_000))).is_empty()
}

expect {
	browser = { ..test_config, lifetime: BrowserSession({ server_max: Duration.hours(12) }) }
	value = cookie_value(fresh.insert("user_id", "42"))
	Session.load(Req.get("/").with_time(start).with_cookie("session", value), browser).is_empty()
}

expect Session.server_lifetime({ ..test_config, lifetime: BrowserSession({ server_max: Duration.hours(12) }) }) == Duration.hours(12)

expect {
	[Sliding(Duration.zero), Sliding(Duration.seconds(-1)), BrowserSession({ server_max: Duration.zero })]
		.all(
			|lifetime|
				match Session.save(Res.text(""), fresh.insert("user_id", "42"), { ..test_config, lifetime }) {
					Err(InvalidCookie(message)) => message.contains("longer than zero")
					Ok(_) => Bool.False
				},
		)
}

expect {
	zero = { ..test_config, lifetime: Sliding(Duration.seconds(0)) }
	value = cookie_value(fresh.insert("user_id", "42"))
	Session.load(Req.get("/").with_time(start).with_cookie("session", value), zero).is_empty()
}

expect Session.save(Res.text(""), Session.empty().insert("user_id", "42"), test_config).is_err()
expect aged(test_config, start, start).get("user_id") == Ok("42")

expect {
	signed_in = Session.load(Req.get("/").with_time(start), test_config).insert("user_id", "42")
	Session.load(Req.get("/").with_cookie("session", cookie_value(signed_in)), test_config).is_empty()
}

expect aged({ ..test_config, lifetime: Sliding(day.times(365)) }, start, start.plus(day.times(364))).get("user_id") == Ok("42")

expect {
	big = fresh.insert("blob", Str.repeat("x", 4000))
	match Session.save(Res.text(""), big, test_config) {
		Err(InvalidCookie(message)) => message.contains("4096")
		Ok(_) => Bool.False
	}
}

expect CookieName.parse("bad name").map_ok(|cookie_name| Session.save(Res.text(""), fresh.insert("a", "1"), { ..test_config, cookie_name })).is_err()
expect Session.save(Res.text(""), fresh.insert("a", "1"), { ..test_config, cookie_name: "__Host-sid", secure: Bool.False }).is_err()

expect {
	match CookieName.parse("sid") {
		Ok(cookie_name) => round_trip(fresh.insert("a", "1"), { ..test_config, cookie_name }).get("a") == Ok("1")
		Err(_) => Bool.False
	}
}

expect Session.save(Res.text(""), fresh.insert("a", "1"), { ..test_config, secure: Bool.False, same_site: None }).is_err()

expect {
	rotated = Session.config(KeyRing.new({ current: other_secret, previous: [test_secret] }))
	retired = Session.config(KeyRing.single(other_secret))
	req = next_request(saved_headers(fresh.insert("id", "reader"), test_config)).with_time(start.plus(Duration.days(1)))
	response = Session.rekey(req, Res.text("ok"), rotated)
	headers = response.header_all("Set-Cookie")
	next = next_request(headers)
	Session.load(req, rotated).get("id") == Ok("reader") and
		Session.load(req, retired).is_empty() and
			Session.load(next, retired).get("id") == Ok("reader") and
				Session.load(next, test_config).is_empty() and
					Session.load(next.with_time(start.plus(Duration.days(14))), rotated).is_empty() and
						Session.rekey(next, Res.text("ok"), rotated).header_all("Set-Cookie").is_empty()
}

expect {
	signed_in = fresh.insert("user_id", "42")
	signed_out = round_trip(signed_in, test_config).clear()
	[signed_in, signed_out].all(
		|session| match Session.save(Res.redirect("/").immutable(), session, test_config) {
			Err(_) => Bool.False
			Ok(res) => res.header("Set-Cookie").is_ok() and res.header_all("Cache-Control") == ["no-store"]
		},
	)
}
