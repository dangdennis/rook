## Bytes in a parameter or a field of a row.
Blob :: { bytes : List(U8) }.{
	from_bytes : List(U8) -> Blob
	from_bytes = |bytes| Blob.{ bytes }

	to_bytes : Blob -> List(U8)
	to_bytes = |blob| blob.bytes

	is_eq : Blob, Blob -> Bool
	is_eq = |a, b| a.bytes == b.bytes

	parser_for : encoding -> (state -> Try({ value : Blob, rest : state }, err))
		where [encoding.parse_bytes : encoding, state -> Try({ value : List(U8), rest : state }, err)]
	parser_for = |encoding| {
		Encoding : encoding
		|state| {
			parsed = Encoding.parse_bytes(encoding, state)?
			Ok({ value: Blob.{ bytes: parsed.value }, rest: parsed.rest })
		}
	}

	encoder_for : encoding -> (Blob, state -> Try(state, err))
		where [encoding.encode_bytes : List(U8), state -> Try(state, err)]
	encoder_for = |_encoding| {
		Encoding : encoding
		|blob, state| Encoding.encode_bytes(blob.bytes, state)
	}
}
