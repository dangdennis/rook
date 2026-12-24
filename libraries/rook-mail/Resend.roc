import http.Request
import http.Response
import rook.Duration
import rook.Instant
import rook.JsonValue
import Mail
import Wire

## Send through [Resend](https://resend.com/docs/api-reference/emails/send-email). It
## keeps a key for 24 hours and sends once for it, so a lost response is a `Retry`.
Resend :: [].{

	## `InvalidKey` for an API key that a header cannot carry.
	provider : Str -> Try(Mail.Provider, [InvalidKey])
	provider = |api_key| if (Wire.header_safe(api_key)) Ok(Mail.provider({ repeats: Deduplicated, request: |delivery| build(api_key, delivery), read })) else Err(InvalidKey)
}

build : Str, Mail.Delivery -> Request
build = |api_key, { at: _, key, message }| {
	(text, html) = match message.body {
		Text(plain) => (plain, [])
		Html(both) => (both.text, [("html", String(both.html))])
	}
	fields = [
		("from", String(message.from.to_str())),
		("to", Array([String(message.to.to_str())])),
		("subject", String(message.subject.to_str())),
		("text", String(text)),
	]
	json : JsonValue
	json = Object(fields.concat(html))
	Request.from_method(POST)
		.with_uri("https://api.resend.com/emails")
		.add_header("Authorization", "Bearer ${api_key}")
		.add_header("Idempotency-Key", key.to_str())
		.add_header("Content-Type", "application/json")
		.with_body(json.to_str().to_utf8())
}

read : Response -> Mail.Answer
read = |response| {
	status = response.status()
	json = Wire.json(response)
	name = Wire.field(json, "name")
	if status >= 200 and status < 300 {
		id = Wire.field(json, "id")
		if (id.is_empty()) Unclear else Accepted(id)
	} else if status == 409 and (name == "concurrent_idempotent_requests" or name == "resource_locked") {
		# The first request with this key is still running.
		Busy(Wire.retry_after(response))
	} else if status == 429 {
		match name {
			"monthly_quota_exceeded" => Refused(Wire.reason(response, name))
			"daily_quota_exceeded" => Busy(Wire.retry_after(response).max(Duration.hours(1)))
			_ => Busy(Wire.retry_after(response))
		}
	} else if status >= 500 {
		Unclear
	} else {
		message = Wire.field(json, "message")
		Refused(Wire.reason(response, if (name.is_empty()) message else "${name}: ${message}"))
	}
}

fixture : Mail.Provider
fixture = Resend.provider("re_secret") ?? crash "Resend tests: the key is valid"

sample : Mail.Delivery
sample = { at: Instant.from_unix_seconds(0), key: "job-1", message: { from: "Shop <shop@example.org>", to: "ada@example.org", subject: "Receipt", body: Text("Ready") } }

answer : U16, Str -> Try(Str, Mail.Problem)
answer = |status, body| Mail.read(fixture, Response.from_status(status).with_body(body.to_utf8()))

expect {
	request = Mail.request(fixture, sample)
	request.uri() == "https://api.resend.com/emails"
		and request.headers().map(|h| (h.name, h.value)) == [("Authorization", "Bearer re_secret"), ("Idempotency-Key", "job-1"), ("Content-Type", "application/json")]
		and Str.from_utf8_lossy(request.body()) == "{\"from\":\"Shop <shop@example.org>\",\"to\":[\"ada@example.org\"],\"subject\":\"Receipt\",\"text\":\"Ready\"}"
}

expect {
	message = { ..sample.message, body: Html({ html: "<p>Ready</p>", text: "Ready" }) }
	Str.from_utf8_lossy(Mail.request(fixture, { ..sample, message }).body()).contains("\"text\":\"Ready\",\"html\":\"<p>Ready</p>\"")
}

expect
	match Resend.provider("re key") {
		Err(InvalidKey) => True
		Ok(_) => False
	}

expect !Str.inspect({ provider: fixture }).contains("re_secret")

expect answer(200, "{\"id\":\"sent-1\"}") == Ok("sent-1")
expect ["", "{}", "{\"id\":\"\"}", "{\"id\":1}", "<html>"].all(|body| answer(200, body) == Err(Retry(Duration.seconds(30))))
expect answer(409, "{\"name\":\"concurrent_idempotent_requests\"}") == Err(Retry(Duration.seconds(30)))
expect answer(409, "{\"name\":\"invalid_idempotent_request\",\"message\":\"Changed\"}") == Err(Refused("HTTP 409: invalid_idempotent_request: Changed"))
expect answer(429, "{\"name\":\"rate_limit_exceeded\"}") == Err(Retry(Duration.seconds(30)))
expect answer(429, "{\"name\":\"daily_quota_exceeded\"}") == Err(Retry(Duration.hours(1)))
expect answer(429, "{\"name\":\"monthly_quota_exceeded\"}") == Err(Refused("HTTP 429: monthly_quota_exceeded"))
expect answer(503, "") == Err(Retry(Duration.seconds(30)))
expect answer(302, "") == Err(Refused("HTTP 302"))
