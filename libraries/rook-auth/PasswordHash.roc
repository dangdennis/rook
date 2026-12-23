import pf.Password as NativePassword
import rook.Codec
import rook.Decimal
import rook.Password

## A stored Argon2id password hash in PHC format. A password that a client sent is a
## rook `Password` instead.
PasswordHash :: { value : Str }.{

	Error : NativePassword.Error

	## Accept an Argon2id v19 hash with bounded costs. Others are `InvalidHash`.
	parse : Str -> Try(PasswordHash, Error)
	parse = |value| match value.split_on("$") {
		["", "argon2id", "v=19", cost, salt, digest] =>
		# A 16-byte salt and a 32-byte digest, in unpadded base64.
			if valid_cost(cost) and is_base64(salt, 22, "==") and is_base64(digest, 43, "=") {
				Ok(PasswordHash.{ value })
			} else {
				Err(InvalidHash)
			}
		_ => Err(InvalidHash)
	}

	encoded : PasswordHash -> Str
	encoded = |stored| stored.value

	## Hash 1 to 4096 bytes with Argon2id, 64 MiB, two passes and a random salt.
	hash! : Password => Try(PasswordHash, Error)
	hash! = |password| {
		encoded_hash = NativePassword.hash!(password.reveal())?
		parse(encoded_hash).map_err(|_| ProviderUnavailable)
	}

	## Proof that a password matched its hash. Only `verify!` makes one, and
	## `Logins.start!` needs one, so a login cannot start without the check.
	Verified :: [Verified]

	## A provider failure is an error, not a `Mismatch`.
	verify! : PasswordHash, Password => Try([Match(Verified), Mismatch], Error)
	verify! = |stored, password|
		if NativePassword.verify!(stored.value, password.reveal())? {
			Ok(Match(Verified.Verified))
		} else {
			Ok(Mismatch)
		}

	to_inspect : PasswordHash -> Str
	to_inspect = |_| "PasswordHash(<redacted>)"
}

## Unpadded base64 of `length` characters, which `padding` completes.
is_base64 : Str, U64, Str -> Bool
is_base64 = |text, length, padding|
	text.count_utf8_bytes() == length and Codec.base64_decode(text.concat(padding)).is_ok()

## 19 to 64 MiB of memory (in KiB), 2 to 4 passes and 1 to 4 lanes.
valid_cost = |cost| match cost.split_on(",") {
	[memory, passes, lanes] => {
		bounded(memory, "m=", 19456, 65536) and bounded(passes, "t=", 2, 4) and bounded(lanes, "p=", 1, 4)
	}
	_ => False
}

bounded : Str, Str, U64, U64 -> Bool
bounded = |field, prefix, min, max| {
	value = field.drop_prefix(prefix)
	match Decimal.u64(value) {
		Ok(n) => n >= min and n <= max and field == prefix.concat(n.to_str())
		Err(_) => False
	}
}

expect valid_cost("m=19456,t=2,p=1") and valid_cost("m=65536,t=3,p=4")
expect !valid_cost("m=65537,t=2,p=1") and !valid_cost("m=19456,t=999,p=1") and !valid_cost("m=19456,t=2,p=5")
expect !valid_cost("m=+19456,t=2,p=1") and !valid_cost("m=19456,t=0x2,p=1") and !valid_cost("m=19_456,t=2,p=1") and !valid_cost("m=19456,t=02,p=1")

expect {
	value = "$argon2id$v=19$m=19456,t=2,p=1$wmppRQMiRaEyT2EjBfSvyA$yfkv9jnkinbF+gCxB+y5g8sQzlA57RVGt6kmkDeeEtg"
	match PasswordHash.parse(value) {
		Ok(stored) => stored.encoded() == value and Str.inspect(stored) == "PasswordHash(<redacted>)"
		Err(_) => False
	}
}
