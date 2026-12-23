import pf.Pg

## One flat PostgreSQL row, parsed into the caller's record. Field names must match
## exactly, and SQL NULL is never coerced.
PgRow :: [Fields].{
	Error : [UnexpectedOutput]

	Cursor : { names : List(Str), values : List(Pg.Value), current : Pg.Value }

	Parser(row) : Cursor -> Try({ value : row, rest : Cursor }, Error)

	parser : {} -> (List(Str), List(Pg.Value) -> Try(row, Error))
		where [row.parser_for : PgRow -> Parser(row)]
	parser = |_| {
		Row : row
		parse = Row.parser_for(Fields)
		|names, values| {
			parsed = parse({ names, values, current: Null })?
			if !parsed.rest.names.is_empty() or !parsed.rest.values.is_empty() {
				return Err(UnexpectedOutput)
			}
			Ok(parsed.value)
		}
	}

	decode : Pg.Rows -> Try(List(row), Error)
		where [row.parser_for : PgRow -> Parser(row)]
	decode = |result| {
		parse = parser({})
		var $out = []
		for values in result.rows {
			item = parse(result.columns, values)?
			$out = $out.append(item)
		}
		Ok($out)
	}

	rename_field = |_, name| name

	parse_record_start : PgRow, Cursor -> Try([Counted({ len : U64, rest : Cursor }), Uncounted(Cursor)], Error)
	parse_record_start = |_, cursor| Ok(Uncounted(cursor))

	FieldStep(shape) : [
		Field({ field : Encoding.FieldName(shape), rest : Cursor }),
		TryField({ name : Str, rest : Cursor }),
		TryFieldCaseless({ name : Str, rest : Cursor }),
		Continue(Cursor),
		Done(Cursor),
	]

	parse_record_field : PgRow, Encoding.FieldName.FieldNames(shape), Cursor -> Try(FieldStep(shape), Error)
	parse_record_field = |_, _, cursor| match (cursor.names, cursor.values) {
		([name, .. as names], [current, .. as values]) => Ok(TryField({ name, rest: { names, values, current } }))
		([], []) => Ok(Done(cursor))
		_ => Err(UnexpectedOutput)
	}

	parse_record_after_field : PgRow, Cursor -> Try([Continue(Cursor), Done(Cursor)], Error)
	parse_record_after_field = |_, cursor| Ok(Continue(cursor))

	skip_record_field : PgRow, Cursor -> Try(Cursor, Error)
	skip_record_field = |_, cursor| Ok(cursor)

	invalid_value = |_, _| UnexpectedOutput

	missing_field = |_, _| UnexpectedOutput

	parse_str : PgRow, Cursor -> Try({ value : Str, rest : Cursor }, Error)
	parse_str = |_, cursor| match cursor.current {
		Text(value) => Ok({ value, rest: cursor })
		_ => Err(UnexpectedOutput)
	}

	parse_i64 : PgRow, Cursor -> Try({ value : I64, rest : Cursor }, Error)
	parse_i64 = |_, cursor| match cursor.current {
		Integer(value) => Ok({ value, rest: cursor })
		_ => Err(UnexpectedOutput)
	}

	parse_bool : PgRow, Cursor -> Try({ value : Bool, rest : Cursor }, Error)
	parse_bool = |_, cursor| match cursor.current {
		Boolean(value) => Ok({ value, rest: cursor })
		_ => Err(UnexpectedOutput)
	}

	parse_f64 : PgRow, Cursor -> Try({ value : F64, rest : Cursor }, Error)
	parse_f64 = |_, cursor| match cursor.current {
		Real(value) => Ok({ value, rest: cursor })
		_ => Err(UnexpectedOutput)
	}
}
