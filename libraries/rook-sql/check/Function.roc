import Relation

## What SQLite's built-in functions take and give.
Function :: [].{

	## An argument: its value, and the text of a literal, empty for anything else.
	Arg : { value : Relation.Value, literal : Str }

	Kind : [Scalar, Aggregate, Ranking]

	## How a function takes part in a query. `min` and `max` are aggregates of one
	## argument and plain functions of more.
	kind : Str, U64 -> Kind
	kind = |name, count| if aggregates.contains(name) or (count == 1 and (name == "min" or name == "max")) {
		Aggregate
	} else if rankings.contains(name) {
		Ranking
	} else {
		Scalar
	}

	names : List(Str)
	names = takes.map(|f| f.name).concat(["count", "min", "max", "coalesce", "ifnull", "iif", "if"])

	## The result of a scalar function.
	scalar : Str, List(Arg) -> Try(Relation.Value, Str)
	scalar = |name, args| {
		count = args.len()
		first = args.first() ?? { value: { type: Null, nullable: True }, literal: "" }
		any_null = args.any(|a| a.value.nullable)
		match name {
			"min" | "max" => return Ok({ type: unify(args), nullable: any_null })
			"coalesce" | "ifnull" => {
				counted(name, count, 2, if (name == "ifnull") 2 else 127)?
				return Ok({ type: unify(args), nullable: args.all(|a| a.value.nullable) })
			}
			"iif" | "if" => {
				counted(name, count, 2, 127)?
				# Conditions are at the even places, except for a last value with none.
				values = args.map_with_index(|a, i| { a, keep: i % 2 == 1 or (i + 1 == count and count % 2 == 1) }).keep_if(|v| v.keep).map(|v| v.a)
				return Ok({ type: unify(values), nullable: count % 2 == 0 or values.any(|a| a.value.nullable) })
			}
			_ => {}
		}
		known = takes.find_first(|f| f.name == name)
			? |_| "the checker doesn't know the function `${name}`${Relation.hint(name, names)}; run this query with SQLite.query if SQLite has it"
		counted(name, count, known.least, known.most)?
		if (name == "json_object" or name == "jsonb_object") and count % 2 == 1 {
			return Err("json_object() takes names and values in pairs")
		}
		numeric = match first.value.type {
			Integer => Integer
			Real => Real
			_ => Number
		}
		type = match known.gives {
			Fixed(fixed) => fixed
			Same => first.value.type
			Numeric => numeric
			TextOrBlob => match first.value.type {
				Blob | Any => first.value.type
				_ => Text
			}
			Seconds => if args.any(|a| a.literal == "'subsec'" or a.literal == "'subsecond'") {
				Real
			} else if args.drop_first(1).all(|a| !a.literal.is_empty()) {
				Integer
			} else {
				Number
			}
		}
		nullable = match known.null {
			Never => False
			Sometimes => True
			WithNull => any_null
			Time => !(count == 0 or (count == 1 and first.literal == "'now'"))
			Format => !(count == 2 and is_time_format(first.literal) and (args.get(1).map_ok(|a| a.literal) ?? "") == "'now'")
		}
		Ok({ type, nullable })
	}

	## The result of an aggregate. `full` says that every group has a row for it.
	aggregate : Str, List(Arg), { star : Bool, full : Bool } -> Try(Relation.Value, Str)
	aggregate = |name, args, { star, full }| {
		if name == "count" {
			if star or args.len() <= 1 {
				return Ok({ type: Integer, nullable: False })
			}
			return Err(wrong_count(name))
		}
		counted(name, args.len(), if (name == "string_agg" or name.ends_with("_object")) 2 else 1, if (name == "group_concat" or name == "string_agg" or name.ends_with("_object")) 2 else 1)?
		arg = args.first().map_ok(|a| a.value) ?? { type: Null, nullable: True }
		nullable = !full or arg.nullable
		Ok(
			match name {
				"sum" => { type: if (arg.type == Integer or arg.type == Real) arg.type else Number, nullable }
				"avg" => { type: Real, nullable }
				"total" => { type: Real, nullable: False }
				"min" | "max" => { type: arg.type, nullable }
				"group_concat" | "string_agg" => { type: Text, nullable }
				"jsonb_group_array" | "jsonb_group_object" => { type: Blob, nullable: False }
				_ => { type: Text, nullable: False }
			},
		)
	}

	## The result of a function that only works with OVER.
	ranking : Str, List(Arg), { framed : Bool } -> Try(Relation.Value, Str)
	ranking = |name, args, { framed }| {
		first = args.first().map_ok(|a| a.value) ?? { type: Null, nullable: True }
		match name {
			"row_number" | "rank" | "dense_rank" => {
				counted(name, args.len(), 0, 0)?
				Ok({ type: Integer, nullable: False })
			}
			"percent_rank" | "cume_dist" => {
				counted(name, args.len(), 0, 0)?
				Ok({ type: Real, nullable: False })
			}
			"ntile" => {
				counted(name, args.len(), 1, 1)?
				Ok({ type: Integer, nullable: False })
			}
			"lag" | "lead" => {
				counted(name, args.len(), 1, 3)?
				match args {
					[value, _, default] => Ok({ type: unify([value, default]), nullable: value.value.nullable or default.value.nullable })
					_ => Ok({ ..first, nullable: True })
				}
			}
			"nth_value" => {
				counted(name, args.len(), 2, 2)?
				Ok({ ..first, nullable: True })
			}
			_ => {
				counted(name, args.len(), 1, 1)?
				Ok({ ..first, nullable: first.nullable or framed })
			}
		}
	}
}

