import HttpHeaders
import Codec
import Password
import Req

## HTTP Basic authentication (RFC 7617). Not exposed.
BasicAuth :: [].{

	## The credentials of an `Authorization: Basic` header. `Bearer` counts as missing.
	credentials : Req -> Try({ user : Str, password : Password }, [Missing, Malformed])
	credentials = |req| match HttpHeaders.authorization(req.headers())? {
		Basic(encoded) => decode_credentials(encoded)
		Bearer(_) => Err(Missing)
	}

	challenge : Str -> Str
	challenge = |name| "Basic ${BasicAuth.realm(name)}, charset=\"UTF-8\""

	realm : Str -> Str
	realm = |name| "realm=\"${quoted_string(name)}\""

	## The user ends at the first `:`, so a password can hold colons.
	decode_credentials : Str -> Try({ user : Str, password : Password }, [Malformed])
	decode_credentials = |encoded| {
		bytes = base64_decode(encoded) ? |_| Malformed
		text = Str.from_utf8(bytes) ? |_| Malformed
		{ before, after } = text.split_first(":") ? |_| Malformed
		Ok({ user: before, password: Password.new(after) })
	}
}

## Accepts missing `=` padding, which some clients leave out.
base64_decode : Str -> Try(List(U8), [InvalidBase64])
base64_decode = |text| {
	padding =
		if text.contains("=") {
			""
		} else {
			match text.count_utf8_bytes() % 4 {
				2 => "=="
				3 => "="
				_ => ""
			}
		}
	Codec.base64_decode(text.concat(padding))
}

quoted_string : Str -> Str
quoted_string = |text| {
	var $out = []
	for byte in text.to_utf8() {
		if byte == '"' or byte == '\\' {
			$out = $out.append('\\').append(byte)
		} else if byte >= 0x20 and byte != 0x7F {
			$out = $out.append(byte)
		}
	}
	Str.from_utf8_lossy($out)
}

expect base64_decode("YWRtaW46czNjcmV0") == Ok("admin:s3cret".to_utf8())
expect base64_decode("YQ==") == Ok("a".to_utf8()) and base64_decode("YQ") == Ok("a".to_utf8())
expect base64_decode("YWI=") == Ok("ab".to_utf8()) and base64_decode("YWJj") == Ok("abc".to_utf8())
expect base64_decode("") == Ok([])
expect base64_decode("+/+/") == Ok([0xFB, 0xFF, 0xBF])
expect base64_decode("YQ=x") == Err(InvalidBase64)
expect base64_decode("Y") == Err(InvalidBase64)
expect base64_decode("YQ===") == Err(InvalidBase64)
expect base64_decode("YWJj=") == Err(InvalidBase64)
expect base64_decode("YW Jj") == Err(InvalidBase64)
expect base64_decode("YW-j") == Err(InvalidBase64)

expect quoted_string("a\"b\\c\td") == "a\\\"b\\\\cd"

expect
	match BasicAuth.decode_credentials(Codec.base64_encode("admin:s3cret:with colon".to_utf8())) {
		Ok({ user, password }) => user == "admin" and password.reveal() == "s3cret:with colon" and password.matches(Codec.sha256("s3cret:with colon".to_utf8()))
		Err(_) => False
	}

expect [Codec.base64_encode("no colon".to_utf8()), "%%%", "/w=="].all(
	|encoded|
		match BasicAuth.decode_credentials(encoded) {
			Err(Malformed) => True
			_ => False
		},
)
