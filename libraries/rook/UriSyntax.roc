## URI syntax (RFC 3986) that `Uri`, `Url` and `Origin` share.
UriSyntax :: [].{

	## Expects lower case, because a scheme is compared without case.
	is_scheme : List(U8) -> Bool
	is_scheme = |bytes|
		match bytes {
			[first, .. as others] => first >= 'a' and first <= 'z' and others.all(is_scheme_byte)
			[] => Bool.False
		}

	escape : Str, (U8 -> Bool) -> Str
	escape = |text, needs_escape| {
		bytes = text.to_utf8()
		if !bytes.any(needs_escape) {
			return text
		}
		var $out = List.with_capacity(bytes.len())
		for byte in bytes {
			if needs_escape(byte) {
				$out = $out.append('%').append(hex_digit(byte // 16)).append(hex_digit(byte % 16))
			} else {
				$out = $out.append(byte)
			}
		}
		Str.from_utf8_lossy($out)
	}
}

is_scheme_byte : U8 -> Bool
is_scheme_byte = |byte|
	(byte >= 'a' and byte <= 'z')
		or (byte >= '0' and byte <= '9')
		or byte == '+'
		or byte == '-'
		or byte == '.'

hex_digit : U8 -> U8
hex_digit = |n| if (n < 10) '0' + n else 'A' + n - 10

expect UriSyntax.is_scheme("https".to_utf8()) and UriSyntax.is_scheme("web+app.v2-x".to_utf8())
expect ["", "HTTPS", "1http", "+a", "ht tp", "é"].all(|text| !UriSyntax.is_scheme(text.to_utf8()))
expect UriSyntax.escape("a b/é", |byte| byte == ' ' or byte >= 0x80) == "a%20b/%C3%A9"
expect UriSyntax.escape("plain", |_| Bool.True) == "%70%6C%61%69%6E"
