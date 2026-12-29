import Destination
import pf.Aead
import pf.PublicHttps
import pf.Random
import pf.UnixTime
import rook.Codec
import rook.JsonValue

## Signed Standard Webhooks. The key belongs to the deployment. Each
## subscriber supplies its own signing secret during registration.
Webhook :: { encryption_key : Str }.{
	to_inspect : Webhook -> Str
	to_inspect = |_| "Webhook(<redacted>)"

	new : { encryption_key : Str } -> Try(Webhook, [InvalidConfig])
	new = |{ encryption_key }| {
		if encryption_key.count_utf8_bytes() != 64 or Codec.hex_decode(encryption_key).is_err() {
			return Err(InvalidConfig)
		}
		Ok({ encryption_key: encryption_key })
	}

	Error : [InvalidDestination, InvalidRequest, Timeout, Transport, ResponseTooLarge, InvalidCredentials, Unavailable, ChallengeFailed]
	Delivery : [Accepted(U16), Gone, Retryable(U16), Rejected(U16)]

	## Return a destination only after a signed ownership challenge succeeds.
	register! : Webhook, { subscription_id : Str, url : Str, signing_secret : Str } => Try(Destination, Error)
	register! = |self, { subscription_id, url, signing_secret }| {
		config = { url, secret: signing_secret, previous: "", until: 0.I64 }
		verify!(self, subscription_id, config)
	}

	## Renew the same URL. Retain the previous signature for five minutes
	## when the secret changes, without extending the window on a replay.
	renew! : Webhook, { subscription_id : Str, destination : Destination, signing_secret : Str } => Try(Destination, Error)
	renew! = |self, { subscription_id, destination, signing_secret }| {
		old = restore!(self, subscription_id, destination)?
		verify!(self, subscription_id, rotate(old, signing_secret, UnixTime.now!().seconds_since_epoch()))
	}

	## Reuse event_id across retries. An HTTP response says nothing about
	## whether a recipient subsequently processed the event.
	deliver! : Webhook, { subscription_id : Str, destination : Destination, event_id : Str, payload : JsonValue } => Try(Delivery, Error)
	deliver! = |self, { subscription_id, destination, event_id, payload }| {
		config = restore!(self, subscription_id, destination)?
		response = send!(config, subscription_id, event_id, payload.to_str())?
		Ok(classify(response.status))
	}
}

Credentials : { url : Str, secret : Str, previous : Str, until : I64 }

rotate : Credentials, Str, I64 -> Credentials
rotate = |old, secret, now| {
	if old.secret != secret {
		return { ..old, secret, previous: old.secret, until: now + 300 }
	}
	if (old.until > now) old else { ..old, previous: "", until: 0 }
}

restore! : Webhook, Str, Destination => Try(Credentials, Webhook.Error)
restore! = |client, sid, destination| {
	text = Aead.open!(client.encryption_key, sid, destination.to_storage()) ? |_| InvalidCredentials
	decode_credentials(text)
}

decode_credentials : Str -> Try(Credentials, Webhook.Error)
decode_credentials = |text| {
	value = JsonValue.parse(text) ? |_| InvalidCredentials
	url = (value.get("url") ?? Null).as_str() ? |_| InvalidCredentials
	secret = (value.get("secret") ?? Null).as_str() ? |_| InvalidCredentials
	# Older envelopes omit both fields outside a rotation window.
	match (value.get("previous"), value.get("until")) {
		(Err(Missing), Err(Missing)) => Ok({ url, secret, previous: "", until: 0 })
		(Ok(String(previous)), Ok(stamp)) => {
			until = stamp.as_i64() ? |_| InvalidCredentials
			Ok({ url, secret, previous, until })
		}
		_ => Err(InvalidCredentials)
	}
}

expect decode_credentials(Json.to_str({ url: "legacy", secret: "a" })) == Ok({ url: "legacy", secret: "a", previous: "", until: 0 })
expect decode_credentials(Json.to_str({ url: "partial", secret: "a", previous: "b" })) == Err(InvalidCredentials)
expect {
	rotated = { url: "current", secret: "b", previous: "a", until: 300.I64 }
	decode_credentials(Json.to_str(rotated)) == Ok(rotated)
}

