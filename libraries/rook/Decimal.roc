## Read decimal numbers from untrusted text: ASCII digits with an optional `-`.
##
## Unlike Roc's `U64.from_str`, it refuses `"0x10"`, `"1_000"`, `"+5"` and `"1e3"`, so a
## number does not have many spellings. Leading zeros are allowed, except in the
## `canonical_` readers.
##
## `InvalidDecimal` means the text has another form; `OutOfRange` means the type cannot
## hold the number.
##
## ```roc
## Decimal.u64("42")    # Ok(42)
## Decimal.u64("0x10")  # Err(InvalidDecimal)
## Decimal.u16("70000") # Err(OutOfRange)
## Decimal.i64("-7")    # Ok(-7)
## Decimal.dec("19.99") # Ok(19.99)
## ```
Decimal :: [].{

	u8 : Str -> Try(U8, [InvalidDecimal, OutOfRange])
	u8 = |text| read_digits(text, U8.from_str)

	u16 : Str -> Try(U16, [InvalidDecimal, OutOfRange])
	u16 = |text| read_digits(text, U16.from_str)

	u64 : Str -> Try(U64, [InvalidDecimal, OutOfRange])
	u64 = |text| read_digits(text, U64.from_str)

	## Accepts only the spelling that `to_str` prints, so an id has one URL.
	canonical_u64 : Str -> Try(U64, [InvalidDecimal, OutOfRange])
	canonical_u64 = |text| {
		number = Decimal.u64(text)?
		if (number.to_str() == text) Ok(number) else Err(InvalidDecimal)
	}

	## A TCP port, 1 to 65535.
	port : Str -> Try(U16, [InvalidDecimal, OutOfRange])
	port = |text| {
		if text.count_utf8_bytes() > 5 and is_digits(text) {
			return Err(OutOfRange)
		}
		number = Decimal.u16(text)?
		if (number == 0) Err(OutOfRange) else Ok(number)
	}

	i64 : Str -> Try(I64, [InvalidDecimal, OutOfRange])
	i64 = |text|
		if is_digits(text.drop_prefix("-")) {
			I64.from_str(text).map_err(|_| OutOfRange)
		} else {
			Err(InvalidDecimal)
		}

	## Accepts only the spelling that `to_str` prints, so an id has one URL.
	canonical_i64 : Str -> Try(I64, [InvalidDecimal, OutOfRange])
	canonical_i64 = |text| {
		number = Decimal.i64(text)?
		if (number.to_str() == text) Ok(number) else Err(InvalidDecimal)
	}

	## A number with at most one `.`, such as `19.99`, `-0.5`, `.5` or `2.`. More than
	## 18 digits after the `.` is `OutOfRange`.
	dec : Str -> Try(Dec, [InvalidDecimal, OutOfRange])
	dec = |text| {
		negative = text.starts_with("-")
		unsigned = text.drop_prefix("-")
		(whole, fraction) =
			match unsigned.split_first(".") {
				Ok({ before, after }) => (before, after)
				Err(_) => (unsigned, "")
			}
		well_formed =
			(is_digits(whole) or whole.is_empty())
				and (is_digits(fraction) or fraction.is_empty())
				and !(whole.is_empty() and fraction.is_empty())
		if well_formed {
			sign = if (negative) "-" else ""
			whole_digits = if (whole.is_empty()) "0" else whole
			fraction_digits = if (fraction.is_empty()) "0" else fraction
			Dec.from_str("${sign}${whole_digits}.${fraction_digits}").map_err(|_| OutOfRange)
		} else {
			Err(InvalidDecimal)
		}
	}
}

## Call this only with ASCII digits, so `from_str` never sees the other spellings it
## accepts.
read_digits : Str, (Str -> Try(a, err)) -> Try(a, [InvalidDecimal, OutOfRange])
read_digits = |digits, from_str|
	if is_digits(digits) {
		from_str(digits).map_err(|_| OutOfRange)
	} else {
		Err(InvalidDecimal)
	}

is_digits : Str -> Bool
is_digits = |text| !text.is_empty() and text.to_utf8().all(|byte| byte >= '0' and byte <= '9')

expect Decimal.u64("0") == Ok(0) and Decimal.u64("42") == Ok(42) and Decimal.u64("007") == Ok(7)
expect Decimal.u64("18446744073709551615") == Ok(U64.highest)
expect Decimal.u64("18446744073709551616") == Err(OutOfRange)

expect
	["", "+5", "-5", "0x10", "0X10", "0b11", "0o17", "1_000", "1e3", "1E3", "1.0", " 5", "5 ", "5\n", "five", "٣", "１"]
		.all(|text| Decimal.u64(text) == Err(InvalidDecimal))

expect Decimal.u8("255") == Ok(255) and Decimal.u8("256") == Err(OutOfRange)
expect Decimal.u8("0x7f") == Err(InvalidDecimal)
expect Decimal.u16("65535") == Ok(65_535) and Decimal.u16("65536") == Err(OutOfRange)
expect Decimal.u16("8_080") == Err(InvalidDecimal)
expect Decimal.port("1") == Ok(1) and Decimal.port("8080") == Ok(8_080)
expect Decimal.port("00443") == Ok(443) and Decimal.port("65535") == Ok(65_535)
expect ["0", "00000", "65536", "000080", "99999"].all(|text| Decimal.port(text) == Err(OutOfRange))

expect
	["", "+80", "-80", "0x50", "8_0", "8e1", " 80", "80 "]
		.all(|text| Decimal.port(text) == Err(InvalidDecimal))

expect Decimal.i64("-7") == Ok(-7) and Decimal.i64("12") == Ok(12) and Decimal.i64("-0") == Ok(0)
expect Decimal.i64("-9223372036854775808") == Ok(I64.lowest)
expect Decimal.i64("9223372036854775808") == Err(OutOfRange)

expect
	["", "-", "+5", "--1", "-+1", "+-1", "- 1", "0b11", "-0x10", "-1_0", "1e3", "1.0", "1 000"]
		.all(|text| Decimal.i64(text) == Err(InvalidDecimal))

expect Decimal.dec("19.99") == Ok(19.99) and Decimal.dec("-0.5") == Ok(-0.5)
expect Decimal.dec("3") == Ok(3.0)
expect Decimal.dec(".5") == Ok(0.5) and Decimal.dec("-.5") == Ok(-0.5)
expect Decimal.dec("2.") == Ok(2.0)
expect Decimal.dec("999999999999999999999999") == Err(OutOfRange)
expect Decimal.dec("0.1234567890123456789") == Err(OutOfRange)

expect
	["", ".", "-", "-.", "+2", "+2.", "1e3", "1,5", "1.2.3", "1_0", "0x1", "- 1", "NaN", "inf", " 1"]
		.all(|text| Decimal.dec(text) == Err(InvalidDecimal))

expect Decimal.canonical_u64("0") == Ok(0) and Decimal.canonical_u64("007") == Err(InvalidDecimal)
expect Decimal.canonical_i64("-7") == Ok(-7) and Decimal.canonical_i64("-0") == Err(InvalidDecimal)
expect Decimal.canonical_u64("18446744073709551615") == Ok(U64.highest)
expect Decimal.canonical_i64("-9223372036854775808") == Ok(I64.lowest)
expect Decimal.canonical_u64("18446744073709551616") == Err(OutOfRange)
expect Decimal.canonical_i64("9223372036854775808") == Err(OutOfRange)
