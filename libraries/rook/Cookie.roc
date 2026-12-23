import Decimal
import Codec
import CookieName
import CookieValue
import Duration
import Instant
import KeyRing
import PathPrefix
import Req
import Secret

## Cookies default to `Path=/`, `Secure`, `HttpOnly` and `SameSite=Lax`.
## Use `allow_http()` only for deployments over plain HTTP.
##
## ```roc
## theme = Cookie.new("theme", "dark").with_max_age(Duration.days(365))
## res = Res.redirect("/").with_cookie(theme)?
## ```
##
## Use `encoded` and `read_encoded` for arbitrary text, or `signed` and `read_signed`
## for integrity and expiry. To delete a cookie, repeat its path and domain.
##
## `to_header` and `Res.with_cookie` return `InvalidCookie` for unsafe values, more than
## 4096 bytes of name and value, or attributes that browsers refuse, such as
## `SameSite=None` without `Secure`.
Cookie :: {
	name : CookieName,
	value : Str,
	path : PathPrefix,
	domain : [HostOnly, Domain(Str)],
	max_age : [NoMaxAge, MaxAge(U64)],
	expires : [NoExpires, UnixEpoch],
	secure : Bool,
	http_only : Bool,
	same_site : [Strict, Lax, None],
	partitioned : Bool,
}.{
	to_inspect : Cookie -> Str
	to_inspect = |_| "Cookie(<redacted>)"

	## A session cookie for this host only.
	new : CookieName, Str -> Cookie
	new = |cookie_name, text| {
		name: cookie_name,
		value: text,
		path: "/",
		domain: HostOnly,
		max_age: NoMaxAge,
		expires: NoExpires,
		secure: Bool.True,
		http_only: Bool.True,
		same_site: Lax,
		partitioned: Bool.False,
	}

	## A cookie holding any text as base64url. Read it with `read_encoded`.
	encoded : CookieName, Str -> Cookie
	encoded = |cookie_name, text| new(cookie_name, CookieValue.encode(text))

	## Sign the name, expiry and readable value with the current key. Keep previous keys
	## in the ring during rotation.
	##
	## ```roc
	## theme = Cookie.signed("theme", "dark", keys, { now: req.time()?, lasts: Duration.days(30) })
	## ```
	signed : CookieName, Str, KeyRing, { now : Instant, lasts : Duration } -> Cookie
	signed = |cookie_name, text, keys, { now, lasts }| {
		expiry = now.plus(lasts).to_unix_millis().to_str()
		signed_value = CookieValue.sign(keys, Signed, cookie_name, { prefix: expiry, text })
		new(cookie_name, signed_value).with_max_age(lasts)
	}

	## Remove `name` from the browser. Set the Path and Domain it was created with.
	delete : CookieName -> Cookie
	delete = |cookie_name| { ..new(cookie_name, ""), max_age: MaxAge(0), expires: UnixEpoch }

	## Limit the cookie to a path and below. The default is `/`.
	with_path : Cookie, PathPrefix -> Cookie
	with_path = |cookie, cookie_path| { ..cookie, path: cookie_path }

	## Share the cookie with this domain and its subdomains.
	with_domain : Cookie, Str -> Cookie
	with_domain = |cookie, cookie_domain| { ..cookie, domain: Domain(cookie_domain) }

	## Keep the cookie for this long. Zero or less deletes it.
	with_max_age : Cookie, Duration -> Cookie
	with_max_age = |cookie, lasts| {
		seconds = lasts.to_seconds()
		{ ..cookie, max_age: MaxAge(if (seconds > 0) seconds.to_u64_wrap() else 0) }
	}

	secure : Cookie -> Cookie
	secure = |cookie| { ..cookie, secure: Bool.True }

	## Also send the cookie over plain HTTP.
	allow_http : Cookie -> Cookie
	allow_http = |cookie| { ..cookie, secure: Bool.False }

	http_only : Cookie -> Cookie
	http_only = |cookie| { ..cookie, http_only: Bool.True }

	## Let page scripts read the cookie.
	allow_scripts : Cookie -> Cookie
	allow_scripts = |cookie| { ..cookie, http_only: Bool.False }

	## `None` requires `Secure`.
	with_same_site : Cookie, [Strict, Lax, None] -> Cookie
	with_same_site = |cookie, policy| { ..cookie, same_site: policy }

	## Store a separate cookie per top-level site. Requires `Secure`.
	partitioned : Cookie -> Cookie
	partitioned = |cookie| { ..cookie, partitioned: Bool.True }

	name : Cookie -> CookieName
	name = |cookie| cookie.name

	## The value as sent, encoded or signed.
	value : Cookie -> Str
	value = |cookie| cookie.value

	to_header : Cookie -> Try(Str, [InvalidCookie(Str)])
	to_header = |cookie| {
		check_cookie(cookie)?
		Ok(render(cookie))
	}

	read_encoded : Req, CookieName -> Try(Str, [Missing, BadEncoding])
	read_encoded = |req, cookie_name| {
		raw = req.cookie(cookie_name)?
		CookieValue.decode(raw)
	}

	## Verify the signature with any key of the ring, then the signed expiry. Changing
	## `Max-Age` cannot extend it.
	##
	## ```roc
	## theme = Cookie.read_signed(req, "theme", keys) ?? "light"
	## ```
	read_signed : Req, CookieName, KeyRing -> Try(Str, [Missing, BadSignature, Expired, NoClock])
	read_signed = |req, cookie_name, keys| {
		raw = req.cookie(cookie_name)?
		{ prefix, payload } = CookieValue.verify(keys, Signed, cookie_name, raw)?
		expiry = Instant.from_unix_millis(Decimal.canonical_i64(prefix) ? |_| BadSignature)
		if req.time()? >= expiry {
			return Err(Expired)
		}
		CookieValue.decode(payload).map_err(|_| BadSignature)
	}
}

