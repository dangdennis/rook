## Splits SQLite's SQL into tokens, without its spaces and comments.
Token :: [].{

	## `Word` is an unquoted name or keyword and `Name` a quoted one. `Param` keeps its
	## prefix, as in `:id`.
	Kind : [
		Word(Str),
		Name(Str),
		Text,
		Bytes,
		Integer,
		Real,
		Param(Str),
		Symbol(Str),
		End,
	]

	## `key` is a word in lower case or the symbol itself, and empty for the rest, so
	## that a quoted name is never taken for a keyword.
	T : { kind : Kind, key : Str, start : U64, end : U64 }

	## The tokens, ending with `End`.
	scan : Str -> Try(List(T), Str)
	scan = |sql| {
		bytes = sql.to_utf8()
		var $tokens = []
		var $at = skip_space(bytes, 0)
		while $at < bytes.len() {
			token = next(bytes, $at) ? |problem| "${problem} (${place(sql, $at)})"
			$tokens = $tokens.append(token)
			$at = skip_space(bytes, token.end)
		}
		Ok($tokens.append({ kind: End, key: "", start: bytes.len(), end: bytes.len() }))
	}

	## Where a byte is, for a message.
	place : Str, U64 -> Str
	place = |sql, at| {
		before = sql.to_utf8().take_first(at)
		line = before.count_if(|c| c == '\n') + 1
		column = before.fold(0.U64, |n, c| if (c == '\n') 0 else if (c >= 128 and c < 192) n else n + 1) + 1
		"line ${line.to_str()}, column ${column.to_str()}"
	}

	## The text between two tokens' ends.
	slice : Str, U64, U64 -> Str
	slice = |sql, start, end| Str.from_utf8_lossy(sql.to_utf8().sublist({ start, len: end - start }))
}

byte : List(U8), U64 -> U8
byte = |bytes, at| bytes.get(at) ?? 0

is_space : U8 -> Bool
is_space = |c| c == ' ' or (c >= 9 and c <= 13)

is_digit : U8 -> Bool
is_digit = |c| c >= '0' and c <= '9'

is_hex : U8 -> Bool
is_hex = |c| is_digit(c) or (c >= 'a' and c <= 'f') or (c >= 'A' and c <= 'F')

