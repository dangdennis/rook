import Syntax
import Token

## Reads a SQLite SELECT, INSERT, UPDATE or DELETE. Each step takes the index of a token
## and gives what it read with the index after it.
Parse :: { sql : Str, tokens : List(Token.T) }.{

	## What was read, and the token after it.
	Step(a) : Try((a, U64), Str)

	of : Str -> Try(Parse, Str)
	of = |sql| {
		tokens = Token.scan(sql)?
		Ok(Parse.{ sql, tokens })
	}

	statement : Parse -> Try(Syntax.Statement, Str)
	statement = |p| {
		(found, after) = any_statement(p, 0)?
		p.finish(after)?
		Ok(found)
	}

	## The names of the parameters, with their prefix, once each.
	params : Parse -> List(Str)
	params = |p| p.tokens.fold(
		[],
		|found, t| match t.kind {
			Param(text) if !found.contains(text) => found.append(text)
			_ => found
		},
	)

	## Only `;` may be left.
	finish : Parse, U64 -> Try({}, Str)
	finish = |p, start| {
		var $at = start
		while p.key($at) == ";" {
			$at = $at + 1
		}
		if $at + 1 == p.tokens.len() {
			Ok({})
		} else if $at > start {
			Err("write one statement in each query")
		} else {
			Err(p.unexpected(start))
		}
	}

	token : Parse, U64 -> Token.T
	token = |p, at| p.tokens.get(at) ?? { kind: End, key: "", start: 0, end: 0 }

	## A keyword in lower case or a symbol, and empty for the other tokens.
	key : Parse, U64 -> Str
	key = |p, at| p.token(at).key

	## Whether these keywords or symbols come next.
	next_is : Parse, U64, List(Str) -> Bool
	next_is = |p, at, keys| {
		var $at = at
		for wanted in keys {
			if p.key($at) != wanted {
				return False
			}
			$at = $at + 1
		}
		True
	}

	unexpected : Parse, U64 -> Str
	unexpected = |p, at| {
		t = p.token(at)
		where_ = Token.place(p.sql, t.start)
		match t.kind {
			End => "syntax error: the SQL ends too early"
			_ => "syntax error near \"${Token.slice(p.sql, t.start, t.end)}\" (${where_})"
		}
	}

	expect_keys : Parse, U64, List(Str) -> Try(U64, Str)
	expect_keys = |p, at, keys| {
		var $at = at
		for wanted in keys {
			if p.key($at) != wanted {
				return Err(p.unexpected($at))
			}
			$at = $at + 1
		}
		Ok($at)
	}

	## A name that is not a reserved word.
	name : Parse, U64 -> Step(Str)
	name = |p, at| match p.token(at).kind {
		Name(text) => Ok((text, at + 1))
		Word(text) if !reserved.contains(p.key(at)) => Ok((text, at + 1))
		_ => Err(p.unexpected(at))
	}

	## A table's name, without `main.` or `temp.`.
	table : Parse, U64 -> Step(Str)
	table = |p, at| {
		(first, after) = p.name(at)?
		if p.key(after) == "." and ["main", "temp"].contains(first.with_ascii_lowercased()) {
			p.name(after + 1)
		} else {
			Ok((first, after))
		}
	}

	## `(a, b, ...)`
	names : Parse, U64 -> Step(List(Str))
	names = |p, at| {
		start = p.expect_keys(at, ["("])?
		(found, after) = p.separated(start, name)?
		end = p.expect_keys(after, [")"])?
		Ok((found, end))
	}

	## One or more, with commas between them.
	separated : Parse, U64, (Parse, U64 -> Step(a)) -> Step(List(a))
	separated = |p, start, read| {
		var $items = []
		var $at = start
		while True {
			(item, after) = read(p, $at)?
			$items = $items.append(item)
			if p.key(after) != "," {
				return Ok(($items, after))
			}
			$at = after + 1
		}
	}

	expr : Parse, U64 -> Step(Syntax.Expr)
	expr = |p, at| binary(p, at, 1)

	type_words : Parse, U64 -> Step(Str)
	type_words = |p, at| type_name(p, at)

	select : Parse, U64 -> Step(Syntax.Select)
	select = |p, at| any_select(p, at)

	## Whether a SELECT, VALUES or WITH starts here.
	at_select : Parse, U64 -> Bool
	at_select = |p, at| ["select", "values", "with"].contains(p.key(at))
}