render : Cookie -> Str
render = |cookie| {
	var $parts = ["${cookie.name.to_str()}=${cookie.value}", "Path=${cookie.path.to_str()}"]
	match cookie.domain {
		Domain(domain) => {
			$parts = $parts.append("Domain=${domain}")
		}

		HostOnly => {}
	}
	match cookie.max_age {
		MaxAge(seconds) => {
			$parts = $parts.append("Max-Age=${seconds.to_str()}")
		}

		NoMaxAge => {}
	}
	match cookie.expires {
		UnixEpoch => {
			$parts = $parts.append("Expires=Thu, 01 Jan 1970 00:00:00 GMT")
		}

		NoExpires => {}
	}
	if cookie.secure {
		$parts = $parts.append("Secure")
	}
	if cookie.http_only {
		$parts = $parts.append("HttpOnly")
	}
	same_site =
		match cookie.same_site {
			Strict => "Strict"
			Lax => "Lax"
			None => "None"
		}
	$parts = $parts.append("SameSite=${same_site}")
	if cookie.partitioned {
		$parts = $parts.append("Partitioned")
	}
	Str.join_with($parts, "; ")
}

check_cookie : Cookie -> Try({}, [InvalidCookie(Str)])
check_cookie = |cookie| {
	name = cookie.name.to_str()
	label = Str.inspect(name)
	if !cookie.value.to_utf8().all(is_cookie_octet) {
		return Err(
			InvalidCookie(
				"the value of cookie ${label} has a space, `;`, `,`, `\"`, `\\`, control or non-ASCII character; use Cookie.encoded",
			),
		)
	}
	if name.count_utf8_bytes() + cookie.value.count_utf8_bytes() > CookieValue.max_bytes {
		limit = CookieValue.max_bytes.to_str()
		return Err(InvalidCookie("cookie ${label} is longer than ${limit} bytes; browsers drop it"))
	}
	if !is_attribute_value(cookie.path.to_str()) {
		return Err(InvalidCookie("the Path of cookie ${label} must have no `;` or non-ASCII characters"))
	}
	if !is_valid_domain(cookie.domain) {
		return Err(InvalidCookie("the Domain of cookie ${label} may only have letters, digits, `-` and `.`"))
	}
	if !cookie.secure and cookie.same_site == None {
		return Err(InvalidCookie("cookie ${label} has SameSite=None, which browsers accept only with Secure"))
	}
	if !cookie.secure and cookie.partitioned {
		return Err(InvalidCookie("cookie ${label} is Partitioned, which browsers accept only with Secure"))
	}
	lowered = name.with_ascii_lowercased()
	if lowered.starts_with("__secure-") and !cookie.secure {
		return Err(InvalidCookie("cookie ${label} has the __Secure- prefix and needs Secure"))
	}
	host_only = cookie.domain == HostOnly
	host_ready = cookie.secure and cookie.path.to_str() == "/" and host_only
	if lowered.starts_with("__host-") and !host_ready {
		return Err(InvalidCookie("cookie ${label} has the __Host- prefix and needs Secure, Path=/ and no Domain"))
	}
	Ok({})
}