starts_word : U8 -> Bool
starts_word = |c| (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or c == '_' or c >= 128

is_word : U8 -> Bool
is_word = |c| starts_word(c) or is_digit(c) or c == '$'

skip_space : List(U8), U64 -> U64
skip_space = |bytes, start| {
	var $at = start
	while $at < bytes.len() {
		c = byte(bytes, $at)
		after = byte(bytes, $at + 1)
		if is_space(c) {
			$at = $at + 1
		} else if c == '-' and after == '-' {
			while $at < bytes.len() and byte(bytes, $at) != '\n' {
				$at = $at + 1
			}
		} else if c == '/' and after == '*' {
			$at = $at + 2
			while $at < bytes.len() and !(byte(bytes, $at) == '*' and byte(bytes, $at + 1) == '/') {
				$at = $at + 1
			}
			$at = $at + 2
		} else {
			return $at
		}
	}
	bytes.len()
}

run : List(U8), U64, (U8 -> Bool) -> U64
run = |bytes, start, belongs| {
	var $at = start
	while $at < bytes.len() and belongs(byte(bytes, $at)) {
		$at = $at + 1
	}
	$at
}

text_of : List(U8), U64, U64 -> Str
text_of = |bytes, start, end| Str.from_utf8_lossy(bytes.sublist({ start, len: end - start }))

next : List(U8), U64 -> Try(Token.T, Str)
next = |bytes, start| {
	c = byte(bytes, start)
	after = byte(bytes, start + 1)
	if (c == 'x' or c == 'X') and after == '\'' {
		end = run(bytes, start + 2, is_hex)
		if byte(bytes, end) == '\'' and (end - start) % 2 == 0 {
			Ok({ kind: Bytes, key: "", start, end: end + 1 })
		} else {
			Err("a blob is X'...' around pairs of hexadecimal digits")
		}
	} else if starts_word(c) {
		end = run(bytes, start, is_word)
		word = text_of(bytes, start, end)
		Ok({ kind: Word(word), key: word.with_ascii_lowercased(), start, end })
	} else if is_digit(c) or (c == '.' and is_digit(after)) {
		number(bytes, start)
	} else if c == '\'' {
		end = quoted(bytes, start, '\'') ? |_| "this SQL leaves a quote open"
		Ok({ kind: Text, key: "", start, end })
	} else if c == '"' or c == '`' or c == '[' {
		close = if (c == '[') ']' else c
		end = quoted(bytes, start, close) ? |_| "this SQL leaves a quoted name open"
		inner = text_of(bytes, start + 1, end - 1)
		mark = Str.from_utf8_lossy([close])
		name = if (c == '[') inner else inner.replace_each("${mark}${mark}", mark)
		Ok({ kind: Name(name), key: "", start, end })
	} else if c == ':' or c == '@' or c == '$' or c == '#' {
		end = run(bytes, start + 1, is_word)
		if end == start + 1 {
			Err("unrecognized token: \"${text_of(bytes, start, end)}\"")
		} else {
			Ok({ kind: Param(text_of(bytes, start, end)), key: "", start, end })
		}
	} else if c == '?' {
		end = run(bytes, start + 1, is_digit)
		Ok({ kind: Param(text_of(bytes, start, end)), key: "", start, end })
	} else {
		symbol(bytes, start)
	}
}

quoted : List(U8), U64, U8 -> Try(U64, [Open])
quoted = |bytes, start, close| {
	var $at = start + 1
	while $at < bytes.len() {
		if byte(bytes, $at) != close {
			$at = $at + 1
		} else if close != ']' and byte(bytes, $at + 1) == close {
			$at = $at + 2
		} else {
			return Ok($at + 1)
		}
	}
	Err(Open)
}

number : List(U8), U64 -> Try(Token.T, Str)
number = |bytes, start| {
	digit = |c| is_digit(c) or c == '_'
	hex = byte(bytes, start) == '0' and (byte(bytes, start + 1) == 'x' or byte(bytes, start + 1) == 'X')
	var $at = if (hex) run(bytes, start + 2, is_hex) else run(bytes, start, digit)
	var $real = False
	if !hex {
		if byte(bytes, $at) == '.' {
			$real = True
			$at = run(bytes, $at + 1, digit)
		}
		if byte(bytes, $at) == 'e' or byte(bytes, $at) == 'E' {
			sign = byte(bytes, $at + 1)
			digits = if (sign == '+' or sign == '-') $at + 2 else $at + 1
			if is_digit(byte(bytes, digits)) {
				$real = True
				$at = run(bytes, digits, digit)
			}
		}
	}
	end = run(bytes, $at, is_word)
	text = text_of(bytes, start, end)
	if end != $at {
		return Err("unrecognized token: \"${text}\"")
	}
	# An integer too large for 64 bits is a REAL in SQLite.
	real = $real or (!hex and I64.from_str(text.replace_each("_", "")).is_err())
	Ok({ kind: if (real) Real else Integer, key: "", start, end })
}

symbols : List(Str)
symbols = ["->>", "->", "||", "<<", ">>", "<=", ">=", "<>", "!=", "==", "(", ")", ",", ".", ";", "+", "-", "*", "/", "%", "&", "|", "~", "<", ">", "="]

symbol : List(U8), U64 -> Try(Token.T, Str)
symbol = |bytes, start| {
	for text in symbols {
		len = text.count_utf8_bytes()
		if bytes.sublist({ start, len }) == text.to_utf8() {
			return Ok({ kind: Symbol(text), key: text, start, end: start + len })
		}
	}
	Err("unrecognized token: \"${text_of(bytes, start, start + 1)}\"")
}

kinds : Str -> Try(List(Token.Kind), Str)
kinds = |sql| Token.scan(sql).map_ok(|tokens| tokens.map(|t| t.kind))

expect kinds("SELECT a.\"B c\", 'it''s' -- end\n/* and */ FROM [t]")
	== Ok([Word("SELECT"), Word("a"), Symbol("."), Name("B c"), Symbol(","), Text, Word("FROM"), Name("t"), End])
expect kinds("1 1.5 .5 2e3 0x1F 9223372036854775808 X'0aFF'") == Ok([Integer, Real, Real, Real, Integer, Real, Bytes, End])
expect kinds("a->>'$.b' >= :id") == Ok([Word("a"), Symbol("->>"), Text, Symbol(">="), Param(":id"), End])
expect kinds("SELECT 'open") == Err("this SQL leaves a quote open (line 1, column 8)")
expect kinds("SELECT\n  12ab") == Err("unrecognized token: \"12ab\" (line 2, column 3)")
