import Host

## Password hashing and verification using the native host's Argon2id provider.
Password :: [].{
	Error : [InvalidHash, InvalidPassword, ProviderUnavailable]

	## Hash 1–4096 UTF-8 bytes with a fresh salt, 64 MiB of memory and two passes.
	hash! : Str => Try(Str, Error)
	hash! = |plaintext| {
		result = Host.password_hash!(plaintext)
		if result.starts_with("$argon2id$") {
			Ok(result)
		} else {
			Err(error(result))
		}
	}

	## Verify a bounded Argon2id PHC string. A password mismatch returns Ok(False).
	verify! : Str, Str => Try(Bool, Error)
	verify! = |encoded, plaintext| match Host.password_verify!(encoded, plaintext) {
		"match" => Ok(True)
		"mismatch" => Ok(False)
		result => Err(error(result))
	}
}

error : Str -> Password.Error
error = |result| match result {
	"InvalidHash" => InvalidHash
	"InvalidPassword" => InvalidPassword
	_ => ProviderUnavailable
}
