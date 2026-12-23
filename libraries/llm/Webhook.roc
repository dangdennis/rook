import http.Header
import rook.Codec

## Check a webhook signed with the Standard Webhooks scheme, as Managed Agents
## notifications are. Only `verify` makes a `Verified` body, so code that takes one
## cannot skip the check.
##
## ```roc
## hook = Webhook.from_secret(secret)?          # the `whsec_...` value from the Console
## verified = hook.verify(req_headers, body, now_seconds)?
## notification = ManagedAgents.read_notification(verified)?
## ```
##
## A timestamp more than five minutes from `now_seconds` is refused, so a captured
## delivery cannot be replayed later. The same `webhook-id` can still arrive more than
## once: keep the ids you have handled and skip repeats.
Webhook :: { key : SigningKey }.{
	SigningKey :: { bytes : List(U8) }.{
		to_inspect : SigningKey -> Str
		to_inspect = |_| "Webhook.SigningKey(<redacted>)"
	}

	Verified :: { id : Str, body : List(U8) }.{
		to_inspect : Verified -> Str
		to_inspect = |_| "Webhook.Verified(<redacted>)"

		## The same for every retry of one event.
		id : Verified -> Str
		id = |verified| verified.id

		body : Verified -> List(U8)
		body = |verified| verified.body
	}

	tolerance_seconds : U64
	tolerance_seconds = 300

	## Read a `whsec_` secret from the Console.
	from_secret : Str -> Try(Webhook, [InvalidSecret])
	from_secret = |secret| {
		text = secret.trim()
		if !text.starts_with("whsec_") {
			return Err(InvalidSecret)
		}
		key = Codec.base64_decode(text.drop_prefix("whsec_")) ? |_| InvalidSecret
		if (key.len() < 16) Err(InvalidSecret) else Ok(Webhook.{ key: SigningKey.{ bytes: key } })
	}

	## Check a delivery's headers and raw body, before any JSON parsing. `now_seconds`
	## is the current Unix time.
	verify : Webhook, List(Header), List(U8), U64 -> Try(Webhook.Verified, [MissingHeader(Str), InvalidTimestamp, StaleTimestamp, InvalidSignature])
	verify = |hook, headers, body, now_seconds| {
		id = header(headers, "webhook-id")?
		stamp = header(headers, "webhook-timestamp")?
		signatures = header(headers, "webhook-signature")?
		sent = U64.from_str(stamp) ? |_| InvalidTimestamp
		gap = if (sent > now_seconds) sent - now_seconds else now_seconds - sent
		if gap > tolerance_seconds {
			return Err(StaleTimestamp)
		}
		expected = Codec.hmac_sha256(hook.key.bytes, "${id}.${stamp}.".to_utf8().concat(body))
		matched = signatures.split_on(" ").any(
			|entry|
				match entry.split_first(",") {
					Ok({ before: "v1", after }) =>
						match Codec.base64_decode(after) {
							Ok(given) => Codec.constant_time_eq(given, expected)
							Err(_) => False
						}
					_ => False
				},
		)
		if (matched) Ok(Verified.{ id, body }) else Err(InvalidSignature)
	}
}

## A header that is empty, or sent twice with different values, is missing.
header : List(Header), Str -> Try(Str, [MissingHeader(Str)])
header = |headers, name| {
	values = headers.keep_if(|h| h.name.with_ascii_lowercased() == name).map(|h| h.value.trim())
	match values {
		[value] if !value.is_empty() => Ok(value)
		_ => Err(MissingHeader(name))
	}
}

# The Standard Webhooks reference vector.
test_secret : Str
test_secret = "whsec_MfKQ9r8GKYqrTwjUPD8ILPZIo2LaLaSw"

test_body : List(U8)
test_body = "{\"test\": 2432232314}".to_utf8()

signed : Str -> List(Header)
signed = |signature| [{ name: "Webhook-Id", value: "msg_p5jXN8AQM9LWM0D4loKWxJek" }, { name: "webhook-timestamp", value: "1614265330" }, { name: "webhook-signature", value: signature }]

check : List(Header), List(U8), U64 -> Try(Str, [MissingHeader(Str), InvalidTimestamp, StaleTimestamp, InvalidSignature, InvalidSecret])
check = |headers, body, now| {
	hook = Webhook.from_secret(test_secret)?
	verified = hook.verify(headers, body, now)?
	Ok(verified.id())
}

good : Str
good = "v1,g0hM9SsE+OTPJTGt/tmIKtSyZlE3uFJELVlNIOLJ1OE="

expect check(signed(good), test_body, 1614265330) == Ok("msg_p5jXN8AQM9LWM0D4loKWxJek")

# One of several signatures may match, as during a secret rotation.
expect check(signed("v1,AAAA v1a,xyz ${good}"), test_body, 1614265400) == Ok("msg_p5jXN8AQM9LWM0D4loKWxJek")

# A changed body, a wrong signature or a different version prefix fails.
expect check(signed(good), "{\"test\": 2432232315}".to_utf8(), 1614265330) == Err(InvalidSignature)

expect check(signed("v1,g0hM9SsE+OTPJTGt/tmIKtSyZlE3uFJELVlNIOLJ1OA="), test_body, 1614265330) == Err(InvalidSignature)

expect check(signed(good.replace_first("v1,", "v2,")), test_body, 1614265330) == Err(InvalidSignature)

# Five minutes either way is the limit.
expect check(signed(good), test_body, 1614265330 + 300) == Ok("msg_p5jXN8AQM9LWM0D4loKWxJek")

expect check(signed(good), test_body, 1614265330 + 301) == Err(StaleTimestamp)

expect check(signed(good), test_body, 1614265330 - 301) == Err(StaleTimestamp)

expect check(signed(good).drop_last(1), test_body, 1614265330) == Err(MissingHeader("webhook-signature"))

expect check(signed(good).append({ name: "webhook-signature", value: "v1,x" }), test_body, 1614265330) == Err(MissingHeader("webhook-signature"))

expect check([{ name: "webhook-id", value: "a" }, { name: "webhook-timestamp", value: "soon" }, { name: "webhook-signature", value: good }], test_body, 0) == Err(InvalidTimestamp)

expect
	match (Webhook.from_secret("MfKQ9r8GKYqrTwjUPD8ILPZIo2LaLaSw"), Webhook.from_secret("whsec_not base64"), Webhook.from_secret("whsec_AAAA")) {
		(Err(InvalidSecret), Err(InvalidSecret), Err(InvalidSecret)) => True
		_ => False
	}

expect match Webhook.from_secret(test_secret) {
	Err(_) => False
	Ok(hook) => Str.inspect(hook.key) == "Webhook.SigningKey(<redacted>)" and Str.inspect(hook.verify(signed(good), test_body, 1614265330)) == "Ok(Webhook.Verified(<redacted>))"
}
