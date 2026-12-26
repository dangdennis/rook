import http.Header
import rook.Codec

## Checks that a webhook delivery came from Stripe. A `Verified` body can
## come only from `verify`, and `Event.read` and `ThinEvent.read` take only a
## `Verified` body, so code cannot act on an unchecked event.
##
## ```roc
## hook = Webhook.from_secret(secret)?        # the endpoint's `whsec_...`
## verified = hook.verify(req_headers, body, now_seconds)?
## event = Event.read(verified)?
## ```
##
## Stripe sends `Stripe-Signature: t=<unix time>,v1=<hex>,...`. The
## signature is HMAC-SHA256 over `<t>.<body>` with the whole secret's text
## as the key. Only `v1` entries count: `v0` (sandbox) and debug entries
## (`secret`, `destination`, `payload`) are ignored, so a forged delivery
## cannot downgrade the check. While a secret is rolling, Stripe sends one
## `v1` per active secret and any match passes. A timestamp more than five
## minutes from `now_seconds`, either way, is refused, so a captured
## delivery cannot be replayed later. Stripe can deliver one event twice or
## out of order: keep the event ids you have handled.
Webhook :: { key : List(U8) }.{

	## A body whose signature checked out.
	Verified :: { body : List(U8) }.{

		## The exact bytes Stripe sent.
		body : Verified -> List(U8)
		body = |verified| verified.body
	}

	## How far the timestamp may be from the clock: 300 seconds, Stripe's
	## own default. There is no way to turn the check off.
	tolerance_seconds : U64
	tolerance_seconds = 300

	## Reads an endpoint's signing secret, which starts with `whsec_`.
	## Anything else gives `InvalidSecret`.
	from_secret : Str -> Try(Webhook, [InvalidSecret])
	from_secret = |secret| {
		text = secret.trim()
		bytes = text.to_utf8()
		if text.starts_with("whsec_") and bytes.len() >= 16 and bytes.all(|b| b > 0x20 and b < 0x7F) {
			Ok(Webhook.{ key: bytes })
		} else {
			Err(InvalidSecret)
		}
	}

	## Checks a delivery's headers and raw body (the exact bytes received,
	## before any JSON parsing). `now_seconds` is the current Unix time.
	verify : Webhook, List(Header), List(U8), U64 -> Try(Webhook.Verified, [MissingHeader(Str), InvalidHeader, StaleTimestamp, InvalidSignature])
	verify = |hook, headers, body, now_seconds| {
		header = signature_header(headers)?
		{ stamp, signatures } = parse_header(header)?
		sent = U64.from_str(stamp) ? |_| InvalidHeader
		gap = if (sent > now_seconds) sent - now_seconds else now_seconds - sent
		if gap > tolerance_seconds {
			return Err(StaleTimestamp)
		}
		expected = Codec.hmac_sha256(hook.key, "${stamp}.".to_utf8().concat(body))
		matched = signatures.any(
			|given|
				match Codec.hex_decode(given) {
					Ok(bytes) => Codec.constant_time_eq(bytes, expected)
					Err(_) => False
				},
		)
		if (matched) Ok(Verified.{ body }) else Err(InvalidSignature)
	}
}

## The `Stripe-Signature` header, named in any case. A missing or empty
## header, or one sent twice, is missing.
signature_header : List(Header) -> Try(Str, [MissingHeader(Str)])
signature_header = |headers| {
	values = headers.keep_if(|h| h.name.with_ascii_lowercased() == "stripe-signature").map(|h| h.value.trim())
	match values {
		[value] if !value.is_empty() => Ok(value)
		_ => Err(MissingHeader("stripe-signature"))
	}
}

## The one `t` entry and every `v1` entry. Entries are read in any order
## and unknown ones are skipped. No `t`, two `t`s, no `v1` or more than 16
## entries is `InvalidHeader`.
parse_header : Str -> Try({ stamp : Str, signatures : List(Str) }, [InvalidHeader])
parse_header = |header| {
	entries = header.split_on(",")
	if entries.len() > 16 {
		return Err(InvalidHeader)
	}
	found = entries.fold(
		{ stamps: [], signatures: [] },
		|acc, entry|
			match entry.trim().split_first("=") {
				Ok({ before: "t", after }) => { ..acc, stamps: acc.stamps.append(after) }
				Ok({ before: "v1", after }) => { ..acc, signatures: acc.signatures.append(after) }
				_ => acc
			},
	)
	match found.stamps {
		[stamp] if !found.signatures.is_empty() => Ok({ stamp, signatures: found.signatures })
		_ => Err(InvalidHeader)
	}
}