reserved : List(Str)
reserved = [
	"add",
	"all",
	"alter",
	"and",
	"as",
	"autoincrement",
	"between",
	"case",
	"check",
	"collate",
	"commit",
	"constraint",
	"create",
	"default",
	"deferrable",
	"delete",
	"distinct",
	"drop",
	"else",
	"escape",
	"except",
	"exists",
	"foreign",
	"from",
	"group",
	"having",
	"in",
	"index",
	"insert",
	"intersect",
	"into",
	"is",
	"isnull",
	"join",
	"limit",
	"not",
	"notnull",
	"null",
	"on",
	"or",
	"order",
	"primary",
	"references",
	"returning",
	"select",
	"set",
	"table",
	"then",
	"to",
	"transaction",
	"union",
	"unique",
	"update",
	"using",
	"values",
	"when",
	"where",
]

join_words : List(Str)
join_words = ["cross", "full", "indexed", "inner", "left", "natural", "outer", "right", "window"]

## `AS name`, or a bare name where one is allowed. Empty when there is none.
alias : Parse, U64 -> Parse.Step(Str)
alias = |p, at| {
	if p.key(at) == "as" {
		p.name(at + 1)
	} else {
		match p.token(at).kind {
			Name(_) => p.name(at)
			Word(_) if !reserved.contains(p.key(at)) and !join_words.contains(p.key(at)) => p.name(at)
			_ => Ok(("", at))
		}
	}
}

## The expression after a keyword, as a list that is empty without it.
clause : Parse, U64, List(Str) -> Parse.Step(List(Syntax.Expr))
clause = |p, at, keys| if p.next_is(at, keys) {
	(found, after) = p.expr(at + keys.len())?
	Ok(([found], after))
} else {
	Ok(([], at))
}

## The expressions after keywords such as GROUP BY.
clauses : Parse, U64, List(Str) -> Parse.Step(List(Syntax.Expr))
clauses = |p, at, keys| if (p.next_is(at, keys)) p.separated(at + keys.len(), Parse.expr) else Ok(([], at))

ordering : Parse, U64 -> Parse.Step(List(Syntax.Expr))
ordering = |p, at| if (p.next_is(at, ["order", "by"])) p.separated(at + 2, ordered) else Ok(([], at))

ordered : Parse, U64 -> Parse.Step(Syntax.Expr)
ordered = |p, at| {
	(found, after) = p.expr(at)?
	direction = if (p.key(after) == "asc" or p.key(after) == "desc") after + 1 else after
	if p.next_is(direction, ["nulls", "first"]) or p.next_is(direction, ["nulls", "last"]) {
		Ok((found, direction + 2))
	} else {
		Ok((found, direction))
	}
}

operators : List((U64, List(Str)))
operators = [
	(5, ["<", "<=", ">", ">="]),
	(6, ["&", "|", "<<", ">>"]),
	(7, ["+", "-"]),
	(8, ["*", "/", "%"]),
	(9, ["||", "->", "->>"]),
]

## Expressions by precedence: OR is 1, AND 2, NOT 3, the equality operators 4 and the
## rest as in `operators`.
binary : Parse, U64, U64 -> Parse.Step(Syntax.Expr)
binary = |p, at, level| {
	if level == 3 {
		if p.key(at) == "not" {
			(inner, after) = binary(p, at + 1, 3)?
			return Ok((Syntax.Expr.Unary("not", inner), after))
		}
		return equality(p, at)
	}
	if level > 9 {
		return prefixed(p, at)
	}
	symbols = match level {
		1 => ["or"]
		2 => ["and"]
		_ => match operators.find_first(|(l, _)| l == level) {
			Ok((_, found)) => found
			Err(_) => []
		}
	}
	(first, start) = binary(p, at, level + 1)?
	var $left = first
	var $at = start
	while symbols.contains(p.key($at)) {
		(right, after) = binary(p, $at + 1, level + 1)?
		$left = Syntax.Expr.Binary(p.key($at), $left, right)
		$at = after
	}
	Ok(($left, $at))
}

