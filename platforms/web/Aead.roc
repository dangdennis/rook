import Host

## AES-256-GCM for short UTF-8 values. Use a private, 64-digit hexadecimal
## key. Keep associated data stable and distinct for each record.
Aead :: [].{
	seal! : Str, Str, Str => Try(Str, [Unavailable])
	seal! = |key, context, plaintext| {
		result = Host.aead_seal!(key, context, plaintext)
		if (result.is_empty()) Err(Unavailable) else Ok(result)
	}

	open! : Str, Str, Str => Try(Str, [InvalidCiphertext])
	open! = |key, context, sealed| {
		result = Host.aead_open!(key, context, sealed)
		if (result.starts_with("ok:")) Ok(result.drop_prefix("ok:")) else Err(InvalidCiphertext)
	}
}