# Vectors made with `openssl dgst -sha256 -hmac <secret>` over `<t>.<body>`.
test_secret : Str
test_secret = "whsec_test_0123456789abcdefghijklmnop"

test_body : List(U8)
test_body = "{\"id\":\"evt_1\",\"object\":\"event\"}".to_utf8()

good : Str
good = "2ae395dea9d3f9705c724e2e0541cea601c2d2e1714d08a81fe44e0269c9c627"

other_secret_signature : Str
other_secret_signature = "eff8d963a73187c1fa9b728db97e0b5b0adadc2975da4da834f310558bb02fc4"

signed : Str -> List(Header)
signed = |value| [{ name: "Stripe-Signature", value }]

check : List(Header), List(U8), U64 -> Try(List(U8), [MissingHeader(Str), InvalidHeader, StaleTimestamp, InvalidSignature, InvalidSecret])
check = |headers, body, now| {
	hook = Webhook.from_secret(test_secret)?
	verified = hook.verify(headers, body, now)?
	Ok(verified.body())
}

expect check(signed("t=1798765432,v1=${good}"), test_body, 1798765432) == Ok(test_body)

# Entries come in any order, with debug entries and a sandbox `v0`.
expect check(signed("v0=abcd, secret=whsec_****mnop,v1=${good},t=1798765432,destination=we_1,payload=a25aefc6"), test_body, 1798765500) == Ok(test_body)

# During a secret roll one of several `v1` entries matches.
expect check(signed("t=1798765432,v1=${other_secret_signature},v1=${good}"), test_body, 1798765432) == Ok(test_body)

# Only `v1` counts: a matching signature under another scheme fails.
expect check(signed("t=1798765432,v0=${good}"), test_body, 1798765432) == Err(InvalidHeader)

expect check(signed("t=1798765432,v2=${good},v1=${other_secret_signature}"), test_body, 1798765432) == Err(InvalidSignature)

# A changed body, a changed timestamp or another secret's signature fails.
expect check(signed("t=1798765432,v1=${good}"), "{\"id\":\"evt_2\",\"object\":\"event\"}".to_utf8(), 1798765432) == Err(InvalidSignature)

expect check(signed("t=1798765433,v1=${good}"), test_body, 1798765432) == Err(InvalidSignature)

expect check(signed("t=1798765432,v1=${other_secret_signature}"), test_body, 1798765432) == Err(InvalidSignature)

expect check(signed("t=1798765432,v1=not-hex"), test_body, 1798765432) == Err(InvalidSignature)

# Five minutes either way is the limit.
expect check(signed("t=1798765432,v1=${good}"), test_body, 1798765432 + 300) == Ok(test_body)

expect check(signed("t=1798765432,v1=${good}"), test_body, 1798765432 + 301) == Err(StaleTimestamp)

expect check(signed("t=1798765432,v1=${good}"), test_body, 1798765432 - 301) == Err(StaleTimestamp)

# Malformed headers.
expect check([], test_body, 1798765432) == Err(MissingHeader("stripe-signature"))

expect check(signed("t=1798765432,v1=${good}").concat(signed("t=1,v1=00")), test_body, 1798765432) == Err(MissingHeader("stripe-signature"))

expect check(signed("t=1798765432,t=1798765432,v1=${good}"), test_body, 1798765432) == Err(InvalidHeader)

expect check(signed("v1=${good}"), test_body, 1798765432) == Err(InvalidHeader)

expect check(signed("t=soon,v1=${good}"), test_body, 1798765432) == Err(InvalidHeader)

expect check(signed(Str.join_with(List.repeat("v1=00", 17), ",")), test_body, 1798765432) == Err(InvalidHeader)

expect
	match (Webhook.from_secret("test_0123456789abcdefghijklmnop"), Webhook.from_secret("whsec_short"), Webhook.from_secret("whsec_with a space in it")) {
		(Err(InvalidSecret), Err(InvalidSecret), Err(InvalidSecret)) => True
		_ => False
	}
