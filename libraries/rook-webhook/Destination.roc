import pf.Aead

## The stored envelope is untrusted until the platform authenticates it
## against the subscription ID. Keep the ciphertext typed until storage.
Destination :: { sealed : Aead.Ciphertext }.{
	from_storage : Str -> Try(Destination, [InvalidDestination])
	from_storage = |text| {
		sealed = Aead.Ciphertext.from_base64(text) ? |_| InvalidDestination
		from_ciphertext(sealed)
	}

	from_ciphertext : Aead.Ciphertext -> Try(Destination, [InvalidDestination])
	from_ciphertext = |sealed| {
		if sealed.to_bytes().len() == 28 {
			return Err(InvalidDestination)
		}
		Ok(Destination.{ sealed: sealed })
	}

	ciphertext : Destination -> Aead.Ciphertext
	ciphertext = |dest| dest.sealed

	to_storage : Destination -> Str
	to_storage = |dest| dest.sealed.to_base64()

	to_inspect : Destination -> Str
	to_inspect = |_| "Destination(<redacted>)"
}
