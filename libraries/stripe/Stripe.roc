import http.Header
import http.Request
import http.Response
import rook.Codec
import rook.JsonValue
import rook.Uri
import rook.Url
import Api

## A client for Stripe's API. It makes HTTP requests and reads HTTP
## responses; your platform sends them, so the same code runs under
## basic-cli and the Rook web host.
##
## ```roc
## key = Stripe.SecretKey.parse(env_key)?        # sk_test_..., never in code
## client = Stripe.client(key)
## idempotency = Stripe.IdempotencyKey.random!(|| Random.seed_u64!())?
## customer = Customers.create!(client, { ..Customers.create_params, email: Some("ada@example.com") }, idempotency, send!)?
## ```
##
## The resource modules (`Customers`, `CheckoutSessions` and the others) are generated
## from Stripe's OpenAPI spec by `libraries/sdkgen`; this module is the part
## written by hand that they share: keys, ids, errors, retries and the
## request itself.
##
## Every request sends `Stripe-Version` set to `Api.version`, the version of
## the spec the resource modules were generated from, because their types
## describe exactly that version.
Stripe :: { key : Stripe.SecretKey, base_url : Str, account : [Platform, Connected(Str)], timeout_ms : U64 }.{

	## A secret or restricted API key: `sk_test_`, `sk_live_`, `rk_test_` or
	## `rk_live_` followed by letters and digits. `Str.inspect` prints only
	## its prefix, so a key inside a logged value does not leak.
	SecretKey :: { text : Str, mode : [Test, Live] }.{

		## Reads a key, for example from an environment variable. Surrounding
		## spaces are dropped. Anything else gives `InvalidKey`, which does
		## not repeat the text.
		parse : Str -> Try(SecretKey, [InvalidKey])
		parse = |raw| {
			text = raw.trim()
			key_mode = if text.starts_with("sk_test_") or text.starts_with("rk_test_") {
				Test
			} else if text.starts_with("sk_live_") or text.starts_with("rk_live_") {
				Live
			} else {
				return Err(InvalidKey)
			}
			body = text.to_utf8().drop_first(8)
			if body.len() >= 8 and body.len() <= 1024 and body.all(is_id_byte) {
				Ok(SecretKey.{ text, mode: key_mode })
			} else {
				Err(InvalidKey)
			}
		}

		## `Test` for a sandbox key, `Live` for one that moves real money. An
		## app can refuse a live key outside production.
		mode : SecretKey -> [Test, Live]
		mode = |key| key.mode

		to_inspect : SecretKey -> Str
		to_inspect = |key| "SecretKey(${Str.from_utf8_lossy(key.text.to_utf8().take_first(8))}<redacted>)"
	}

	## The id of a Stripe object. `kind` names the resource
	## (`Id([Customer])`), so one kind cannot go where another is expected.
	## Its text is 1 to 255 ASCII letters, digits and `_`, so it cannot add
	## a `/` or `?` to a URL. The prefix (`cus_`) is not checked: Stripe
	## counts changing it as a compatible change.
	Id(kind) :: { text : Str }.{

		parse : Str -> Try(Id(kind), [InvalidId])
		parse = |text| {
			bytes = text.to_utf8()
			if !bytes.is_empty() and bytes.len() <= 255 and bytes.all(is_id_byte) {
				Ok(Id.{ text })
			} else {
				Err(InvalidId)
			}
		}

		to_str : Id(kind) -> Str
		to_str = |id| id.text

		# No annotation: Roc 0.1.0 crashes lowering an annotated `is_eq` on a
		# type with a phantom parameter.
		is_eq = |a, b| a.text == b.text
	}

	## The key that makes a write safe to retry: Stripe answers a repeat
	## with the same key with the first answer instead of acting twice.
	## Every `POST` takes one. Stripe keeps a key for at least 24 hours.
	IdempotencyKey :: { text : Str }.{

		## Reads a key you derive yourself, such as `order-1234-refund`: 1 to
		## 255 visible ASCII characters. Do not put personal data in it.
		parse : Str -> Try(IdempotencyKey, [InvalidIdempotencyKey])
		parse = |text| {
			bytes = text.to_utf8()
			if !bytes.is_empty() and bytes.len() <= 255 and bytes.all(|b| b > 0x20 and b < 0x7F) {
				Ok(IdempotencyKey.{ text })
			} else {
				Err(InvalidIdempotencyKey)
			}
		}

		## Makes a random key of 128 bits from two calls to `seed!`, such
		## as basic-cli's `|| Random.seed_u64!()`.
		random! : (() => Try(U64, e)) => Try(IdempotencyKey, e)
		random! = |seed!| {
			high = seed!()?
			low = seed!()?
			Ok(IdempotencyKey.{ text: "${hex_u64(high)}${hex_u64(low)}" })
		}

		to_str : IdempotencyKey -> Str
		to_str = |key| key.text
	}

	## A three-letter ISO 4217 currency code in lower case, as Stripe
	## writes them (`usd`).
	Currency :: { code : Str }.{

		## Reads a code in either case; anything but three ASCII letters
		## gives `InvalidCurrency`.
		parse : Str -> Try(Currency, [InvalidCurrency])
		parse = |text| {
			code = text.with_ascii_lowercased()
			bytes = code.to_utf8()
			if bytes.len() == 3 and bytes.all(|b| b >= 'a' and b <= 'z') {
				Ok(Currency.{ code })
			} else {
				Err(InvalidCurrency)
			}
		}

		to_str : Currency -> Str
		to_str = |currency| currency.code

		is_eq : Currency, Currency -> Bool
		is_eq = |a, b| a.code == b.code
	}

	## How many objects a list call returns: 1 to 100.
	Limit :: { count : U64 }.{

		from_u64 : U64 -> Try(Limit, [InvalidLimit])
		from_u64 = |count| if (count >= 1 and count <= 100) Ok(Limit.{ count }) else Err(InvalidLimit)

		to_u64 : Limit -> U64
		to_u64 = |limit| limit.count
	}

	## A field Stripe can return either as an id or, when you name it in
	## `expand`, as the whole object. Read an `Expanded` object with the
	## resource's `read`, such as `Customers.read`.
	Expandable(kind) : [Id(Id(kind)), Expanded(JsonValue)]

	## Where a list call starts: at the beginning, or after an object a
	## previous page ended with.
	Start(kind) : [FirstPage, After(Id(kind))]

	## One page of a list. `next` is `After(id)` while Stripe has more.
	Page(item, kind) : { items : List(item), next : [Done, After(Id(kind))] }

	## The kind of error Stripe reported, from its `type`.
	ErrorKind : [Api, Card, Idempotency, InvalidRequest, Other(Str)]

	## An error status from Stripe. `request_id` is what Stripe support
	## asks for. `should_retry` is Stripe's `Stripe-Should-Retry` header.
	ApiError : {
		status : U16,
		kind : ErrorKind,
		code : [None, Some(Str)],
		decline_code : [None, Some(Str)],
		param : [None, Some(Str)],
		message : Str,
		request_id : [None, Some(Str)],
		should_retry : [Unknown, Yes, No],
	}

	## Why a call failed, with the same tags as `Llm.Error`:
	## - `InvalidInput`: the request was not sent.
	## - `Transport`: your send function failed.
	## - `Rejected`: Stripe answered with an error status.
	## - `InvalidResponse`: a success status whose body cannot be read.
	Error(e) : [InvalidInput(Str), Transport(e), Rejected(ApiError), InvalidResponse(Str)]

	## One call to the API, for an endpoint the resource modules do not
	## cover yet. `path` starts with `/v1/` or `/v2/`. `Post` sends `form` as
	## its body, which is what v1 takes. `PostJson` sends its JSON as the
	## body, which is what v2 takes. Every method but `Post` sends `form` as
	## the query. Build path segments from `Id.to_str`, which cannot add `/`
	## or `?`.
	##
	## ```roc
	## body = Object([("display_name", String("Studio"))])
	## account = client.call!({ method: PostJson(key, body), path: "/v2/core/accounts", form: [] }, send!)?
	## ```
	Call : { method : [Get, Post(IdempotencyKey), PostJson(IdempotencyKey, JsonValue), Delete], path : Str, form : List((Str, Str)) }

	## A client with this key, for `https://api.stripe.com` and a timeout
	## of 80 seconds.
	client : SecretKey -> Stripe
	client = |key| Stripe.{ key, base_url: "https://api.stripe.com", account: Platform, timeout_ms: 80_000 }

	## Sends requests to another server that speaks Stripe's API, such as
	## `stripe-mock`. The URL must use `https://`, because every request
	## carries the key. A test key may also use `http://` to this machine
	## (`localhost`, `127.0.0.1` or `[::1]`). Anything else, and a URL with a
	## query, a fragment or a user name, gives `InvalidBaseUrl`.
	with_base_url : Stripe, Str -> Try(Stripe, [InvalidBaseUrl])
	with_base_url = |stripe, text| {
		trimmed = text.trim()
		url = Url.parse(trimmed) ? |_| InvalidBaseUrl
		local = ["localhost", "127.0.0.1", "[::1]"].contains(url.host())
		safe = url.origin().scheme() == "https" or (local and stripe.key.mode == Test)
		if safe and !trimmed.contains("?") and !trimmed.contains("#") {
			base = url.to_str()
			Ok(Stripe.{ key: stripe.key, base_url: if (base.ends_with("/")) base.drop_suffix("/") else base, account: stripe.account, timeout_ms: stripe.timeout_ms })
		} else {
			Err(InvalidBaseUrl)
		}
	}

	## Acts for a connected account (Stripe Connect): every request sends
	## `Stripe-Account`.
	for_account : Stripe, Id([Account]) -> Stripe
	for_account = |stripe, account| Stripe.{ key: stripe.key, base_url: stripe.base_url, account: Connected(account.to_str()), timeout_ms: stripe.timeout_ms }

	## Sets the timeout of each request, in milliseconds.
	with_timeout_ms : Stripe, U64 -> Stripe
	with_timeout_ms = |stripe, timeout_ms| Stripe.{ key: stripe.key, base_url: stripe.base_url, account: stripe.account, timeout_ms }

	## Makes the HTTP request for a call. Use it to send the request
	## yourself; `call!` does it for you.
	to_http_request : Stripe, Call -> Request
	to_http_request = |stripe, call| {
		base_headers = [
			("authorization", "Bearer ${stripe.key.text}"),
			("stripe-version", Api.version),
		]
		account = match stripe.account {
			Platform => []
			Connected(id) => [("stripe-account", id)]
		}
		query = if (call.form.is_empty()) "" else "?${Uri.build_query(call.form)}"
		(method, uri, body, extra) = match call.method {
			Get => (GET, "${stripe.base_url}${call.path}${query}", [], [])
			Delete => (DELETE, "${stripe.base_url}${call.path}${query}", [], [])
			Post(idempotency) => (
				POST,
				"${stripe.base_url}${call.path}",
				Uri.build_query(call.form).to_utf8(),
				[("content-type", "application/x-www-form-urlencoded"), ("idempotency-key", idempotency.text)],
			)
			PostJson(idempotency, json) => (
				POST,
				"${stripe.base_url}${call.path}${query}",
				json.to_str().to_utf8(),
				[("content-type", "application/json"), ("idempotency-key", idempotency.text)],
			)
		}
		headers = base_headers.concat(account).concat(extra)
		Request.from_method(method)
			.with_uri(uri)
			.with_headers(headers.map(|(name, value)| { name, value }))
			.with_body(body)
			.with_timeout(TimeoutMilliseconds(stripe.timeout_ms))
	}

	## Reads the HTTP response to a call: the JSON body of a success, or
	## the error Stripe reported.
	from_http_response : Response -> Try(JsonValue, [Rejected(ApiError), InvalidResponse(Str)])
	from_http_response = |response| {
		status = response.status()
		body = Str.from_utf8_lossy(response.body())
		if status < 200 or status >= 300 {
			return Err(Rejected(api_error(status, body, response.headers())))
		}
		JsonValue.parse(body).map_err(|InvalidJson(problem)| InvalidResponse("the body is not JSON: ${problem}"))
	}

	## Sends one call with your platform's send function.
	call! : Stripe, Call, (Request => Try(Response, e)) => Try(JsonValue, Error(e))
	call! = |stripe, call, send!| {
		response = send!(to_http_request(stripe, call)) ? Transport
		match from_http_response(response) {
			Ok(doc) => Ok(doc)
			Err(Rejected(failure)) => Err(Rejected(failure))
			Err(InvalidResponse(problem)) => Err(InvalidResponse(problem))
		}
	}

	## Tells if a failed call can be tried again, and after how many
	## milliseconds. Stripe's `Stripe-Should-Retry` header decides when it
	## is sent. Otherwise transport errors, 409 (a conflicting request),
	## 429 and 5xx get a retry. The delay starts at 0.5 s and doubles for
	## each attempt, to a maximum of 30 s. `attempt` starts at 0. Retry a
	## write with the same idempotency key.
	retry_delay_ms : Error(e), U64 -> [Retry(U64), GiveUp]
	retry_delay_ms = |failure, attempt| {
		backoff = [500, 1_000, 2_000, 4_000, 8_000, 16_000].get(attempt) ?? 30_000
		match failure {
			Transport(_) => Retry(backoff)
			Rejected(api) =>
				match api.should_retry {
					Yes => Retry(backoff)
					No => GiveUp
					Unknown => if (api.status == 409 or api.status == 429 or api.status >= 500) Retry(backoff) else GiveUp
				}
			_ => GiveUp
		}
	}

	## A failure as one line for a log or a person: Stripe's status,
	## message and request id, never the request or the key. The message is
	## cut at 300 bytes.
	describe : Error(e) -> Str
	describe = |failure|
		match failure {
			InvalidInput(problem) => "the request was not sent: ${problem}"
			Transport(_) => "Stripe did not answer"
			Rejected(api) => {
				request = match api.request_id {
					Some(id) => " (request ${id})"
					None => ""
				}
				"Stripe answered HTTP ${api.status.to_str()}${request}: ${cut(api.message, 300)}"
			}
			InvalidResponse(problem) => "Stripe's answer cannot be read: ${cut(problem, 300)}"
		}
}

