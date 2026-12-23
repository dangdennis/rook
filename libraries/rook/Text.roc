## Text functions that Roc's `Str` does not have.
Text :: [].{

	## At most `max_bytes` bytes of `text`, never splitting a character.
	truncate : Str, U64 -> Str
	truncate = |text, max_bytes| {
		bytes = text.to_utf8()
		if bytes.len() <= max_bytes {
			return text
		}
		var $end = max_bytes
		while $end > 0 and ((bytes.get($end) ?? 0).bitwise_and(0xC0) == 0x80) {
			$end = $end - 1
		}
		Str.from_utf8_lossy(bytes.take_first($end))
	}

	## The UTF-8 bytes of a code point, or of U+FFFD if it is not a character.
	encode_code_point : U32 -> List(U8)
	encode_code_point = |c|
		if c > 0x10FFFF or (c >= 0xD800 and c <= 0xDFFF) {
			[0xEF, 0xBF, 0xBD]
		} else if c < 0x80 {
			[c.to_u8_wrap()]
		} else if c < 0x800 {
			[(0xC0 + c // 64).to_u8_wrap(), (0x80 + c % 64).to_u8_wrap()]
		} else if c < 0x10000 {
			[
				(0xE0 + c // 4096).to_u8_wrap(),
				(0x80 + (c // 64) % 64).to_u8_wrap(),
				(0x80 + c % 64).to_u8_wrap(),
			]
		} else {
			[
				(0xF0 + c // 262144).to_u8_wrap(),
				(0x80 + (c // 4096) % 64).to_u8_wrap(),
				(0x80 + (c // 64) % 64).to_u8_wrap(),
				(0x80 + c % 64).to_u8_wrap(),
			]
		}
}

expect Text.truncate("abc", 5) == "abc" and Text.truncate("abc", 3) == "abc"
expect Text.truncate("abc", 2) == "ab" and Text.truncate("héllo", 0) == ""
expect Text.truncate("héllo", 2) == "h" and Text.truncate("héllo", 3) == "hé"
expect Text.truncate("日本", 5) == "日"

expect Text.encode_code_point(0) == [0] and Text.encode_code_point(0x7F) == [127]
expect Text.encode_code_point(0xE9) == "é".to_utf8()
expect Text.encode_code_point(0x65E5) == "日".to_utf8()
expect Text.encode_code_point(0x1F600) == "😀".to_utf8()
expect [0xD800.U32, 0xDFFF, 0x110000].all(|code| Text.encode_code_point(code) == "�".to_utf8())