equality : Parse, U64 -> Parse.Step(Syntax.Expr)
equality = |p, at| {
	(first, start) = binary(p, at, 5)?
	var $left = first
	var $at = start
	while True {
		negated = p.key($at) == "not"
		word = p.key(if (negated) $at + 1 else $at)
		after_word = if (negated) $at + 2 else $at + 1
		if !negated and ["=", "==", "<>", "!="].contains(word) {
			(right, after) = binary(p, after_word, 5)?
			$left = Syntax.Expr.Binary(word, $left, right)
			$at = after
		} else if !negated and word == "isnull" {
			$left = Syntax.Expr.IsNull($left, True)
			$at = after_word
		} else if (!negated and word == "notnull") or (negated and word == "null") {
			$left = Syntax.Expr.IsNull($left, False)
			$at = after_word
		} else if !negated and word == "is" {
			(found, after) = is_operator(p, after_word, $left)?
			$left = found
			$at = after
		} else if ["like", "glob", "regexp", "match"].contains(word) {
			(right, after) = binary(p, after_word, 5)?
			(escape, end) = if p.key(after) == "escape" {
				(found, next) = binary(p, after + 1, 5)?
				([found], next)
			} else {
				([], after)
			}
			matched = Syntax.Expr.Binary("like", $left, right)
			# ESCAPE's character is one more operand that is NULL when it is.
			$left = escape.fold(matched, |e, char| Syntax.Expr.Binary("like", e, char))
			$at = end
		} else if word == "between" {
			(low, after) = binary(p, after_word, 5)?
			between_end = p.expect_keys(after, ["and"])?
			(high, end) = binary(p, between_end, 5)?
			$left = Syntax.Expr.Between({ value: $left, low, high, negated })
			$at = end
		} else if word == "in" {
			(found, after) = membership(p, after_word, $left, negated)?
			$left = found
			$at = after
		} else {
			return Ok(($left, $at))
		}
	}
}

is_operator : Parse, U64, Syntax.Expr -> Parse.Step(Syntax.Expr)
is_operator = |p, at, left| {
	negated = p.key(at) == "not"
	word = if (negated) at + 1 else at
	start = if (p.next_is(word, ["distinct", "from"])) word + 2 else word
	if start == word and p.key(start) == "null" {
		Ok((Syntax.Expr.IsNull(left, !negated), start + 1))
	} else {
		(right, after) = binary(p, start, 5)?
		Ok((Syntax.Expr.Binary("is", left, right), after))
	}
}

membership : Parse, U64, Syntax.Expr, Bool -> Parse.Step(Syntax.Expr)
membership = |p, at, value, negated| {
	if p.key(at) != "(" {
		(table, after) = p.table(at)?
		return Ok((Syntax.Expr.InSelect({ value, select: whole_table(table), negated }), after))
	}
	if p.at_select(at + 1) {
		(select, after) = p.select(at + 1)?
		end = p.expect_keys(after, [")"])?
		return Ok((Syntax.Expr.InSelect({ value, select, negated }), end))
	}
	if p.key(at + 1) == ")" {
		return Ok((Syntax.Expr.InList({ value, items: [], negated }), at + 2))
	}
	(items, after) = p.separated(at + 1, Parse.expr)?
	end = p.expect_keys(after, [")"])?
	Ok((Syntax.Expr.InList({ value, items, negated }), end))
}

whole_table : Str -> Syntax.Select
whole_table = |table| {
	whole : Syntax.Source
	whole = { from: Table(table), alias: "", join: First, on: Nothing }
	pick : Syntax.Core
	pick = Pick({ outputs: [Star], from: [whole], where_: [], group: [], having: [], windows: [] })
	{ with_: [], cores: [pick], order: [], limit: [] }
}

prefixed : Parse, U64 -> Parse.Step(Syntax.Expr)
prefixed = |p, at| {
	if ["-", "+", "~"].contains(p.key(at)) {
		(inner, after) = prefixed(p, at + 1)?
		return Ok((Syntax.Expr.Unary(p.key(at), inner), after))
	}
	(found, start) = primary(p, at)?
	var $at = start
	while p.key($at) == "collate" {
		(_, after) = p.name($at + 1)?
		$at = after
	}
	Ok((found, $at))
}

written : Parse, U64 -> Str
written = |p, at| Token.slice(p.sql, p.token(at).start, p.token(at).end)

