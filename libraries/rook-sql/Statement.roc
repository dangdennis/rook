## A PostgreSQL statement whose interpolated values are bound parameters, never SQL
## text:
##
## ```roc
## rows : List({ value : I64 })
## rows = db.query!("SELECT value FROM counters WHERE name = ${name}")
## ```
## The compiler refuses a literal with interpolation in quotes or comments, hand-written
## placeholders, or an unclosed quote or comment. For SQL made at run time, use `raw`.
Statement :: { sql : Str, params : List(Str) }.{

	from_quote : Str -> Try(Statement, [BadQuotedBytes(Str)])
	from_quote = |text| match scan(Code, text) {
		Err(Placeholder) => Err(BadQuotedBytes(own_placeholder))
		Ok(place) if closed(place) => Ok(Statement.{ sql: text, params: [] })
		Ok(_) => Err(BadQuotedBytes(left_open))
	}

	from_interpolation : List(Str) -> Try((Iter(Str) -> Statement), [InvalidInterpolation(Str)])
	from_interpolation = |segments| {
		last = segments.len() - 1
		var $place = Code
		var $text = ""
		var $values = 0.U64
		for segment in segments {
			$place = match scan($place, segment) {
				Ok(place) => place
				Err(Placeholder) => return Err(InvalidInterpolation(own_placeholder))
			}
			if $values > 0 and is_digit(segment.to_utf8().first() ?? 0) {
				return Err(InvalidInterpolation(touches))
			}
			$text = $text.concat(segment)
			if $values < last {
				if $place != Code {
					return Err(InvalidInterpolation(not_a_value))
				}
				if $text.is_empty() or is_word($text.to_utf8().last() ?? 0) {
					return Err(InvalidInterpolation(touches))
				}
				$values = $values + 1
				$text = $text.concat("$").concat($values.to_str())
			}
		}
		if !closed($place) {
			return Err(InvalidInterpolation(left_open))
		}
		final = $text
		Ok(|values| Statement.{ sql: final, params: List.from_iter(values) })
	}

	## SQL made at run time, with placeholders `$1` to `$n` and their values. The
	## compiler cannot check it, so use only trusted text, never a request's.
	raw : Str, List(Str) -> Statement
	raw = |text, values| Statement.{ sql: text, params: values }

	## Join two statements, renumbering the placeholders of `second`.
	concat : Statement, Statement -> Statement
	concat = |first, second| Statement.{
		sql: first.sql.concat(shift(second.sql, first.params.len())),
		params: first.params.concat(second.params),
	}

	sql : Statement -> Str
	sql = |statement| statement.sql

	params : Statement -> List(Str)
	params = |statement| statement.params

	is_eq : Statement, Statement -> Bool
	is_eq = |a, b| a.sql == b.sql and a.params == b.params

	## Shows how many values there are, but not the values, which can be secret.
	to_inspect : Statement -> Str
	to_inspect = |statement| {
		count = statement.params.len().to_str()
		"Statement(${Str.inspect(statement.sql)}, ${count} values)"
	}
}

own_placeholder = "write each value as an interpolation, not as a numbered placeholder such as $1"

not_a_value = "an interpolation in quotes or in a comment is not a value; remove the quotes"

left_open = "this SQL leaves a quote, a dollar quote or a comment open"

touches = "put a space or an operator between an interpolation and a word, a number or another interpolation"

Place : [Code, Text, Name, LineComment, BlockComment, Dollar(List(U8))]

Token : { place : Place, next : U64, placeholder : Bool }

closed : Place -> Bool
closed = |place| match place {
	Code | LineComment => True
	_ => False
}

is_digit : U8 -> Bool
is_digit = |c| c >= '0' and c <= '9'

