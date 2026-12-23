import Codec

## The app's signing key for cookies, sessions and CSRF tokens: at least 32 bytes. The
## length is checked, not the randomness, so generate a key with `openssl rand -hex 32`
## and read it from the environment:
##
## ```roc
## init! = || {
##     keys = Settings.keys!("SECRET_KEY", Hex) ? |InvalidSetting(message)| Fail(message)
##     Ok({ session: Session.config(keys) })
## }
## ```
##
## Literals are for tests and local development only. `Str.inspect` hides the key. Use a
## `KeyRing` to rotate keys.
Secret :: { key : List(U8) }.{

	## For tests and local development only: everyone who can read the source knows it.
	from_quote : Str -> Try(Secret, [BadQuotedBytes(Str)])
	from_quote = |text|
		from_str(text).map_err(
			|SecretTooShort(length)| BadQuotedBytes("a secret has at least 32 bytes, and this one has ${length.to_str()}"),
		)

	## Fewer than 32 bytes give `SecretTooShort` with their count.
	from_bytes : List(U8) -> Try(Secret, [SecretTooShort(U64)])
	from_bytes = |bytes|
		if bytes.len() >= 32 {
			Ok({ key: bytes })
		} else {
			Err(SecretTooShort(bytes.len()))
		}

	## Prefer `from_hex` or `from_base64` for a generated key: a typed passphrase of 32
	## letters holds far fewer than 32 random bytes.
	from_str : Str -> Try(Secret, [SecretTooShort(U64)])
	from_str = |text| from_bytes(text.to_utf8())

	## Decode the output of `openssl rand -hex 32`.
	from_hex : Str -> Try(Secret, [InvalidHex, SecretTooShort(U64)])
	from_hex = |text| {
		bytes = Codec.hex_decode(text.trim())?
		from_bytes(bytes)
	}

	## Decode the output of `openssl rand -base64 32`.
	from_base64 : Str -> Try(Secret, [InvalidBase64, SecretTooShort(U64)])
	from_base64 = |text| {
		bytes = Codec.base64_decode(text.trim())?
		from_bytes(bytes)
	}

	## HMAC-SHA256 of a message, separated by purpose: a signature made for
	## `"rook.session"` never verifies for `"rook.cookie"`.
	sign : Secret, Str, List(U8) -> Codec.Mac
	sign = |secret, purpose, message|
		Codec.Mac.from_bytes(Codec.hmac_sha256(secret.key, framed(purpose, message)))

	## Whether `mac` is `sign(secret, purpose, message)`, in constant time.
	verify : Secret, Str, List(U8), Codec.Mac -> Bool
	verify = |secret, purpose, message, mac| sign(secret, purpose, message) == mac

	## Sign this, not `label` and `rest` joined, when a message has two parts: then
	## `("ab", "c")` and `("a", "bc")` give different bytes. The result is the length of
	## `label`, `:`, `label` and `rest`, such as `7:user_id42`.
	framed : Str, List(U8) -> List(U8)
	framed = |label, rest| {
		length = label.count_utf8_bytes().to_str()
		"${length}:${label}".to_utf8().concat(rest)
	}

	## Compares in constant time when the lengths are equal.
	is_eq : Secret, Secret -> Bool
	is_eq = |a, b| Codec.constant_time_eq(a.key, b.key)

	to_inspect : Secret -> Str
	to_inspect = |_| "Secret(<redacted>)"
}

test_secret : Secret
test_secret = "an example secret of 32+ bytes!!"

expect Secret.from_bytes(List.repeat(7, 31)) == Err(SecretTooShort(31))
expect Secret.from_bytes(List.repeat(7, 32)).is_ok()
expect Secret.from_bytes([]) == Err(SecretTooShort(0))
expect Secret.from_str("too short") == Err(SecretTooShort(9))
expect Secret.from_str("0123456789abcdef0123456789abcdef").is_ok()
expect Secret.from_quote("0123456789abcdef0123456789abcdef") == Secret.from_str("0123456789abcdef0123456789abcdef")
expect Secret.from_quote("0123456789abcdef0123456789abcde") == Err(BadQuotedBytes("a secret has at least 32 bytes, and this one has 31"))
expect Secret.from_quote("") == Err(BadQuotedBytes("a secret has at least 32 bytes, and this one has 0"))
expect Secret.from_hex("00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff\n").is_ok()
expect Secret.from_hex("00112233445566778899aabbccddeeff") == Err(SecretTooShort(16))
expect Secret.from_hex("not hex") == Err(InvalidHex)
expect Secret.from_base64("q83vASNFZ4mrze8BI0VniavN7wEjRWeJq83vASNFZ4k=").is_ok()
expect Secret.from_base64("q83vASNFZ4mrze8BI0VniQ==") == Err(SecretTooShort(16))
expect Secret.from_base64("q83vASNFZ4mrze8BI0VniQ") == Err(InvalidBase64)

expect Str.inspect(test_secret) == "Secret(<redacted>)"
expect !Str.inspect({ secret: test_secret }).contains("example")

expect Secret.sign(test_secret, "rook.cookie", "m".to_utf8()).to_bytes() == Codec.hmac_sha256("an example secret of 32+ bytes!!".to_utf8(), "11:rook.cookiem".to_utf8())
expect Secret.framed("user_id", "1802592000000.NDI".to_utf8()) == "7:user_id1802592000000.NDI".to_utf8()
expect Secret.framed("é", "x".to_utf8()) == "2:éx".to_utf8()
expect Secret.framed("", []) == "0:".to_utf8()
expect Secret.framed("a", "bc".to_utf8()) != Secret.framed("ab", "c".to_utf8())
expect Secret.sign(test_secret, "a", "bc".to_utf8()) != Secret.sign(test_secret, "ab", "c".to_utf8())
expect Secret.sign(test_secret, "session", "x".to_utf8()) != Secret.sign(test_secret, "cookie", "x".to_utf8())
expect Secret.sign(test_secret, "p", "x".to_utf8()).to_bytes().len() == 32
expect Str.inspect(Secret.sign(test_secret, "p", "x".to_utf8())) == "Mac(<redacted>)"

expect {
	mac = Secret.sign(test_secret, "p", "message".to_utf8())
	other : Secret
	other = "another example secret of 32+ by"
	Secret.verify(test_secret, "p", "message".to_utf8(), mac)
		and !Secret.verify(test_secret, "p", "messagE".to_utf8(), mac)
		and !Secret.verify(test_secret, "q", "message".to_utf8(), mac)
		and !Secret.verify(other, "p", "message".to_utf8(), mac)
		and !Secret.verify(test_secret, "p", "message".to_utf8(), Codec.Mac.from_bytes(mac.to_bytes().drop_last(1)))
		and !Secret.verify(test_secret, "p", "message".to_utf8(), Codec.Mac.from_bytes([]))
}
