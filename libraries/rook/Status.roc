## An HTTP status code from 100 to 599. Literals are checked at compile time; use
## `from_u16` for run-time numbers, and `to_u16` to compare with a range.
Status :: U16.{

	from_numeral : Numeral -> Try(Status, [InvalidNumeral(Str)])
	from_numeral = |numeral|
		match U16.from_numeral(numeral) {
			Ok(code) if is_valid(code) => Ok(Status.(code))
			_ => Err(InvalidNumeral("an HTTP status is from 100 to 599"))
		}

	from_u16 : U16 -> Try(Status, [InvalidStatus])
	from_u16 = |code| if (is_valid(code)) Ok(Status.(code)) else Err(InvalidStatus)

	to_u16 : Status -> U16
	to_u16 = |Status.(code)| code

	to_str : Status -> Str
	to_str = |Status.(code)| code.to_str()

	is_eq : Status, Status -> Bool
	is_eq = |Status.(a), Status.(b)| a == b

	to_inspect : Status -> Str
	to_inspect = |Status.(code)| code.to_str()

	encoder_for : encoding -> (Status, state -> Try(state, err))
		where [encoding.encode_u16 : U16, state -> Try(state, err)]
	encoder_for = |_| {
		Encoding : encoding
		|Status.(code), state| Encoding.encode_u16(code, state)
	}
}

is_valid : U16 -> Bool
is_valid = |code| code >= 100 and code <= 599

expect Status.from_u16(404).map_ok(|code| code.to_u16()) == Ok(404)
expect Status.from_u16(100).is_ok() and Status.from_u16(599).is_ok()
expect Status.from_u16(99) == Err(InvalidStatus)
expect Status.from_u16(600) == Err(InvalidStatus)
expect Status.from_u16(4040) == Err(InvalidStatus)

expect {
	created : Status
	created = 201
	created.to_u16() == 201
		and created == 201
		and Str.inspect(created) == "201"
		and created.to_str() == "201"
}

expect {
	gone : Status
	gone = 410
	Json.to_str({ status: gone }) == "{\"status\":410}"
}