primary : Parse, U64 -> Parse.Step(Syntax.Expr)
primary = |p, at| match p.token(at).kind {
	Integer => Ok((Syntax.Expr.Integer(written(p, at)), at + 1))
	Real => Ok((Syntax.Expr.Real(written(p, at)), at + 1))
	Text => Ok((Syntax.Expr.Text(written(p, at)), at + 1))
	Bytes => Ok((Syntax.Expr.Bytes, at + 1))
	Param(name) => Ok((Syntax.Expr.Param(name), at + 1))
	Name(_) => named(p, at)
	End => Err(p.unexpected(at))
	Symbol(_) => if (p.key(at) == "(") parenthesized(p, at + 1) else Err(p.unexpected(at))
	Word(_) => match p.key(at) {
		"null" => Ok((Syntax.Expr.Null, at + 1))
		"case" => case_(p, at + 1)
		"exists" => {
			start = p.expect_keys(at + 1, ["("])?
			(select, after) = p.select(start)?
			end = p.expect_keys(after, [")"])?
			Ok((Syntax.Expr.Exists(select), end))
		}
		"cast" if p.key(at + 1) == "(" => {
			(inner, after) = p.expr(at + 2)?
			start = p.expect_keys(after, ["as"])?
			(kind, end) = type_name(p, start)?
			close = p.expect_keys(end, [")"])?
			Ok((Syntax.Expr.Cast(inner, kind), close))
		}
		"current_date" | "current_time" | "current_timestamp" => Ok((Syntax.Expr.Text(""), at + 1))
		"raise" => Err("RAISE belongs in a trigger")
		_ => named(p, at)
	}
}

parenthesized : Parse, U64 -> Parse.Step(Syntax.Expr)
parenthesized = |p, at| {
	if p.at_select(at) {
		(select, after) = p.select(at)?
		end = p.expect_keys(after, [")"])?
		return Ok((Syntax.Expr.Subquery(select), end))
	}
	(items, after) = p.separated(at, Parse.expr)?
	end = p.expect_keys(after, [")"])?
	match items {
		[one] => Ok((one, end))
		_ => Ok((Syntax.Expr.Tuple(items), end))
	}
}

## A type's words, such as `VARCHAR(20)`, without what is in parentheses. Empty when
## there is none.
type_name : Parse, U64 -> Parse.Step(Str)
type_name = |p, start| {
	var $at = start
	var $words = []
	while is_type_word(p, $at) {
		(word, after) = p.name($at)?
		$words = $words.append(word)
		$at = after
	}
	if !$words.is_empty() and p.key($at) == "(" {
		while p.key($at) != ")" {
			if p.token($at).kind == End {
				return Err(p.unexpected($at))
			}
			$at = $at + 1
		}
		$at = $at + 1
	}
	Ok((Str.join_with($words, " "), $at))
}

is_type_word : Parse, U64 -> Bool
is_type_word = |p, at| match p.token(at).kind {
	Name(_) => True
	Word(_) => !reserved.contains(p.key(at)) and !["generated"].contains(p.key(at))
	_ => False
}

case_ : Parse, U64 -> Parse.Step(Syntax.Expr)
case_ = |p, start| {
	(base, first) = if (p.key(start) == "when") ([], start) else {
		(found, after) = p.expr(start)?
		([found], after)
	}
	var $at = p.expect_keys(first, ["when"])?
	var $arms = []
	while True {
		(condition, after) = p.expr($at)?
		then = p.expect_keys(after, ["then"])?
		(value, end) = p.expr(then)?
		$arms = $arms.append((condition, value))
		if p.key(end) == "when" {
			$at = end + 1
		} else {
			(otherwise, last) = clause(p, end, ["else"])?
			close = p.expect_keys(last, ["end"])?
			return Ok((Syntax.Expr.Case({ base, arms: $arms, otherwise }), close))
		}
	}
}

## A column or a function call.
named : Parse, U64 -> Parse.Step(Syntax.Expr)
named = |p, at| {
	(first, after) = p.name(at)?
	if p.key(after) == "(" {
		return call(p, after + 1, first.with_ascii_lowercased())
	}
	quoted = p.key(at).is_empty()
	if p.key(after) != "." {
		return Ok((Syntax.Expr.Column({ table: "", name: first, quoted }), after))
	}
	(second, end) = p.name(after + 1)?
	if p.key(end) != "." {
		return Ok((Syntax.Expr.Column({ table: first, name: second, quoted: True }), end))
	}
	if !["main", "temp"].contains(first.with_ascii_lowercased()) {
		return Err(p.unexpected(at))
	}
	(third, last) = p.name(end + 1)?
	Ok((Syntax.Expr.Column({ table: second, name: third, quoted: True }), last))
}