is_cookie_octet : U8 -> Bool
is_cookie_octet = |byte|
	byte == 0x21
		or (byte >= 0x23 and byte <= 0x2B)
		or (byte >= 0x2D and byte <= 0x3A)
		or (byte >= 0x3C and byte <= 0x5B)
		or (byte >= 0x5D and byte <= 0x7E)

is_attribute_value : Str -> Bool
is_attribute_value = |text| text.to_utf8().all(|byte| byte >= 0x20 and byte < 0x7F and byte != ';')

is_valid_domain : [HostOnly, Domain(Str)] -> Bool
is_valid_domain = |domain|
	match domain {
		HostOnly => Bool.True
		Domain(name) => !name.is_empty() and name.to_utf8().all(is_domain_byte)
	}

is_domain_byte : U8 -> Bool
is_domain_byte = |byte|
	(byte >= 'a' and byte <= 'z')
		or (byte >= 'A' and byte <= 'Z')
		or (byte >= '0' and byte <= '9')
		or byte == '-'
		or byte == '.'

test_secret : Secret
test_secret = "an example secret of 32+ bytes!!"

other_secret : Secret
other_secret = "another example secret, 32 bytes"

expect Cookie.new("sid", "abc").to_header() == Ok("sid=abc; Path=/; Secure; HttpOnly; SameSite=Lax")
expect Cookie.new("sid", "").to_header() == Ok("sid=; Path=/; Secure; HttpOnly; SameSite=Lax")

expect {
	header =
		Cookie.new("prefs", "a1")
			.with_path("/app")
			.with_domain("example.com")
			.with_max_age(Duration.hours(1))
			.with_same_site(Strict)
			.to_header()
	header == Ok("prefs=a1; Path=/app; Domain=example.com; Max-Age=3600; Secure; HttpOnly; SameSite=Strict")
}

expect Cookie.new("t", "1").allow_http().allow_scripts().to_header() == Ok("t=1; Path=/; SameSite=Lax")
expect Cookie.new("t", "1").allow_http().secure().allow_scripts().http_only().to_header() == Ok("t=1; Path=/; Secure; HttpOnly; SameSite=Lax")
expect Cookie.new("embed", "1").with_same_site(None).partitioned().to_header() == Ok("embed=1; Path=/; Secure; HttpOnly; SameSite=None; Partitioned")
expect Cookie.delete("sid").to_header() == Ok("sid=; Path=/; Max-Age=0; Expires=Thu, 01 Jan 1970 00:00:00 GMT; Secure; HttpOnly; SameSite=Lax")
expect Cookie.delete("sid").with_path("/admin").allow_http().to_header() == Ok("sid=; Path=/admin; Max-Age=0; Expires=Thu, 01 Jan 1970 00:00:00 GMT; HttpOnly; SameSite=Lax")
expect Cookie.new("a", "b").name() == "a" and Cookie.new("a", "b").value() == "b"

expect Cookie.new("!#$%&'*+-.^_`|~09AZaz", "!#$%&'()*+-./09:<=>?@AZ[]^_`az{|}~").to_header().is_ok()

expect CookieName.parse("theme").map_ok(|name| Cookie.new(name, "dark").to_header()) == Ok(Ok("theme=dark; Path=/; Secure; HttpOnly; SameSite=Lax"))
expect CookieName.parse("a b").map_ok(|name| Cookie.new(name, "x").to_header()) == Err(InvalidCookieName("cookie name \"a b\" is not a token: use letters, digits and !#$%&'*+-.^_`|~"))

expect Cookie.new("a", "x; Domain=evil.example").to_header().is_err()
expect Cookie.new("a", "x\r\nSet-Cookie: admin=1").to_header().is_err()
expect Cookie.new("a", "two words").to_header().is_err()
expect Cookie.new("a", "x,y").to_header().is_err()
expect Cookie.new("a", "\"quoted\"").to_header().is_err()
expect Cookie.new("a", "back\\slash").to_header().is_err()
expect Cookie.new("a", "nul\u(0)").to_header().is_err()
expect Cookie.new("a", "tab\t").to_header().is_err()
expect Cookie.new("a", "café").to_header().is_err()
expect Cookie.new("theme", "x y").to_header() == Err(InvalidCookie("the value of cookie \"theme\" has a space, `;`, `,`, `\"`, `\\`, control or non-ASCII character; use Cookie.encoded"))

