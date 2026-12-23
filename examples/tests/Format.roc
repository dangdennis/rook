## Text layout for measurement tables.
Format :: [].{

	## `text` followed by spaces up to `width` bytes.
	left : Str, U64 -> Str
	left = |text, width| Str.concat(text, Str.repeat(" ", width - width.min(text.count_utf8_bytes())))

	## Spaces up to `width` bytes, then `text`.
	right : Str, U64 -> Str
	right = |text, width| Str.concat(Str.repeat(" ", width - width.min(text.count_utf8_bytes())), text)

	## A count of hundredths, tenths... (`places` decimal places) as a decimal.
	fixed : U64, U64 -> Str
	fixed = |value, places| {
		divisor = (10.U64).pow(places)
		fraction = (value % divisor).to_str()
		if places == 0 {
			value.to_str()
		} else {
			"${(value // divisor).to_str()}.${Str.repeat("0", places - places.min(fraction.count_utf8_bytes()))}${fraction}"
		}
	}

	## A whole number with commas between groups of three digits.
	thousands : U64 -> Str
	thousands = |value| {
		digits = value.to_str().to_utf8()
		count = digits.len()
		grouped = digits.fold_with_index(
			[],
			|out, digit, index| {
				comma = index > 0 and (count - index) % 3 == 0
				if (comma) out.append(',').append(digit) else out.append(digit)
			},
		)
		Str.from_utf8_lossy(grouped)
	}
}

expect Format.left("ab", 4) == "ab  "
expect Format.right("ab", 4) == "  ab"
expect Format.right("abcdef", 4) == "abcdef"
expect Format.fixed(12345, 1) == "1234.5"
expect Format.fixed(5, 2) == "0.05"
expect Format.thousands(1234567) == "1,234,567"
expect Format.thousands(999) == "999"