call : Parse, U64, Str -> Parse.Step(Syntax.Expr)
call = |p, at, name| {
	star = p.next_is(at, ["*"])
	(args, after_args) = if star {
		([], at + 1)
	} else if p.key(at) == ")" {
		([], at)
	} else {
		start = if (p.key(at) == "distinct" or p.key(at) == "all") at + 1 else at
		p.separated(start, Parse.expr)?
	}
	(order, after_order) = ordering(p, after_args)?
	close = p.expect_keys(after_order, [")"])?
	(filter, after_filter) = if p.next_is(close, ["filter", "("]) {
		(found, after) = clause(p, close + 2, ["where"])?
		if found.is_empty() {
			return Err(p.unexpected(after))
		}
		end = p.expect_keys(after, [")"])?
		(found, end)
	} else {
		([], close)
	}
	inner = order.concat(filter)
	if p.key(after_filter) != "over" {
		return Ok((Syntax.Expr.Call({ name, args, star, inner, over: NoWindow }), after_filter))
	}
	if p.key(after_filter + 1) == "(" {
		(found, end) = window(p, after_filter + 2)?
		Ok((Syntax.Expr.Call({ name, args, star, inner, over: Window(found) }), end))
	} else {
		(window_name, end) = p.name(after_filter + 1)?
		Ok((Syntax.Expr.Call({ name, args, star, inner, over: Named(window_name) }), end))
	}
}

## What follows `OVER (`, to its `)`: the expressions in it.
window : Parse, U64 -> Parse.Step(Syntax.Window)
window = |p, at| {
	start = match p.token(at).kind {
		Name(_) => at + 1
		Word(_) if !["partition", "order", "rows", "range", "groups"].contains(p.key(at)) => {
			(_, after) = p.name(at)?
			after
		}
		_ => at
	}
	(partition, after_partition) = clauses(p, start, ["partition", "by"])?
	(order, after_order) = ordering(p, after_partition)?
	(frame, after_frame) = if ["rows", "range", "groups"].contains(p.key(after_order)) {
		frame_(p, after_order + 1)?
	} else {
		([], after_order)
	}
	end = p.expect_keys(after_frame, [")"])?
	Ok(({ exprs: partition.concat(order).concat(frame), framed: after_frame != after_order }, end))
}

frame_ : Parse, U64 -> Parse.Step(List(Syntax.Expr))
frame_ = |p, at| {
	(bounds, after) = if p.key(at) == "between" {
		(low, middle) = bound(p, at + 1)?
		start = p.expect_keys(middle, ["and"])?
		(high, end) = bound(p, start)?
		(low.concat(high), end)
	} else {
		bound(p, at)?
	}
	for ending in [["exclude", "no", "others"], ["exclude", "current", "row"], ["exclude", "group"], ["exclude", "ties"]] {
		if p.next_is(after, ending) {
			return Ok((bounds, after + ending.len()))
		}
	}
	Ok((bounds, after))
}

bound : Parse, U64 -> Parse.Step(List(Syntax.Expr))
bound = |p, at| {
	for fixed in [["unbounded", "preceding"], ["unbounded", "following"], ["current", "row"]] {
		if p.next_is(at, fixed) {
			return Ok(([], at + 2))
		}
	}
	(found, after) = p.expr(at)?
	if p.key(after) == "preceding" or p.key(after) == "following" {
		Ok(([found], after + 1))
	} else {
		Err(p.unexpected(after))
	}
}

with_clause : Parse, U64 -> Parse.Step(List(Syntax.Common))
with_clause = |p, at| {
	if p.key(at) != "with" {
		return Ok(([], at))
	}
	start = if (p.key(at + 1) == "recursive") at + 2 else at + 1
	p.separated(start, common)
}

common : Parse, U64 -> Parse.Step(Syntax.Common)
common = |p, at| {
	(name, after) = p.name(at)?
	(columns, after_columns) = if (p.key(after) == "(") p.names(after)? else ([], after)
	start = p.expect_keys(after_columns, ["as"])?
	hint = if p.key(start) == "materialized" {
		start + 1
	} else if p.next_is(start, ["not", "materialized"]) {
		start + 2
	} else {
		start
	}
	body = p.expect_keys(hint, ["("])?
	(select, end) = p.select(body)?
	close = p.expect_keys(end, [")"])?
	Ok((Syntax.Common.{ name, columns, select }, close))
}

