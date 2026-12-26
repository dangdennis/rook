## Turns a row of SQLite values into the record or single value a query is read as, with
## `Try(T, [Null])` for a value that can be NULL.
##
## `Nulls` and `Kinds` read that type instead of a row, while the program compiles: they
## answer the parser Roc derives for it with every value NULL and with none.
Row := [Decode, Nulls, Kinds].{
	Value : [Null, Real(F64), Integer(I64), String(Str), Bytes(List(U8))]

	Kind : [Integer, Real, Text, Blob, NoRows, Unread]

	Field : { name : Str, kind : Kind, nullable : Bool }

	Shape : [Record(List(Field)), Scalar(Field)]

	Stored : [Null, Integer, Real, Text, Blob]

	Error : [MissingField(Str), UnexpectedType({ actual : Stored, column : Str, expected : Stored }), NestedRecord]

	## `next` is one past the column being read.
	State : { columns : List(Str), values : List(Value), next : U64, record : Bool, fields : List(Field) }

	Parser(row) : State -> Try({ value : row, rest : State }, Error)

	## The fields of a type, from its parser with `Nulls` and with `Kinds`.
	shape : Parser(row), Parser(row) -> Try(Shape, [NestedRecord])
	shape = |nulls, kinds| {
		with_nulls = nulls(start) ? |_| NestedRecord
		with_kinds = kinds(start) ? |_| NestedRecord
		# The first run finds the names of the fields that accept NULL, the second their types.
		fields = with_kinds.rest.fields.map(|f| { ..f, nullable: with_nulls.rest.fields.any(|n| n.name == f.name and n.nullable) })
		if with_kinds.rest.record {
			Ok(Record(fields))
		} else {
			match fields.first() {
				Ok(f) => Ok(Scalar(f))
				Err(_) => Ok(Record([]))
			}
		}
	}

	decode : Parser(row), List(Str), List(Value) -> Try(row, Error)
	decode = |parse, columns, values| {
		parsed = parse({ ..start, columns, values })?
		Ok(parsed.value)
	}

	## What `NoRows` leaves in place of a field.
	no_rows : State -> State
	no_rows = |state| kind(state, NoRows)

	rename_field : Row, Str -> Str
	rename_field = |_, name| name

	missing_field : Row, Str -> Error
	missing_field = |_, name| MissingField(name)

	parse_record_start : Row, State -> Try([Counted({ len : U64, rest : State }), Uncounted(State)], Error)
	parse_record_start = |_, state| if (state.record) Err(NestedRecord) else Ok(Uncounted({ ..state, record: True }))

	parse_record_field : Row,
	Encoding.FieldName.FieldNames(_shape),
	State -> Try(
		[
			Field({ field : Encoding.FieldName(_shape), rest : State }),
			TryField({ name : Str, rest : State }),
			TryFieldCaseless({ name : Str, rest : State }),
			Continue(State),
			Done(State),
		],
		Error,
	)
	parse_record_field = |mode, names, state| match mode {
		Decode => match state.columns.get(state.next) {
			Ok(name) => Ok(TryField({ name, rest: { ..state, next: state.next + 1 } }))
			Err(_) => Ok(Done(state))
		}
		Nulls | Kinds => {
			known = if state.next == 0 {
				{ ..state, fields: names.iter().fold([], |all, name| all.append({ name: name.name(), kind: Unread, nullable: False })) }
			} else {
				state
			}
			match known.fields.get(known.next) {
				Ok(f) => Ok(TryField({ name: f.name, rest: { ..known, next: known.next + 1 } }))
				Err(_) => Ok(Done(known))
			}
		}
	}

	parse_record_after_field : Row, State -> Try([Continue(State), Done(State)], Error)
	parse_record_after_field = |_, state| Ok(Continue(state))

	skip_record_field : Row, State -> Try(State, Error)
	skip_record_field = |_, state| Ok(state)

	parse_null : Row, State -> Try(State, Error)
	parse_null = |mode, state| match mode {
		Decode => match current(state) {
			Null => Ok(state)
			value => Err(wrong(state, value, Null))
		}
		Nulls => Ok(note(state, |f| { ..f, nullable: True }))
		Kinds => Err(wrong(state, Null, Null))
	}

	parse_str : Row, State -> Try({ value : Str, rest : State }, Error)
	parse_str = |mode, state| match (mode, current(state)) {
		(Decode, String(value)) => Ok({ value, rest: state })
		(Decode, other) => Err(wrong(state, other, Text))
		_ => Ok({ value: "", rest: kind(state, Text) })
	}

	parse_i64 : Row, State -> Try({ value : I64, rest : State }, Error)
	parse_i64 = |mode, state| match (mode, current(state)) {
		(Decode, Integer(value)) => Ok({ value, rest: state })
		(Decode, other) => Err(wrong(state, other, Integer))
		_ => Ok({ value: 0, rest: kind(state, Integer) })
	}

	parse_f64 : Row, State -> Try({ value : F64, rest : State }, Error)
	parse_f64 = |mode, state| match (mode, current(state)) {
		(Decode, Real(value)) => Ok({ value, rest: state })
		(Decode, other) => Err(wrong(state, other, Real))
		_ => Ok({ value: 0, rest: kind(state, Real) })
	}

	parse_bytes : Row, State -> Try({ value : List(U8), rest : State }, Error)
	parse_bytes = |mode, state| match (mode, current(state)) {
		(Decode, Bytes(value)) => Ok({ value, rest: state })
		(Decode, other) => Err(wrong(state, other, Blob))
		_ => Ok({ value: [], rest: kind(state, Blob) })
	}
}

