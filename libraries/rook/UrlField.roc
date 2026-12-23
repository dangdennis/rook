import JsonSchema

## How a query or path parameter is read: its schema for the catalog, a sample value and
## a decoder.
UrlField :: { schema : JsonSchema, sample : Value, decode : Str -> Try(Value, Str) }.{

	Value : [Count(U64), Text(Str), Integer(I64), Boolean(Bool), Number(F64)]

	new : JsonSchema, Value, (Str -> Try(Value, Str)) -> UrlField
	new = |rule_schema, example, read|
		UrlField.{ schema: rule_schema, sample: example, decode: read }

	schema : UrlField -> JsonSchema
	schema = |field| field.schema

	sample : UrlField -> Value
	sample = |field| field.sample

	## Gives a message for a 400 when the text is invalid.
	decode : UrlField, Str -> Try(Value, Str)
	decode = |field, text| {
		read = field.decode
		read(text)
	}

	value_to_str : Value -> Str
	value_to_str = |value|
		match value {
			Count(n) => n.to_str()
			Integer(n) => n.to_str()
			Number(n) => n.to_str()
			Boolean(flag) => if (flag) "true" else "false"
			Text(text) => text
		}

	same_kind : Value, Value -> Bool
	same_kind = |x, y| match (x, y) {
		(Text(_), Text(_)) => True
		(Count(_), Count(_)) => True
		(Integer(_), Integer(_)) => True
		(Boolean(_), Boolean(_)) => True
		(Number(_), Number(_)) => True
		_ => False
	}
}
