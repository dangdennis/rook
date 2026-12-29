import rook.Codec

## The stored envelope is untrusted. Check its encoding here. The platform
## authenticates it against the subscription ID before using any credentials.
Destination :: { sealed : Str }.{
	from_storage : Str -> Try(Destination, [InvalidDestination])
	from_storage = |sealed| {
		if sealed.count_utf8_bytes() > 16384 {
			return Err(InvalidDestination)
		}
		bytes = Codec.base64_decode(sealed) ? |_| InvalidDestination
		if bytes.len() <= 28 {
			return Err(InvalidDestination)
		}
		Ok(Destination.{ sealed: sealed })
	}

	to_storage : Destination -> Str
	to_storage = |dest| dest.sealed

	to_inspect : Destination -> Str
	to_inspect = |_| "Destination(<redacted>)"
}
