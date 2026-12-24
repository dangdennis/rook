import http.Request
import http.Response
import rook.Duration
import rook.Instant
import rook.JsonValue
import Mail
import Wire

## Send through [Postmark](https://postmarkapp.com/developer/api/email-api), on the
## server's default transactional stream. It has no way to tell a repeat, so a lost
## response is `Unconfirmed`.
Postmark :: [].{

	## Takes a server token, not an account token. `InvalidKey` for one that a header
	## cannot carry.
	provider : Str -> Try(Mail.Provider, [InvalidKey])
	provider = |server_token| if (Wire.header_safe(server_token)) Ok(Mail.provider({ repeats: MayDuplicate, request: |delivery| build(server_token, delivery), read })) else Err(InvalidKey)
}

build : Str, Mail.Delivery -> Request
build = |server_token, { at: _, key: _, message }| {
	(text, html) = match message.body {
		Text(plain) => (plain, [])
		Html(both) => (both.text, [("HtmlBody", String(both.html))])
	}
	fields = [
		("From", String(message.from.to_str())),
		("To", String(message.to.to_str())),
		("Subject", String(message.subject.to_str())),
		("TextBody", String(text)),
	]
	json : JsonValue
	json = Object(fields.concat(html))
	Request.from_method(POST)
		.with_uri("https://api.postmarkapp.com/email")
		.add_header("X-Postmark-Server-Token", server_token)
		.add_header("Accept", "application/json")
		.add_header("Content-Type", "application/json")
		.with_body(json.to_str().to_utf8())
}

read : Response -> Mail.Answer
read = |response| {
	status = response.status()
	json = Wire.json(response)
	code = json.get("ErrorCode")
	if status >= 200 and status < 300 {
		id = Wire.field(json, "MessageID")
		if (id.is_empty() or code != Ok(Number("0"))) Unclear else Accepted(id)
	} else if status == 429 or (status == 503 and code == Ok(Number("100"))) {
		# 100: down for maintenance, so the message was not taken.
		Busy(Wire.retry_after(response))
	} else if status >= 500 {
		Unclear
	} else {
		Refused(Wire.reason(response, Wire.field(json, "Message")))
	}
}

fixture : Mail.Provider
fixture = Postmark.provider("pm-secret") ?? crash "Postmark tests: the token is valid"

sample : Mail.Delivery
sample = { at: Instant.from_unix_seconds(0), key: "job-1", message: { from: "Shop <shop@example.org>", to: "ada@example.org", subject: "Receipt", body: Html({ html: "<p>Ready</p>", text: "Ready" }) } }

answer : U16, Str -> Try(Str, Mail.Problem)
answer = |status, body| Mail.read(fixture, Response.from_status(status).with_body(body.to_utf8()))

expect {
	request = Mail.request(fixture, sample)
	request.uri() == "https://api.postmarkapp.com/email"
		and request.headers().map(|h| (h.name, h.value)) == [("X-Postmark-Server-Token", "pm-secret"), ("Accept", "application/json"), ("Content-Type", "application/json")]
		and Str.from_utf8_lossy(request.body()) == "{\"From\":\"Shop <shop@example.org>\",\"To\":\"ada@example.org\",\"Subject\":\"Receipt\",\"TextBody\":\"Ready\",\"HtmlBody\":\"<p>Ready</p>\"}"
}

expect
	match Postmark.provider("pm\r\nX-Evil: 1") {
		Err(InvalidKey) => True
		Ok(_) => False
	}

expect !Str.inspect({ provider: fixture }).contains("pm-secret")

expect answer(200, "{\"ErrorCode\":0,\"Message\":\"OK\",\"MessageID\":\"sent-1\"}") == Ok("sent-1")
expect ["", "{}", "{\"ErrorCode\":0}", "<html>"].all(|body| answer(200, body) == Err(Unconfirmed))
expect answer(422, "{\"ErrorCode\":406,\"Message\":\"Inactive recipient\"}") == Err(Refused("HTTP 422: Inactive recipient"))
expect answer(429, "") == Err(Retry(Duration.seconds(30)))
expect answer(503, "{\"ErrorCode\":100,\"Message\":\"Maintenance\"}") == Err(Retry(Duration.seconds(30)))
expect answer(500, "") == Err(Unconfirmed) and answer(503, "") == Err(Unconfirmed)
