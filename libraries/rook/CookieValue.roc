import Codec
import CookieName
import KeyRing
import Secret

## The value formats that `Cookie` and `Session` share. Not exposed.
CookieValue :: [].{

	## The most bytes of name and value that every browser keeps.
	max_bytes : U64
	max_bytes = 4096

	## Keeps a signed cookie from passing as a session, and the other way round.
	Kind : [Signed, Session]

	encode : Str -> Str
	encode = |text| Codec.base64url_encode(text.to_utf8())

	decode : Str -> Try(Str, [BadEncoding])
	decode = |value| {
		bytes = Codec.base64url_decode(value) ? |_| BadEncoding
		Str.from_utf8(bytes).map_err(|_| BadEncoding)
	}

	## `prefix.payload.mac`, with a MAC over the prefix, the text and the cookie's name.
	sign : KeyRing, Kind, CookieName, { prefix : Str, text : Str } -> Str
	sign = |keys, kind, name, { prefix, text }| {
		body = "${prefix}.${encode(text)}"
		mac = keys.sign(purpose(kind), Secret.framed(name.to_str(), body.to_utf8()))
		"${body}.${mac.to_base64url()}"
	}

	## The prefix and still-encoded payload, if any key of the ring signed them for this
	## kind and name. A value over `max_bytes` is refused before any work.
	verify : KeyRing, Kind, CookieName, Str -> Try({ prefix : Str, payload : Str }, [BadSignature])
	verify = |keys, kind, name, value| {
		if value.count_utf8_bytes() > max_bytes {
			return Err(BadSignature)
		}
		{ before: body, after: signature } = value.split_last(".") ? |_| BadSignature
		mac = Codec.Mac.from_base64url(signature) ? |_| BadSignature
		if !keys.verify(purpose(kind), Secret.framed(name.to_str(), body.to_utf8()), mac) {
			return Err(BadSignature)
		}
		{ before: prefix, after: payload } = body.split_first(".") ? |_| BadSignature
		Ok({ prefix, payload })
	}
}

purpose : CookieValue.Kind -> Str
purpose = |kind| match kind {
	Signed => "rook.cookie.v2"
	Session => "rook.session"
}