## Letters, digits and `_`, the characters of Stripe's ids and keys.
is_id_byte : U8 -> Bool
is_id_byte = |b| (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z') or (b >= '0' and b <= '9') or b == '_'

## The eight bytes of a number, most significant first, as hex.
hex_u64 : U64 -> Str
hex_u64 = |value| {
	var $bytes = []
	var $shift = 64
	while $shift > 0 {
		$shift = $shift - 8
		$bytes = $bytes.append(value.shr_wrap($shift).bitwise_and(0xFF).to_u8_wrap())
	}
	Codec.hex_encode($bytes)
}

cut : Str, U64 -> Str
cut = |text, bytes| Str.from_utf8_lossy(text.to_utf8().take_first(bytes))

header_value : List(Header), Str -> [None, Some(Str)]
header_value = |headers, name|
	match headers.keep_if(|h| h.name.with_ascii_lowercased() == name).first() {
		Ok(h) => Some(h.value.trim())
		Err(_) => None
	}

optional_text : JsonValue, Str -> [None, Some(Str)]
optional_text = |value, name|
	match value.get(name) {
		Ok(String(text)) if !text.is_empty() => Some(text)
		_ => None
	}

## Reads Stripe's `{"error": {"type", "code", "message", ...}}`. A body
## that is not JSON becomes the message, cut to 500 bytes.
api_error : U16, Str, List(Header) -> Stripe.ApiError
api_error = |status, body, headers| {
	detail = match JsonValue.parse(body) {
		Ok(doc) => doc.get("error") ?? Null
		Err(_) => Null
	}
	kind = match optional_text(detail, "type") {
		Some("api_error") => Api
		Some("card_error") => Card
		Some("idempotency_error") => Idempotency
		Some("invalid_request_error") => InvalidRequest
		Some(other) => Other(other)
		None => Other("")
	}
	message = match optional_text(detail, "message") {
		Some(text) => text
		None => cut(body, 500)
	}
	should_retry = match header_value(headers, "stripe-should-retry") {
		Some("true") => Yes
		Some("false") => No
		_ => Unknown
	}
	{
		status,
		kind,
		code: optional_text(detail, "code"),
		decline_code: optional_text(detail, "decline_code"),
		param: optional_text(detail, "param"),
		message,
		request_id: header_value(headers, "request-id"),
		should_retry,
	}
}

## Tests

expect Stripe.SecretKey.parse("sk_test_abcdefgh").is_ok()

expect Stripe.SecretKey.parse("  rk_live_ABCDEF123456  ").is_ok()

expect Stripe.SecretKey.parse("pk_test_abcdefgh").is_err()

expect Stripe.SecretKey.parse("sk_test_short").is_err()

expect Stripe.SecretKey.parse("sk_test_abcd efgh").is_err()

expect
	match Stripe.SecretKey.parse("sk_live_abcdefgh") {
		Ok(key) => key.mode() == Live
		Err(_) => Bool.False
	}

# A key inside a logged value shows only its prefix.
expect
	match Stripe.SecretKey.parse("sk_test_SECRETPART123") {
		Ok(key) => {
			shown = Str.inspect(key)
			!shown.contains("SECRETPART") and shown.contains("sk_test_")
		}
		Err(_) => Bool.False
	}

expect Stripe.Id.parse("cus_ABC123").map_ok(|id| id.to_str()) == Ok("cus_ABC123")

expect Stripe.Id.parse("").is_err()

expect Stripe.Id.parse("cus_1/../charges").is_err()

expect Stripe.Id.parse("cus_1?expand=x").is_err()

expect Stripe.IdempotencyKey.parse("order-1234-refund").map_ok(|key| key.to_str()) == Ok("order-1234-refund")

expect Stripe.IdempotencyKey.parse("has space").is_err()

expect Stripe.IdempotencyKey.parse(Str.repeat("a", 256)).is_err()

expect Stripe.Currency.parse("USD").map_ok(|currency| currency.to_str()) == Ok("usd")

expect Stripe.Currency.parse("us").is_err()

expect Stripe.Limit.from_u64(100).map_ok(|limit| limit.to_u64()) == Ok(100)

expect Stripe.Limit.from_u64(0).is_err() and Stripe.Limit.from_u64(101).is_err()

expect Stripe.client(test_key).with_base_url("localhost:12111").is_err()

# The key never goes to another machine without TLS, nor a live key anywhere.
expect ["http://gateway.example", "http://localhost.example", "http://127.0.0.1.example", "http://127.0.0.1@gateway.example", "https://gateway.example?a=b", "https://gateway.example#a"].all(|url| Stripe.client(test_key).with_base_url(url).is_err())

expect ["http://localhost:12111", "http://127.0.0.1:12111", "http://[::1]:12111"].all(|url| base_url_of(test_key, url) == Ok(url) and base_url_of(live_key, url).is_err())

expect base_url_of(live_key, " https://gateway.example/stripe/ ") == Ok("https://gateway.example/stripe")

# A GET sends the form as its query, a POST as its body with the
# idempotency key, and both send the key and the API version.
expect {
	request = Stripe.client(test_key).to_http_request({ method: Get, path: "/v1/customers", form: [("email", "a@b.c")] })
	request.uri() == "https://api.stripe.com/v1/customers?email=a%40b.c"
		and request.body().is_empty()
		and request.headers().contains({ name: "authorization", value: "Bearer sk_test_abcdefgh" })
		and request.headers().contains({ name: "stripe-version", value: Api.version })
		and !request.headers().any(|header| header.name == "idempotency-key")
}

expect
	match Stripe.IdempotencyKey.parse("k1") {
		Ok(idempotency) => {
			request = Stripe.client(test_key).to_http_request({ method: Post(idempotency), path: "/v1/customers", form: [("name", "Ada Lovelace")] })
			request.uri() == "https://api.stripe.com/v1/customers"
				and request.body() == "name=Ada%20Lovelace".to_utf8()
				and request.headers().contains({ name: "idempotency-key", value: "k1" })
				and request.headers().contains({ name: "content-type", value: "application/x-www-form-urlencoded" })
		}
		Err(_) => Bool.False
	}

# A v2 POST sends JSON with the same headers.
expect
	match Stripe.IdempotencyKey.parse("k1") {
		Ok(idempotency) => {
			body = Object([("display_name", String("Ada")), ("dashboard", String("full"))])
			request = Stripe.client(test_key).to_http_request({ method: PostJson(idempotency, body), path: "/v2/core/accounts", form: [("include[0]", "identity")] })
			request.uri() == "https://api.stripe.com/v2/core/accounts?include%5B0%5D=identity"
				and request.body() == "{\"display_name\":\"Ada\",\"dashboard\":\"full\"}".to_utf8()
				and request.headers().contains({ name: "idempotency-key", value: "k1" })
				and request.headers().contains({ name: "stripe-version", value: Api.version })
				and request.headers().keep_if(|header| header.name == "content-type") == [{ name: "content-type", value: "application/json" }]
		}
		Err(_) => Bool.False
	}

expect
	match Stripe.Id.parse("acct_1") {
		Ok(account) => Stripe.client(test_key).for_account(account).to_http_request({ method: Delete, path: "/v1/customers/cus_1", form: [] }).headers().contains({ name: "stripe-account", value: "acct_1" })
		Err(_) => Bool.False
	}

# Retries: Stripe's header decides; otherwise 409, 429 and 5xx retry.
expect Stripe.retry_delay_ms(rejected(400, Unknown), 0) == GiveUp

expect Stripe.retry_delay_ms(rejected(400, Yes), 0) == Retry(500)

expect Stripe.retry_delay_ms(rejected(503, No), 0) == GiveUp

expect Stripe.retry_delay_ms(rejected(429, Unknown), 2) == Retry(2_000)

expect Stripe.retry_delay_ms(rejected(500, Unknown), 20) == Retry(30_000)

expect Stripe.retry_delay_ms(InvalidInput("x"), 0) == GiveUp

expect !Stripe.describe(rejected(401, Unknown)).contains("sk_test")

test_key : Stripe.SecretKey
test_key = match Stripe.SecretKey.parse("sk_test_abcdefgh") {
	Ok(key) => key
	Err(_) => crash "the test key is valid"
}

live_key : Stripe.SecretKey
live_key = match Stripe.SecretKey.parse("sk_live_abcdefgh") {
	Ok(key) => key
	Err(_) => crash "the live key is valid"
}

base_url_of : Stripe.SecretKey, Str -> Try(Str, [InvalidBaseUrl])
base_url_of = |key, url| {
	client = Stripe.client(key).with_base_url(url)?
	Ok(client.to_http_request({ method: Get, path: "", form: [] }).uri())
}

rejected : U16, [Unknown, Yes, No] -> Stripe.Error([])
rejected = |status, should_retry| Rejected({ status, kind: Api, code: None, decline_code: None, param: None, message: "no", request_id: Some("req_1"), should_retry })