aggregates : List(Str)
aggregates = ["count", "sum", "total", "avg", "group_concat", "string_agg", "json_group_array", "json_group_object", "jsonb_group_array", "jsonb_group_object"]

rankings : List(Str)
rankings = ["row_number", "rank", "dense_rank", "percent_rank", "cume_dist", "ntile", "lag", "lead", "first_value", "last_value", "nth_value"]

unify : List(Function.Arg) -> Relation.Type
unify = |args| args.fold(Null, |t, a| Relation.both(t, a.value.type))

wrong_count : Str -> Str
wrong_count = |name| "wrong number of arguments to function ${name}()"

counted : Str, U64, U64, U64 -> Try({}, Str)
counted = |name, count, least, most| if (count >= least and count <= most) Ok({}) else Err(wrong_count(name))

## Whether a literal format has only the letters every SQLite version since 3.46 knows.
is_time_format : Str -> Bool
is_time_format = |literal| {
	bytes = literal.to_utf8()
	var $at = 0.U64
	while $at < bytes.len() {
		if (bytes.get($at) ?? 0) == '%' {
			if !"dfHjJmMsSwWY%".to_utf8().contains(bytes.get($at + 1) ?? 0) {
				return False
			}
			$at = $at + 2
		} else {
			$at = $at + 1
		}
	}
	!literal.is_empty()
}

Gives : [Fixed(Relation.Type), Same, Numeric, TextOrBlob, Seconds]

## When a function gives NULL. `WithNull` is only for a NULL argument.
Nulls : [Never, Sometimes, WithNull, Time, Format]

Rule : { name : Str, least : U64, most : U64, gives : Gives, null : Nulls }

rule : Str, U64, U64, Gives, Nulls -> Rule
rule = |name, least, most, gives, null| { name, least, most, gives, null }

