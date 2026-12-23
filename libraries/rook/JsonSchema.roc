## The JSON Schema of a body or a parameter, for OpenAPI: `JsonSchema.of({ type:
## "object", required: ["id"] })`. Its own type, so text such as `"integer"` is not a
## schema.
JsonSchema :: Str.{

	## Encode a value, usually a record, as the schema. A `NaN` or an infinity crashes;
	## for a top-level schema, that stops the build.
	of = |value| JsonSchema.(json_text(value))

	string : JsonSchema
	string = of({ type: "string" })

	## An object with these required properties.
	record : List((Str, JsonSchema)) -> JsonSchema
	record = |fields| {
		property = |(name, schema)| "${json_text(name)}:${schema.to_str()}"
		props = Str.join_with(fields.map(property), ",")
		required = json_text(fields.map(|(name, _)| name))
		JsonSchema.("{\"properties\":{${props}},\"required\":${required},\"type\":\"object\"}")
	}

	array : JsonSchema -> JsonSchema
	array = |schema| JsonSchema.("{\"items\":${schema.to_str()},\"type\":\"array\"}")

	## The schema with a `default`, as OpenAPI shows it for a query parameter.
	with_default = |JsonSchema.(text), value| {
		encoded = json_text(value)
		if text == "{}" {
			JsonSchema.("{\"default\":${encoded}}")
		} else if text.starts_with("{") and text.ends_with("}") {
			JsonSchema.("${text.drop_suffix("}")},\"default\":${encoded}}")
		} else {
			JsonSchema.("{\"allOf\":[${text}],\"default\":${encoded}}")
		}
	}

	to_str : JsonSchema -> Str
	to_str = |JsonSchema.(text)| text

	## Compares the text, including field order.
	is_eq : JsonSchema, JsonSchema -> Bool
	is_eq = |JsonSchema.(a), JsonSchema.(b)| a == b

	to_inspect : JsonSchema -> Str
	to_inspect = |JsonSchema.(text)| text

	## Encoded as its text, so the route catalog keeps a JSON string.
	encoder_for : encoding -> (JsonSchema, state -> Try(state, err))
		where [encoding.encode_str : Str, state -> Try(state, err)]
	encoder_for = |_| {
		Encoding : encoding
		|JsonSchema.(text), state| Encoding.encode_str(text, state)
	}
}

json_text = |value|
	match Json.to_str_try(value) {
		Ok(text) => text
		Err(_) => crash "A JSON Schema cannot hold NaN or an infinity"
	}

expect JsonSchema.string.to_str() == "{\"type\":\"string\"}"
expect JsonSchema.of({ type: "array", items: { type: "integer" } }).to_str() == "{\"items\":{\"type\":\"integer\"},\"type\":\"array\"}"
expect JsonSchema.of({ type: "number", minimum: 0.5.F64 }).to_str() == "{\"minimum\":0.5,\"type\":\"number\"}"
expect JsonSchema.string.with_default("a\"b").to_str() == "{\"type\":\"string\",\"default\":\"a\\\"b\"}"
expect JsonSchema.of({ type: "integer" }).with_default(10.U64).to_str() == "{\"type\":\"integer\",\"default\":10}"
expect JsonSchema.of({ type: "boolean" }).with_default(Bool.False).to_str() == "{\"type\":\"boolean\",\"default\":false}"
expect JsonSchema.of({}).with_default(-3.I64).to_str() == "{\"default\":-3}"
expect JsonSchema.of(Bool.True).with_default(1.5.F64).to_str() == "{\"allOf\":[true],\"default\":1.5}"
expect JsonSchema.of({ type: "string" }) == JsonSchema.string
expect Json.to_str({ schema: JsonSchema.string }) == "{\"schema\":\"{\\\"type\\\":\\\"string\\\"}\"}"
