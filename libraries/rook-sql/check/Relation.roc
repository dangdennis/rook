## A table, view or subquery as the checker sees it: its columns and their types.
Relation :: [].{

	## What a value can be. `Number` is INTEGER or REAL. `Any` is a value whose type the
	## SQL doesn't show, such as a column declared without a type.
	Type : [Integer, Real, Number, Text, Blob, Any, Null]

	Value : { type : Type, nullable : Bool }

	## `not_null` refuses NULL, `required` also has no default, `generated` takes no
	## value at all, and a `hidden` column is left out of `*`.
	Column : { name : Str, value : Value, not_null : Bool, required : Bool, generated : Bool, hidden : Bool }

	## `rowid` names the column that a query for `rowid` gives. `uniques` holds the columns of each unique index by its name; an index on
	## expressions or with a WHERE has none.
	Table : { name : Str, columns : List(Column), rowid : [NoRowid, Rowid(Str)], view : Bool, uniques : List({ name : Str, columns : List(Str) }) }

	column : Str, Value -> Column
	column = |name, value| { name, value, not_null: False, required: False, generated: False, hidden: False }

	named : List(Table), Str -> Try(Table, [NotFound])
	named = |tables, name| tables.find_first(|t| Relation.same(t.name, name))

	## SQLite's names ignore the case of ASCII letters.
	same : Str, Str -> Bool
	same = |a, b| a.caseless_ascii_equals(b)

	## The type of a declared column, by SQLite's rules for affinity. A NUMERIC column can
	## hold any text that is not a number, so its type is `Any`.
	declared : Str -> Type
	declared = |words| {
		name = words.with_ascii_uppercased()
		if name.is_empty() or name == "ANY" {
			Any
		} else if name.contains("INT") {
			Integer
		} else if name.contains("CHAR") or name.contains("CLOB") or name.contains("TEXT") {
			Text
		} else if name.contains("BLOB") {
			Blob
		} else if name.contains("REAL") or name.contains("FLOA") or name.contains("DOUB") {
			Real
		} else {
			Any
		}
	}

	## A type that holds the values of both.
	both : Type, Type -> Type
	both = |a, b| match (a, b) {
		(Null, other) => other
		(other, Null) => other
		_ => if a == b {
			a
		} else if Relation.is_number(a) and Relation.is_number(b) {
			Number
		} else {
			Any
		}
	}

	is_number : Type -> Bool
	is_number = |t| match t {
		Integer | Real | Number => True
		_ => False
	}

	type_name : Type -> Str
	type_name = |t| match t {
		Integer => "INTEGER"
		Real => "REAL"
		Number => "INTEGER or REAL"
		Text => "TEXT"
		Blob => "BLOB"
		Any => "of any type"
		Null => "NULL"
	}

	## `(did you mean ...?)` for the name closest to a misspelled one, or nothing.
	hint : Str, List(Str) -> Str
	hint = |wrong, names| {
		limit = U64.min(3, U64.max(1, wrong.count_utf8_bytes() // 2))
		best = names.fold(
			{ name: "", distance: limit + 1 },
			|found, name| {
				d = distance(wrong.with_ascii_lowercased().to_utf8(), name.with_ascii_lowercased().to_utf8())
				if (d < found.distance) { name, distance: d } else found
			},
		)
		if (best.name.is_empty()) "" else " (did you mean `${best.name}`?)"
	}
}

distance : List(U8), List(U8) -> U64
distance = |a, b| {
	var $above = []
	while $above.len() <= b.len() {
		$above = $above.append($above.len())
	}
	for x in a {
		var $row = [($above.first() ?? 0) + 1]
		var $i = 0.U64
		for y in b {
			replace = ($above.get($i) ?? 0) + (if (x == y) 0 else 1)
			remove = ($above.get($i + 1) ?? 0) + 1
			insert = ($row.get($i) ?? 0) + 1
			$row = $row.append(U64.min(replace, U64.min(remove, insert)))
			$i = $i + 1
		}
		$above = $row
	}
	$above.last() ?? 0
}

expect Relation.hint("nmae", ["id", "name"]) == " (did you mean `name`?)"
expect Relation.hint("planet", ["moons", "planets"]) == " (did you mean `planets`?)"
expect Relation.hint("zzz", ["id"]) == ""
expect Relation.declared("VARCHAR") == Text
expect Relation.declared("BIGINT") == Integer
expect Relation.declared("DOUBLE PRECISION") == Real
expect Relation.declared("DATETIME") == Any