start : Row.State
start = { columns: [], values: [], next: 0, record: False, fields: [] }

at : Row.State -> U64
at = |state| if (state.next == 0) 0 else state.next - 1

current : Row.State -> Row.Value
current = |state| state.values.get(at(state)) ?? Null

wrong : Row.State, Row.Value, Row.Stored -> Row.Error
wrong = |state, value, expected| {
	actual = match value {
		Null => Null
		Real(_) => Real
		Integer(_) => Integer
		String(_) => Text
		Bytes(_) => Blob
	}
	UnexpectedType({ actual, column: state.columns.get(at(state)) ?? "", expected })
}

note : Row.State, (Row.Field -> Row.Field) -> Row.State
note = |state, change| {
	fields = if (state.record) state.fields else [{ name: "", kind: Unread, nullable: False }]
	{ ..state, fields: fields.update(at(state), change) ?? fields }
}

kind : Row.State, Row.Kind -> Row.State
kind = |state, found| note(state, |f| { ..f, kind: found })

shape_of : row -> Try(Row.Shape, [NestedRecord])
	where [row.parser_for : Row -> Row.Parser(row)]
shape_of = |_| {
	Result : row
	Row.shape(Result.parser_for(Row.Nulls), Result.parser_for(Row.Kinds))
}

read : List(Str), List(Row.Value) -> Try(row, Row.Error)
	where [row.parser_for : Row -> Row.Parser(row)]
read = |columns, values| {
	Result : row
	Row.decode(Result.parser_for(Row.Decode), columns, values)
}

Sample : { id : I64, name : Try(Str, [Null]) }

expect {
	sample : Sample
	sample = { id: 1, name: Err(Null) }
	shape_of(sample) == Ok(Record([{ name: "id", kind: Integer, nullable: False }, { name: "name", kind: Text, nullable: True }]))
}
expect shape_of(1.5.F64) == Ok(Scalar({ name: "", kind: Real, nullable: False }))
expect shape_of({}) == Ok(Record([]))
expect shape_of({ inner: { id: 1.I64 } }) == Err(NestedRecord)

expect {
	row : Try(Sample, _)
	row = read(["name", "more", "id"], [Null, Real(1), Integer(7)])
	row == Ok({ id: 7, name: Err(Null) })
}

expect {
	row : Try(Sample, _)
	row = read(["id", "name"], [Null, String("a")])
	row == Err(UnexpectedType({ actual: Null, column: "id", expected: Integer }))
}

expect {
	row : Try(Sample, _)
	row = read(["id"], [Integer(1)])
	row == Err(MissingField("name"))
}

expect {
	count : Try(Try(I64, [Null]), _)
	count = read(["n"], [Null])
	count == Ok(Err(Null))
}