is_tag : U8 -> Bool
is_tag = |c|
	(c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or is_digit(c) or c == '_' or c >= 128

is_word : U8 -> Bool
is_word = |c| is_tag(c) or c == '$'

token : Place, List(U8), U64 -> Token
token = |place, bytes, at| {
	c = bytes.get(at) ?? 0
	after = bytes.get(at + 1) ?? 0
	go = |next_place, length| { place: next_place, next: at + length, placeholder: False }
	match place {
		Code =>
			if c == '\'' {
				go(Text, 1)
			} else if c == '"' {
				go(Name, 1)
			} else if c == '-' and after == '-' {
				go(LineComment, 2)
			} else if c == '/' and after == '*' {
				go(BlockComment, 2)
			} else if c == '$' and (at == 0 or !is_word(bytes.get(at - 1) ?? 0)) {
				dollar(bytes, at)
			} else {
				go(Code, 1)
			}

		Text => if (c == '\'') go(Code, 1) else go(Text, 1)
		Name => if (c == '"') go(Code, 1) else go(Name, 1)
		LineComment => if (c == '\n') go(Code, 1) else go(LineComment, 1)
		BlockComment => if (c == '*' and after == '/') go(Code, 2) else go(BlockComment, 1)
		Dollar(tag) =>
			if c == '$' and bytes.sublist({ start: at, len: tag.len() }) == tag {
				go(Code, tag.len())
			} else {
				go(Dollar(tag), 1)
			}
	}
}

dollar : List(U8), U64 -> Token
dollar = |bytes, at| {
	var $end = at + 1
	if is_digit(bytes.get($end) ?? 0) {
		while is_digit(bytes.get($end) ?? 0) {
			$end = $end + 1
		}
		return { place: Code, next: $end, placeholder: True }
	}
	while is_tag(bytes.get($end) ?? 0) {
		$end = $end + 1
	}
	if (bytes.get($end) ?? 0) == '$' {
		tag = bytes.sublist({ start: at, len: $end + 1 - at })
		{ place: Dollar(tag), next: $end + 1, placeholder: False }
	} else {
		{ place: Code, next: at + 1, placeholder: False }
	}
}

scan : Place, Str -> Try(Place, [Placeholder])
scan = |start, text| {
	bytes = text.to_utf8()
	var $place = start
	var $at = 0.U64
	while $at < bytes.len() {
		t = token($place, bytes, $at)
		if t.placeholder {
			return Err(Placeholder)
		}
		$place = t.place
		$at = t.next
	}
	Ok($place)
}

shift : Str, U64 -> Str
shift = |text, by| {
	if by == 0 {
		return text
	}
	bytes = text.to_utf8()
	var $out = []
	var $place = Code
	var $at = 0.U64
	while $at < bytes.len() {
		t = token($place, bytes, $at)
		piece = bytes.sublist({ start: $at, len: t.next - $at })
		$out =
			if t.placeholder {
				number = U64.from_str(Str.from_utf8_lossy(piece.drop_first(1))) ?? 0
				$out.concat("$".concat((number + by).to_str()).to_utf8())
			} else {
				$out.concat(piece)
			}
		$place = t.place
		$at = t.next
	}
	Str.from_utf8_lossy($out)
}

check : Statement, Str, List(Str) -> Bool
check = |statement, text, values| statement.sql() == text and statement.params() == values

expect {
	name = "ada"
	s : Statement
	s = "SELECT value FROM counters WHERE name = ${name} AND kind = 'n''s' LIMIT ${"10"}::bigint"
	check(s, "SELECT value FROM counters WHERE name = $1 AND kind = 'n''s' LIMIT $2::bigint", ["ada", "10"])
}

expect {
	s : Statement
	s = "DO $$ BEGIN RAISE SQLSTATE 'X9001'; END $$"
	check(s, "DO $$ BEGIN RAISE SQLSTATE 'X9001'; END $$", [])
}

expect {
	first : Statement
	first = "SELECT * FROM t WHERE a = ${"x"}"
	both = first.concat(" AND b = ${"y"} AND c = 'cost $5'")
	check(both, "SELECT * FROM t WHERE a = $1 AND b = $2 AND c = 'cost $5'", ["x", "y"])
}

expect Statement.raw("SELECT $2, $1", ["a", "b"]).concat(Statement.raw("SELECT $1", ["c"])) == Statement.raw("SELECT $2, $1SELECT $3", ["a", "b", "c"])
expect Statement.from_quote("SELECT 'it''s'").is_ok()
expect Statement.from_quote("SELECT $1").is_err()
expect Statement.from_quote("SELECT 'open").is_err()
expect Statement.from_quote("SELECT $fn$ body $1 $fn$ -- note's").is_ok()
expect Statement.from_quote("SELECT $fn$ body").is_err()
expect Statement.from_interpolation(["SELECT '", "'"]).is_err()
expect Statement.from_interpolation(["SELECT \"", "\""]).is_err()
expect Statement.from_interpolation(["SELECT 1 -- ", ""]).is_err()
expect Statement.from_interpolation(["SELECT x", ""]).is_err()
expect Statement.from_interpolation(["SELECT ", "1"]).is_err()
expect Statement.from_interpolation(["SELECT $1, ", ""]).is_err()
expect Statement.from_interpolation(["SELECT ", ", ", ""]).is_ok()
