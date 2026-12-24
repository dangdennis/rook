import http.Response
import rook.Decimal
import rook.Duration
import rook.JsonValue
import rook.Text

## What the provider modules share.
Wire :: [].{

	## Whether a credential can go into a header: visible ASCII and not empty.
	header_safe : Str -> Bool
	header_safe = |text| !text.is_empty() and text.to_utf8().all(|c| c >= 33 and c <= 126)

	## The response as JSON, or `Null` if it is over 64 KiB or is not JSON.
	json : Response -> JsonValue
	json = |response| {
		bytes = response.body()
		if bytes.len() > 65_536 {
			Null
		} else {
			JsonValue.parse(Str.from_utf8_lossy(bytes)) ?? Null
		}
	}

	## A text field, or `""`.
	field : JsonValue, Str -> Str
	field = |value, name| match value.get(name) {
		Ok(String(found)) => found
		_ => ""
	}

	## A reason for a log or a person. It holds the provider's own message, cut at 300
	## bytes, which may name an address.
	reason : Response, Str -> Str
	reason = |response, message| {
		status = "HTTP ${response.status().to_str()}"
		if (message.is_empty()) status else "${status}: ${Text.truncate(message, 300)}"
	}

	## The `Retry-After` header in seconds, at most a day, or 30 seconds without one.
	retry_after : Response -> Duration
	retry_after = |response| {
		seconds = match response.headers().find_first(|h| h.name.caseless_ascii_equals("retry-after")) {
			Ok(h) => Decimal.u64(h.value.trim()) ?? 30
			Err(_) => 30
		}
		Duration.seconds((if (seconds > 86_400) 86_400 else seconds).to_i64_wrap())
	}
}

expect ["", "re key", "re_key\r\nX-Evil: 1", "re_kéy"].all(|key| !Wire.header_safe(key)) and Wire.header_safe("re_key")

expect Wire.retry_after(Response.from_status(429)) == Duration.seconds(30)
expect Wire.retry_after(Response.from_status(429).add_header("Retry-After", "2")) == Duration.seconds(2)
expect Wire.retry_after(Response.from_status(429).add_header("Retry-After", "999999")) == Duration.days(1)
expect Wire.retry_after(Response.from_status(429).add_header("Retry-After", "0x10")) == Duration.seconds(30)

expect Wire.json(Response.from_status(200).with_body(List.repeat('1', 65_537))) == Null
expect Wire.reason(Response.from_status(500), "") == "HTTP 500"