any_select : Parse, U64 -> Parse.Step(Syntax.Select)
any_select = |p, at| {
	(with_, start) = with_clause(p, at)?
	(first, after) = core(p, start)?
	var $cores = [first]
	var $at = after
	while ["union", "intersect", "except"].contains(p.key($at)) {
		next = if (p.next_is($at, ["union", "all"])) $at + 2 else $at + 1
		(another, end) = core(p, next)?
		$cores = $cores.append(another)
		$at = end
	}
	(order, after_order) = ordering(p, $at)?
	(limit, after_limit) = clause(p, after_order, ["limit"])?
	(offset, end) = if !limit.is_empty() and (p.key(after_limit) == "offset" or p.key(after_limit) == ",") {
		(found, last) = p.expr(after_limit + 1)?
		([found], last)
	} else {
		([], after_limit)
	}
	Ok((Syntax.Select.{ with_, cores: $cores, order, limit: limit.concat(offset) }, end))
}

core : Parse, U64 -> Parse.Step(Syntax.Core)
core = |p, at| {
	if p.key(at) == "values" {
		(rows, after) = p.separated(at + 1, row)?
		return Ok((Syntax.Core.Values(rows), after))
	}
	start = p.expect_keys(at, ["select"])?
	first = if (p.key(start) == "distinct" or p.key(start) == "all") start + 1 else start
	(outputs, after_outputs) = p.separated(first, output)?
	(from, after_from) = if (p.key(after_outputs) == "from") sources(p, after_outputs + 1)? else ([], after_outputs)
	(where_, after_where) = clause(p, after_from, ["where"])?
	(group, after_group) = clauses(p, after_where, ["group", "by"])?
	(having, after_having) = clause(p, after_group, ["having"])?
	(windows, end) = if (p.key(after_having) == "window") p.separated(after_having + 1, named_window)? else ([], after_having)
	Ok((Syntax.Core.Pick({ outputs, from, where_, group, having, windows }), end))
}

named_window : Parse, U64 -> Parse.Step((Str, Syntax.Window))
named_window = |p, at| {
	(name, after) = p.name(at)?
	start = p.expect_keys(after, ["as", "("])?
	(found, end) = window(p, start)?
	Ok(((name, found), end))
}

row : Parse, U64 -> Parse.Step(List(Syntax.Expr))
row = |p, at| {
	start = p.expect_keys(at, ["("])?
	(values, after) = p.separated(start, Parse.expr)?
	end = p.expect_keys(after, [")"])?
	Ok((values, end))
}

output : Parse, U64 -> Parse.Step(Syntax.Output)
output = |p, at| {
	if p.key(at) == "*" {
		return Ok((Star, at + 1))
	}
	if p.next_is(at + 1, [".", "*"]) {
		(table, _) = p.name(at)?
		return Ok((TableStar(table), at + 3))
	}
	(found, after) = p.expr(at)?
	text = Token.slice(p.sql, p.token(at).start, p.token(after - 1).end)
	(name, end) = alias(p, after)?
	Ok((Value({ expr: found, alias: name, text }), end))
}

returning : Parse, U64 -> Parse.Step(List(Syntax.Output))
returning = |p, at| if (p.key(at) == "returning") p.separated(at + 1, output) else Ok(([], at))

sources : Parse, U64 -> Parse.Step(List(Syntax.Source))
sources = |p, at| {
	(first, start) = source(p, at, First, False)?
	var $sources = [first]
	var $at = start
	while True {
		(join, natural, next) = join_operator(p, $at)?
		if next == $at {
			return Ok(($sources, $at))
		}
		(another, after) = source(p, next, join, natural)?
		$sources = $sources.append(another)
		$at = after
	}
}