expect Cookie.new("a", "1").with_path("/;Domain=evil.example").to_header() == Err(InvalidCookie("the Path of cookie \"a\" must have no `;` or non-ASCII characters"))
expect Cookie.new("a", "1").with_path("/café").to_header().is_err()

expect
	["/; Domain=evil.example", "/x\r\nX-Evil: 1", "relative", ""]
		.all(|text| PathPrefix.parse(text).is_err())

expect Cookie.new("a", "1").with_domain("example.com; Secure").to_header().is_err()
expect Cookie.new("a", "1").with_domain("exa mple.com").to_header().is_err()
expect Cookie.new("a", "1").with_domain("").to_header().is_err()
expect Cookie.new("a", "1").with_domain(".example.com").to_header() == Ok("a=1; Path=/; Domain=.example.com; Secure; HttpOnly; SameSite=Lax")

expect Cookie.new("a", "1").with_same_site(None).allow_http().to_header().is_err()
expect Cookie.new("a", "1").partitioned().allow_http().to_header().is_err()
expect Cookie.new("__Secure-id", "1").allow_http().to_header().is_err()
expect Cookie.new("__Secure-id", "1").to_header().is_ok()
expect Cookie.new("__Host-id", "1").to_header() == Ok("__Host-id=1; Path=/; Secure; HttpOnly; SameSite=Lax")
expect Cookie.new("__Host-id", "1").allow_http().to_header().is_err()
expect Cookie.new("__Host-id", "1").with_path("/app").to_header().is_err()
expect Cookie.new("__Host-id", "1").with_domain("example.com").to_header().is_err()
expect Cookie.new("__HOST-id", "1").with_domain("example.com").to_header().is_err()

expect Cookie.new("a", Str.repeat("x", 4095)).to_header().is_ok()
expect Cookie.new("a", Str.repeat("x", 4096)).to_header().is_err()

expect Cookie.encoded("name", "Zoë; the \"admin\"").value() == "Wm_DqzsgdGhlICJhZG1pbiI"
expect Cookie.encoded("name", "Zoë; the \"admin\"").to_header().is_ok()

expect {
	text = "a; b=c, \"d\" \\ é 😀\r\n\u(0)"
	req = Req.get("/").with_cookie("note", Cookie.encoded("note", text).value())
	Cookie.read_encoded(req, "note") == Ok(text)
}

expect Cookie.read_encoded(Req.get("/").with_cookie("note", Cookie.encoded("note", "").value()), "note") == Ok("")
expect Cookie.read_encoded(Req.get("/"), "note") == Err(Missing)
expect Cookie.read_encoded(Req.get("/").with_cookie("note", "not*base64"), "note") == Err(BadEncoding)
expect Cookie.read_encoded(Req.get("/").with_cookie("note", "_w"), "note") == Err(BadEncoding)

issued : Instant
issued = Instant.from_unix_seconds(1_800_000_000)

month : { now : Instant, lasts : Duration }
month = { now: issued, lasts: Duration.days(30) }

test_keys : KeyRing
test_keys = KeyRing.single(test_secret)

signed_value : CookieName, Str -> Str
signed_value = |cookie_name, text| Cookie.signed(cookie_name, text, test_keys, month).value()

read_at : Duration, CookieName, Str -> Try(Str, [Missing, BadSignature, Expired, NoClock])
read_at = |later, cookie_name, value| {
	req = Req.get("/").with_time(issued.plus(later)).with_cookie(cookie_name, value)
	Cookie.read_signed(req, cookie_name, test_keys)
}

read : CookieName, Str -> Try(Str, [Missing, BadSignature, Expired, NoClock])
read = |cookie_name, value| read_at(Duration.days(1), cookie_name, value)

expect signed_value("user_id", "42").starts_with("1802592000000.NDI.")

expect {
	mac = Codec.Mac.from_bytes(Codec.hmac_sha256("an example secret of 32+ bytes!!".to_utf8(), "14:rook.cookie.v27:user_id1802592000000.NDI".to_utf8()))
	value = signed_value("user_id", "42")
	value == "1802592000000.NDI.xrk4kxYAdgPiI_2drdpCWR-BGmnNi6A3YhQIqU9dSvk" and value == "1802592000000.NDI.${mac.to_base64url()}"
}

expect Cookie.signed("user_id", "42", test_keys, month).to_header() == Ok("user_id=${signed_value("user_id", "42")}; Path=/; Max-Age=2592000; Secure; HttpOnly; SameSite=Lax")
expect read("user_id", signed_value("user_id", "42")) == Ok("42")