takes : List(Rule)
takes = [
	rule("abs", 1, 1, Numeric, WithNull),
	rule("changes", 0, 0, Fixed(Integer), Never),
	rule("char", 0, 127, Fixed(Text), Never),
	rule("concat", 1, 127, Fixed(Text), Never),
	rule("concat_ws", 2, 127, Fixed(Text), WithNull),
	rule("date", 0, 127, Fixed(Text), Time),
	rule("datetime", 0, 127, Fixed(Text), Time),
	rule("format", 1, 127, Fixed(Text), Sometimes),
	rule("glob", 2, 2, Fixed(Integer), WithNull),
	rule("hex", 1, 1, Fixed(Text), Never),
	rule("instr", 2, 2, Fixed(Integer), WithNull),
	rule("json", 1, 1, Fixed(Text), WithNull),
	rule("json_array", 0, 127, Fixed(Text), Never),
	rule("json_array_length", 1, 2, Fixed(Integer), Sometimes),
	rule("json_extract", 2, 127, Fixed(Any), Sometimes),
	rule("json_insert", 1, 127, Fixed(Text), Sometimes),
	rule("json_object", 0, 127, Fixed(Text), Never),
	rule("json_patch", 2, 2, Fixed(Text), Sometimes),
	rule("json_quote", 1, 1, Fixed(Text), Never),
	rule("json_remove", 1, 127, Fixed(Text), Sometimes),
	rule("json_replace", 1, 127, Fixed(Text), Sometimes),
	rule("json_set", 1, 127, Fixed(Text), Sometimes),
	rule("json_type", 1, 2, Fixed(Text), Sometimes),
	rule("json_valid", 1, 2, Fixed(Integer), WithNull),
	rule("jsonb_array", 0, 127, Fixed(Blob), Never),
	rule("jsonb_extract", 2, 127, Fixed(Any), Sometimes),
	rule("jsonb_object", 0, 127, Fixed(Blob), Never),
	rule("jsonb_set", 1, 127, Fixed(Blob), Sometimes),
	rule("jsonb", 1, 1, Fixed(Blob), WithNull),
	rule("julianday", 0, 127, Fixed(Real), Time),
	rule("last_insert_rowid", 0, 0, Fixed(Integer), Never),
	rule("length", 1, 1, Fixed(Integer), WithNull),
	rule("like", 2, 3, Fixed(Integer), WithNull),
	rule("likelihood", 2, 2, Same, WithNull),
	rule("likely", 1, 1, Same, WithNull),
	rule("lower", 1, 1, Fixed(Text), WithNull),
	rule("ltrim", 1, 2, Fixed(Text), WithNull),
	rule("nullif", 2, 2, Same, Sometimes),
	rule("octet_length", 1, 1, Fixed(Integer), WithNull),
	rule("printf", 1, 127, Fixed(Text), Sometimes),
	rule("quote", 1, 1, Fixed(Text), Never),
	rule("random", 0, 0, Fixed(Integer), Never),
	rule("randomblob", 1, 1, Fixed(Blob), Never),
	rule("replace", 3, 3, Fixed(Text), WithNull),
	rule("round", 1, 2, Fixed(Real), WithNull),
	rule("rtrim", 1, 2, Fixed(Text), WithNull),
	rule("sign", 1, 1, Fixed(Integer), Sometimes),
	rule("sqlite_version", 0, 0, Fixed(Text), Never),
	rule("strftime", 1, 127, Fixed(Text), Format),
	rule("substr", 2, 3, TextOrBlob, WithNull),
	rule("substring", 2, 3, TextOrBlob, WithNull),
	rule("time", 0, 127, Fixed(Text), Time),
	rule("total_changes", 0, 0, Fixed(Integer), Never),
	rule("trim", 1, 2, Fixed(Text), WithNull),
	rule("typeof", 1, 1, Fixed(Text), Never),
	rule("unhex", 1, 2, Fixed(Blob), Sometimes),
	rule("unicode", 1, 1, Fixed(Integer), Sometimes),
	rule("unixepoch", 0, 127, Seconds, Time),
	rule("unlikely", 1, 1, Same, WithNull),
	rule("upper", 1, 1, Fixed(Text), WithNull),
	rule("zeroblob", 1, 1, Fixed(Blob), Never),
	# FTS5's functions, whose first argument is the table.
	rule("bm25", 1, 127, Fixed(Real), Never),
	rule("highlight", 4, 4, Fixed(Text), Sometimes),
	rule("snippet", 6, 6, Fixed(Text), Sometimes),
]
