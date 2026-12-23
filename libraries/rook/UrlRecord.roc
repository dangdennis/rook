import QueryField
import UrlField

## Turns an app's parameter record, such as `{ page: 2, tag: "roc" }`, into named URL
## values and back for `Route`.
UrlRecord :: [Fields].{

	## The values written so far, and the name of the current field.
	State(a) : { name : Str, values : List((Str, a)) }

	rename_field = |_, name| name

	encode_record = |state, _, fields| {
		# Runs when a route is declared, so a nested record crashes at startup.
		if !state.name.is_empty() {
			crash "URL parameters must be a flat record"
		}
		fields(
			state,
			|cursor, name, write| {
				next = write({ ..cursor, name })?
				Ok({ ..next, name: "" })
			},
		)
	}

	encode_u64 : U64, State(UrlField.Value) -> Try(State(UrlField.Value), [])
	encode_u64 = |value, state| Ok(appended(state, Count(value)))

	encode_str : Str, State(UrlField.Value) -> Try(State(UrlField.Value), [])
	encode_str = |value, state| Ok(appended(state, Text(value)))

	encode_i64 : I64, State(UrlField.Value) -> Try(State(UrlField.Value), [])
	encode_i64 = |value, state| Ok(appended(state, Integer(value)))

	encode_bool : Bool, State(UrlField.Value) -> Try(State(UrlField.Value), [])
	encode_bool = |value, state| Ok(appended(state, Boolean(value)))

	encode_f64 : F64, State(UrlField.Value) -> Try(State(UrlField.Value), [])
	encode_f64 = |value, state| Ok(appended(state, Number(value)))

	encode_rule : UrlField, State(UrlField) -> Try(State(UrlField), [])
	encode_rule = |value, state| Ok(appended(state, value))

	encode_query_field : QueryField, State(QueryField) -> Try(State(QueryField), [])
	encode_query_field = |value, state| Ok(appended(state, value))

	values : record -> List((Str, a))
		where [record.encoder_for : UrlRecord -> (record, State(a) -> Try(State(a), []))]
	values = |record| {
		Record : record
		encode = Record.encoder_for(Fields)
		match encode(record, { name: "", values: [] }) {
			Ok(state) => state.values
		}
	}

	Cursor : { remaining : List((Str, UrlField.Value)), value : UrlField.Value }

	Error : [BadRequest(Str)]

	## The `encoder_for` of a value `x` in a record whose fields hold `item`.
	Encoder(x, item) : UrlRecord -> (x, State(item) -> Try(State(item), []))

	## The `parser_for` of a value `x`.
	Parser(x) : Cursor -> Try({ value : x, rest : Cursor }, Error)

	RecordStart : [Counted({ len : U64, rest : Cursor }), Uncounted(Cursor)]

	FieldStep(shape) : [
		Field({ field : Encoding.FieldName(shape), rest : Cursor }),
		TryField({ name : Str, rest : Cursor }),
		TryFieldCaseless({ name : Str, rest : Cursor }),
		Continue(Cursor),
		Done(Cursor),
	]

	parse_record_start : UrlRecord, Cursor -> Try(RecordStart, Error)
	parse_record_start = |_, cursor| Ok(Uncounted(cursor))

	parse_record_field : UrlRecord, Encoding.FieldName.FieldNames(shape), Cursor -> Try(FieldStep(shape), Error)
	parse_record_field = |_, _, cursor| match cursor.remaining {
		[(name, value), .. as remaining] => Ok(TryField({ name, rest: { remaining, value } }))
		[] => Ok(Done(cursor))
	}

	parse_u64 : UrlRecord, Cursor -> Try({ value : U64, rest : Cursor }, Error)
	parse_u64 = |_, cursor| match cursor.value {
		Count(v) => Ok({ value: v, rest: cursor })
		_ => Err(BadRequest("Expected U64 URL field"))
	}

	parse_str : UrlRecord, Cursor -> Try({ value : Str, rest : Cursor }, Error)
	parse_str = |_, cursor| match cursor.value {
		Text(v) => Ok({ value: v, rest: cursor })
		_ => Err(BadRequest("Expected Str URL field"))
	}

	parse_i64 : UrlRecord, Cursor -> Try({ value : I64, rest : Cursor }, Error)
	parse_i64 = |_, cursor| match cursor.value {
		Integer(v) => Ok({ value: v, rest: cursor })
		_ => Err(BadRequest("Expected I64 URL field"))
	}

	parse_bool : UrlRecord, Cursor -> Try({ value : Bool, rest : Cursor }, Error)
	parse_bool = |_, cursor| match cursor.value {
		Boolean(v) => Ok({ value: v, rest: cursor })
		_ => Err(BadRequest("Expected Bool URL field"))
	}

	parse_f64 : UrlRecord, Cursor -> Try({ value : F64, rest : Cursor }, Error)
	parse_f64 = |_, cursor| match cursor.value {
		Number(v) => Ok({ value: v, rest: cursor })
		_ => Err(BadRequest("Expected F64 URL field"))
	}

	parse_record_after_field : UrlRecord, Cursor -> Try([Continue(Cursor), Done(Cursor)], Error)
	parse_record_after_field = |_, cursor| Ok(Continue(cursor))

	skip_record_field : UrlRecord, Cursor -> Try(Cursor, Error)
	skip_record_field = |_, _| Err(BadRequest("Unexpected URL field"))

	invalid_value = |_, _| BadRequest("Invalid URL record")

	missing_field = |_, name| BadRequest("Missing URL field: ${name}")

	## A reader for the app's record, checked against the route's declared fields. A
	## difference crashes at startup.
	decoder : List((Str, UrlField.Value)) -> { sample : record, read : List((Str, UrlField.Value)) -> Try(record, Error) }
		where [
			record.parser_for : UrlRecord -> (Cursor -> Try({ value : record, rest : Cursor }, Error)),
			record.encoder_for : UrlRecord -> (record, State(UrlField.Value) -> Try(State(UrlField.Value), [])),
		]
	decoder = |sample| {
		Record : record
		parse_record = Record.parser_for(Fields)
		read = |pairs| parse_record({ remaining: pairs, value: Count(0) }).map_ok(|parsed| parsed.value)
		mismatch = "URL declaration and application record must have the same field names and types"
		example = read(sample) ?? (crash mismatch)
		if values(example).len() != sample.len() {
			crash "URL fields must match the application record"
		}
		{ sample: example, read }
	}
}

appended : UrlRecord.State(a), a -> UrlRecord.State(a)
appended = |state, value| { ..state, values: state.values.append((state.name, value)) }