## The index stays the same when no join follows.
join_operator : Parse, U64 -> Try((Syntax.Join, Bool, U64), Str)
join_operator = |p, at| {
	if p.key(at) == "," {
		return Ok((Inner, False, at + 1))
	}
	natural = p.key(at) == "natural"
	start = if (natural) at + 1 else at
	(join, after) = match p.key(start) {
		"left" => (Left, start + 1)
		"right" => (Right, start + 1)
		"full" => (Full, start + 1)
		"inner" | "cross" => (Inner, start + 1)
		_ => (Inner, start)
	}
	outer = if (p.key(after) == "outer" and join != Inner) after + 1 else after
	if p.key(outer) == "join" {
		Ok((join, natural, outer + 1))
	} else if outer > at {
		Err(p.unexpected(outer))
	} else {
		Ok((Inner, False, at))
	}
}

source : Parse, U64, Syntax.Join, Bool -> Parse.Step(Syntax.Source)
source = |p, at, join, natural| {
	(from, after) = source_body(p, at)?
	(name, after_name) = alias(p, after)?
	after_index = if p.next_is(after_name, ["indexed", "by"]) {
		(_, end) = p.name(after_name + 2)?
		end
	} else if p.next_is(after_name, ["not", "indexed"]) {
		after_name + 2
	} else {
		after_name
	}
	if natural {
		return Ok((Syntax.Source.{ from, alias: name, join, on: Natural }, after_index))
	}
	if join != First and p.key(after_index) == "on" {
		(condition, end) = p.expr(after_index + 1)?
		Ok((Syntax.Source.{ from, alias: name, join, on: On(condition) }, end))
	} else if join != First and p.key(after_index) == "using" {
		(columns, end) = p.names(after_index + 1)?
		Ok((Syntax.Source.{ from, alias: name, join, on: Using(columns) }, end))
	} else {
		Ok((Syntax.Source.{ from, alias: name, join, on: Nothing }, after_index))
	}
}

source_body : Parse, U64 -> Parse.Step([Table(Str), Function(Str, List(Syntax.Expr)), Derived(Syntax.Select), Nested(List(Syntax.Source))])
source_body = |p, at| {
	if p.key(at) == "(" {
		if p.at_select(at + 1) {
			(select, after) = p.select(at + 1)?
			end = p.expect_keys(after, [")"])?
			return Ok((Derived(select), end))
		}
		(nested, after) = sources(p, at + 1)?
		end = p.expect_keys(after, [")"])?
		return Ok((Nested(nested), end))
	}
	(table, after) = p.table(at)?
	if p.key(after) != "(" {
		return Ok((Table(table), after))
	}
	if p.key(after + 1) == ")" {
		return Ok((Function(table, []), after + 2))
	}
	(args, last) = p.separated(after + 1, Parse.expr)?
	end = p.expect_keys(last, [")"])?
	Ok((Function(table, args), end))
}

any_statement : Parse, U64 -> Parse.Step(Syntax.Statement)
any_statement = |p, at| {
	(with_, start) = with_clause(p, at)?
	match p.key(start) {
		"select" | "values" => {
			(select, after) = p.select(at)?
			Ok((Read(select), after))
		}
		"insert" | "replace" => insert(p, start, with_)
		"update" => update(p, start, with_)
		"delete" => delete(p, start, with_)
		"" => Err("there is no SQL statement here")
		_ => Err("the checker reads SELECT, INSERT, UPDATE and DELETE; run other statements with SQLite.query")
	}
}

or_action : Parse, U64 -> Try(U64, Str)
or_action = |p, at| if p.key(at) != "or" {
	Ok(at)
} else if ["abort", "fail", "ignore", "replace", "rollback"].contains(p.key(at + 1)) {
	Ok(at + 2)
} else {
	Err(p.unexpected(at + 1))
}

insert : Parse, U64, List(Syntax.Common) -> Parse.Step(Syntax.Statement)
insert = |p, at, with_| {
	action = if (p.key(at) == "insert") or_action(p, at + 1)? else at + 1
	into = p.expect_keys(action, ["into"])?
	(table, after_table) = p.table(into)?
	(name, after_name) = if (p.key(after_table) == "as") p.name(after_table + 1)? else ("", after_table)
	(columns, after_columns) = if (p.key(after_name) == "(") p.names(after_name)? else ([], after_name)
	default_values = p.next_is(after_columns, ["default", "values"])
	(values, after_values) = if default_values {
		(Defaults, after_columns + 2)
	} else {
		(select, end) = p.select(after_columns)?
		(From(select), end)
	}
	var $upserts = []
	var $at = after_values
	while p.next_is($at, ["on", "conflict"]) and !default_values {
		(found, after) = upsert(p, $at + 2)?
		$upserts = $upserts.append(found)
		$at = after
	}
	(outputs, end) = returning(p, $at)?
	Ok((Insert({ with_, table, alias: name, columns, values, upserts: $upserts, returning: outputs }), end))
}