expect {
	text = "Zoë; role=admin. \"x\"\n"
	read("note", signed_value("note", text)) == Ok(text)
}

expect Cookie.read_signed(Req.get("/").with_time(issued), "user_id", test_keys) == Err(Missing)

expect {
	value = signed_value("user_id", "42")
	read_at(Duration.days(30).plus(Duration.millis(-1)), "user_id", value) == Ok("42")
		and read_at(Duration.days(30), "user_id", value) == Err(Expired)
		and read_at(Duration.days(400), "user_id", value) == Err(Expired)
		and Cookie.read_signed(Req.get("/").with_cookie("user_id", value), "user_id", test_keys) == Err(NoClock)
}

expect read("user_id", Cookie.signed("user_id", "42", test_keys, { now: issued, lasts: Duration.zero }).value()) == Err(Expired)

expect {
	value = signed_value("user_id", "42")
	rest = (value.split_first(".") ?? { before: "", after: "" }).after
	read_at(Duration.days(31), "user_id", "9999999999999.${rest}") == Err(BadSignature)
}

expect {
	value = signed_value("user_id", "42")
	signature = (value.split_last(".") ?? { before: "", after: "" }).after
	forged = "1802592000000.${Codec.base64url_encode("1".to_utf8())}.${signature}"
	read("user_id", forged) == Err(BadSignature)
}

expect {
	rotating = KeyRing.new({ current: other_secret, previous: [test_secret] })
	current = KeyRing.single(other_secret)
	before = Req.get("/").with_time(issued).with_cookie("user_id", signed_value("user_id", "42"))
	after = Req.get("/").with_time(issued).with_cookie("user_id", Cookie.signed("user_id", "42", rotating, month).value())
	Cookie.read_signed(before, "user_id", rotating) == Ok("42")
		and Cookie.read_signed(before, "user_id", current) == Err(BadSignature)
		and Cookie.read_signed(before.with_time(issued.plus(month.lasts)), "user_id", rotating) == Err(Expired)
		and Cookie.read_signed(after, "user_id", current) == Ok("42")
		and Cookie.read_signed(after, "user_id", test_keys) == Err(BadSignature)
}

expect read("is_admin", signed_value("role", "admin")) == Err(BadSignature)
expect read("user_id", Cookie.signed("user_id", "42", KeyRing.single(other_secret), month).value()) == Err(BadSignature)

expect {
	value = signed_value("user_id", "42")
	read("user_id", Str.from_utf8_lossy(value.to_utf8().drop_last(1))) == Err(BadSignature)
}

expect {
	value = signed_value("user_id", "42")
	bytes = value.to_utf8()
	List.from_iter((0.U64).until(bytes.len())).all(
		|i| {
			tampered = Str.from_utf8_lossy(bytes.update(i, |b| if (b == 'A') 'B' else 'A') ?? bytes)
			tampered != value and read("user_id", tampered) == Err(BadSignature)
		},
	)
}

expect read("user_id", "${signed_value("user_id", "42")}A") == Err(BadSignature)

expect
	["NDI", "NDI.", ".", "", "1.2.3", Str.repeat("A", 10_000)]
		.all(|value| read("user_id", value) == Err(BadSignature))

expect {
	payload = Codec.base64url_encode("42".to_utf8())
	old_format = "${payload}.${Secret.sign(test_secret, "rook.cookie", Secret.framed("user_id", payload.to_utf8())).to_base64url()}"
	read("user_id", old_format) == Err(BadSignature)
}

expect {
	signed_part = "1802592000000.${Codec.base64url_encode("42".to_utf8())}"
	mac = Secret.sign(test_secret, "rook.session", Secret.framed("user_id", signed_part.to_utf8()))
	read("user_id", "${signed_part}.${mac.to_base64url()}") == Err(BadSignature)
}

expect Cookie.signed("user_id", "42", test_keys, month).with_max_age(Duration.seconds(60)).value() == signed_value("user_id", "42")
expect Cookie.new("a", "1").with_max_age(Duration.millis(-5)).to_header() == Ok("a=1; Path=/; Max-Age=0; Secure; HttpOnly; SameSite=Lax")
expect Cookie.new("a", "1").with_max_age(Duration.millis(1_999)).to_header() == Ok("a=1; Path=/; Max-Age=1; Secure; HttpOnly; SameSite=Lax")

expect Str.inspect({ value: Cookie.new("sid", "fixture") }) == "{ value: Cookie(<redacted>) }"
