import pf.Random
import rook.Codec

## A secret bearer token: 32 random bytes as 64 lowercase hex digits. Give it to its
## holder once and store only its `digest`, which cannot be used as a token.
Token :: Str.{

	## Gives `Unavailable` if the system cannot supply random bytes.
	new! : () => Try(Token, [Unavailable])
	new! = || {
		bytes = Random.bytes!(32) ? |_| Unavailable
		Ok(Token.(Codec.hex_encode(bytes)))
	}

	## Read a presented token: exactly 64 hex digits, in either case.
	parse : Str -> Try(Token, [InvalidToken])
	parse = |text| {
		bytes = text.to_utf8()
		if bytes.len() == 64 and bytes.all(is_hex) {
			Ok(Token.(Str.from_utf8_lossy(bytes.map(lower))))
		} else {
			Err(InvalidToken)
		}
	}

	to_str : Token -> Str
	to_str = |Token.(text)| text

	## The SHA-256 of the token in hex: the value to store.
	digest : Token -> Str
	digest = |Token.(text)| Codec.sha256_hex(text.to_utf8())

	to_inspect : Token -> Str
	to_inspect = |_| "Token(<redacted>)"
}

is_hex : U8 -> Bool
is_hex = |b| (b >= '0' and b <= '9') or (b >= 'a' and b <= 'f') or (b >= 'A' and b <= 'F')

lower : U8 -> U8
lower = |b| if (b >= 'A' and b <= 'F') b + 32 else b

expect Token.parse(Str.from_utf8_lossy(List.repeat('a', 64))).map_ok(Token.digest) == Ok(Codec.sha256_hex(List.repeat('a', 64)))
expect Token.parse(Str.from_utf8_lossy(List.repeat('A', 64))).map_ok(Token.to_str) == Ok(Str.from_utf8_lossy(List.repeat('a', 64)))
expect Token.parse("short").is_err()
expect Token.parse(Str.from_utf8_lossy(List.repeat('g', 64))).is_err()
expect Token.parse(Str.from_utf8_lossy(List.repeat('a', 65))).is_err()
expect match Token.parse(Str.from_utf8_lossy(List.repeat('b', 64))) {
	Ok(token) => Str.inspect(token) == "Token(<redacted>)"
	Err(_) => Bool.False
}