verify! : Webhook, Str, Credentials => Try(Destination, Webhook.Error)
verify! = |client, sid, config| {
	bytes = Random.bytes!(48) ? |_| Unavailable
	challenge = Codec.base64url_encode(bytes.take_first(32))
	event = "verify_${Codec.hex_encode(bytes.drop_first(32))}"
	body = Json.to_str({ type: "verification", challenge })
	# Prove ownership using just the new key. Dual signatures are for deliveries.
	result = send!({ ..config, previous: "", until: 0 }, sid, event, body)?
	if result.status < 200 or result.status >= 300 or !echoed(result.body, challenge) {
		return Err(ChallengeFailed)
	}
	sealed = Aead.seal!(client.encryption_key, sid, Json.to_str(config)) ? |_| Unavailable
	Destination.from_storage(sealed).map_err(|_| Unavailable)
}

echoed : Str, Str -> Bool
echoed = |body, expected| {
	data = JsonValue.parse(body) ?? Null
	actual = (data.get("challenge") ?? Null).as_str() ?? ""
	Codec.constant_time_eq(actual.to_utf8(), expected.to_utf8())
}

signature : Str, Str -> Try(Str, Webhook.Error)
signature = |secret, input| {
	if !secret.starts_with("whsec_") or secret.count_utf8_bytes() > 96 {
		return Err(InvalidCredentials)
	}
	key = Codec.base64_decode(secret.drop_prefix("whsec_")) ? |_| InvalidCredentials
	if key.len() < 24 or key.len() > 64 {
		return Err(InvalidCredentials)
	}
	Ok("v1,${Codec.base64_encode(Codec.hmac_sha256(key, input.to_utf8()))}")
}

identifier : Str -> Bool
identifier = |text| !text.is_empty() and text.count_utf8_bytes() <= 256 and text.to_utf8().all(|c|
	(c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '-' or c == '_')

send! : Credentials, Str, Str, Str => Try(PublicHttps.Response, Webhook.Error)
send! = |config, sid, event, body| {
	if !identifier(sid) or !identifier(event) or body.count_utf8_bytes() > 16384 {
		return Err(InvalidRequest)
	}
	now = UnixTime.now!().seconds_since_epoch()
	stamp = now.to_str()
	input = "${event}.${stamp}.${body}"
	current = signature(config.secret, input)?
	signed = if config.until > now {
		prior = signature(config.previous, input)?
		"${current} ${prior}"
	} else {
		current
	}
	headers = [
		{ name: "webhook-id", value: event },
		{ name: "webhook-timestamp", value: stamp },
		{ name: "webhook-signature", value: signed },
		{ name: "X-MCP-Subscription-Id", value: sid },
	]
	Ok(PublicHttps.post_json!({ url: config.url, body, headers })?)
}

classify : U16 -> Webhook.Delivery
classify = |status| match status {
	410 => Gone
	408 | 429 => Retryable(status)
	_ if status >= 200 and status < 300 => Accepted(status)
	_ if status >= 500 => Retryable(status)
	_ => Rejected(status)
}

expect Webhook.new({ encryption_key: "short" }).is_err()
expect Destination.from_storage("https://example.org").is_err()
expect Destination.from_storage("AAAA").is_err()
expect {
	encoded = Codec.base64_encode("a synthetic ciphertext with a nonce and tag".to_utf8())
	Destination.from_storage(encoded).map_ok(|dest| dest.to_storage()) == Ok(encoded)
}
expect signature("whsec_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=", "evt.123.{}") == Ok("v1,gYOehwQmMCBIA/KWIJhyhXG9jvv9CWRklSE5rWF/5Vk=")
expect signature("whsec_AAAA", "evt.123.{}").is_err()
expect !identifier("bad\nheader") and identifier("evt_123-ok")
expect !echoed("{\"challenge\":\"wrong\"}", "right")
expect {
	old = { url: "https://events.example", secret: "a", previous: "", until: 0.I64 }
	next = rotate(old, "b", 1)
	next.previous == "a" and next.until == 301 and rotate(next, "b", 2) == next and rotate(next, "b", 301).previous == ""
}
expect classify(204) == Accepted(204)
expect classify(410) == Gone
expect classify(429) == Retryable(429)
expect classify(503) == Retryable(503)
expect classify(302) == Rejected(302)
