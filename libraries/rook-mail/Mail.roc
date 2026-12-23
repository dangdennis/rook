import http.Request
import http.Response
import rook.Io
import rook.JsonValue

## Send mail through the Resend API.
Mail :: [].{

	## A client made by `resend`. Inspection hides the key.
	Client :: { api_key : Str }.{
		to_inspect : Client -> Str
		to_inspect = |_| "Mail.Client(<redacted>)"
	}

	Message : { from : Str, to : List(Str), subject : Str, text : Str }

	## Resend sends one message per key, so use a value that stays the same when you try
	## again, such as a job id.
	Delivery : { idempotency_key : Str, message : Message }

	## The key must be visible ASCII, because it goes into a header.
	resend : Str -> Try(Client, [InvalidKey])
	resend = |api_key| if (header_safe(api_key)) Ok(Client.{ api_key }) else Err(InvalidKey)

	request : Client, Delivery -> Try(Request, [InvalidInput])
	request = |client, { idempotency_key, message }| {
		if !header_safe(idempotency_key) or idempotency_key.count_utf8_bytes() > 256 or message.to.is_empty() or message.from.is_empty() or message.subject.is_empty() {
			return Err(InvalidInput)
		}
		Ok(Request.from_method(POST).with_uri("https://api.resend.com/emails").add_header("Authorization", "Bearer ${client.api_key}").add_header("Idempotency-Key", idempotency_key).add_header("Content-Type", "application/json").with_body(Json.to_str(message).to_utf8()))
	}

	## Send one delivery and return the message's id. A response over 64 KiB or 512
	## levels is refused before decoding.
	send! : Io, Client, Delivery => Try(Str, [InvalidInput, Transport, Rejected(U16), InvalidResponse])
	send! = |io, client, delivery| {
		req = request(client, delivery)?
		send_request! = io.send!
		res = send_request!(req)?
		status = Response.status(res)
		if status < 200 or status >= 300 {
			return Err(Rejected(status))
		}
		bytes = Response.body(res)
		if bytes.len() > 65_536 or JsonValue.exceeds_depth(bytes, JsonValue.typed_depth_limit) {
			return Err(InvalidResponse)
		}
		raw = Str.from_utf8(bytes) ? |_| InvalidResponse
		result : { id : Str }
		result = Json.parse(raw) ? |_| InvalidResponse
		if result.id.is_empty() {
			Err(InvalidResponse)
		} else {
			Ok(result.id)
		}
	}
}

header_safe : Str -> Bool
header_safe = |s| !s.is_empty() and s.to_utf8().all(|c| c >= 33 and c <= 126)

sample : Mail.Message
sample = { from: "orders@example.org", to: ["test@example.org"], subject: "Receipt", text: "Ready" }

test_client : Mail.Client
test_client = Mail.resend("re_key") ?? crash "Mail tests: the key is valid"

expect
	match Mail.request(test_client, { idempotency_key: "job-1", message: sample }) {
		Ok(req) => req.headers().keep_if(|h| h.name == "Authorization" or h.name == "Idempotency-Key").map(|h| (h.name, h.value)) == [("Authorization", "Bearer re_key"), ("Idempotency-Key", "job-1")]
		Err(_) => False
	}

expect Mail.request(test_client, { idempotency_key: "job 1", message: sample }).is_err()
expect Mail.request(test_client, { idempotency_key: "job-1", message: { ..sample, to: [] } }).is_err()

expect ["", "re key", "re_key\r\nX-Evil: 1", "re_kéy"].all(
	|key|
		match Mail.resend(key) {
			Err(InvalidKey) => True
			Ok(_) => False
		},
)

expect
	match Mail.resend("re_secret_value") {
		Ok(client) => !Str.inspect({ client: client }).contains("re_secret_value")
		Err(_) => False
	}