upsert : Parse, U64 -> Parse.Step(Syntax.Upsert)
upsert = |p, at| {
	(target, after_target) = if p.key(at) == "(" {
		(found, after) = p.separated(at + 1, ordered)?
		end = p.expect_keys(after, [")"])?
		(found, end)
	} else {
		([], at)
	}
	(target_where, after_where) = if (target.is_empty()) ([], after_target) else clause(p, after_target, ["where"])?
	start = p.expect_keys(after_where, ["do"])?
	if p.key(start) == "nothing" {
		return Ok(({ target, target_where, sets: [], where_: [] }, start + 1))
	}
	set_start = p.expect_keys(start, ["update", "set"])?
	(sets, after_sets) = p.separated(set_start, set)?
	(where_, end) = clause(p, after_sets, ["where"])?
	Ok(({ target, target_where, sets, where_ }, end))
}

set : Parse, U64 -> Parse.Step(Syntax.Assign)
set = |p, at| {
	(columns, after) = if p.key(at) == "(" {
		p.names(at)?
	} else {
		(one, next) = p.name(at)?
		([one], next)
	}
	start = p.expect_keys(after, ["="])?
	(value, end) = p.expr(start)?
	Ok(({ columns, value }, end))
}

update : Parse, U64, List(Syntax.Common) -> Parse.Step(Syntax.Statement)
update = |p, at, with_| {
	start = or_action(p, at + 1)?
	(table, after_table) = p.table(start)?
	(name, after_name) = alias(p, after_table)?
	set_start = p.expect_keys(after_name, ["set"])?
	(sets, after_sets) = p.separated(set_start, set)?
	(from, after_from) = if (p.key(after_sets) == "from") sources(p, after_sets + 1)? else ([], after_sets)
	(where_, after_where) = clause(p, after_from, ["where"])?
	(outputs, end) = returning(p, after_where)?
	Ok((Update({ with_, table, alias: name, sets, from, where_, returning: outputs }), end))
}

delete : Parse, U64, List(Syntax.Common) -> Parse.Step(Syntax.Statement)
delete = |p, at, with_| {
	start = p.expect_keys(at + 1, ["from"])?
	(table, after_table) = p.table(start)?
	(name, after_name) = alias(p, after_table)?
	(where_, after_where) = clause(p, after_name, ["where"])?
	(outputs, end) = returning(p, after_where)?
	Ok((Delete({ with_, table, alias: name, where_, returning: outputs }), end))
}

read_sql : Str -> Str
read_sql = |sql| match Parse.of(sql) {
	Err(problem) => problem
	Ok(p) => match p.statement() {
		Err(problem) => problem
		Ok(_) => "ok"
	}
}

expect read_sql("SELECT id, name FROM planets WHERE id = :id AND NOT a IS NOT NULL ORDER BY 1 DESC LIMIT 5 OFFSET 2;") == "ok"
expect read_sql("SELECT id, name FORM planets") == "syntax error near \"planets\" (line 1, column 22)"
expect read_sql("SELECT id FROM planets WHERE") == "syntax error: the SQL ends too early"
expect read_sql("DELETE FROM a; DELETE FROM b") == "write one statement in each query"
expect read_sql("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n) SELECT sum(i) OVER (PARTITION BY i ORDER BY i ROWS BETWEEN 1 PRECEDING AND CURRENT ROW) FROM n") == "ok"
expect read_sql("INSERT INTO t(a,b) VALUES (1,2),(3,4) ON CONFLICT(a) DO UPDATE SET b=excluded.b WHERE b<3 RETURNING *") == "ok"
expect read_sql("SELECT CASE a WHEN 1 THEN 'x' ELSE CAST(b AS VARCHAR(20)) END, count(*) FILTER (WHERE a IN (1,2)) FROM t LEFT OUTER JOIN u USING (id), (SELECT 1) AS s") == "ok"
expect read_sql("CREATE TABLE a(x)") == "the checker reads SELECT, INSERT, UPDATE and DELETE; run other statements with SQLite.query"
