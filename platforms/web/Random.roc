import Host

## Random bytes from the operating system. Use them for secrets, session
## ids, tokens and nonces.
Random :: [].{

	## Gives `count` random bytes, a maximum of 65,536. Gives `Unavailable` if
	## the operating system cannot supply them or `count` is too large.
	bytes! : U64 => Try(List(U8), [Unavailable])
	bytes! = |count| {
		bytes = Host.random_bytes!(count)
		if bytes.len() == count {
			Ok(bytes)
		} else {
			Err(Unavailable)
		}
	}
}
