import UrlRecord
import Validate
import Decimal
import Field
import JsonSchema
import UrlField

Schema :: [].{

	## Derive a `Body.Schema` for flat records. A field name that is in only one of the
	## rules and the raw input crashes when validation runs.
	##
	## ```roc test
	## import rook.Schema
	## import rook.Body
	##
	## order : Body.Schema({ title : Str, amount : Str }, { title : Str, amount : U64 })
	## order = Schema.record({
	##     title: Schema.text({ trim: True, min_bytes: 1, max_bytes: 80 }),
	##     amount: Schema.count({ min: 1, max: 10 }),
	## })
	##
	## expect (order.validate)({ title: " Rook ", amount: "2" }) == Ok({ title: "Rook", amount: 2 })
	## expect match (order.validate)({ title: "", amount: "11" }) {
	##     Err(errors) => errors.len() == 2
	##     Ok(_) => False
	## }
	## ```
	##
	## Annotate both the input and the output.
	record : rules -> { schema : JsonSchema, validate : raw -> Try(value, List((Str, Str))) }
		where [
			rules.encoder_for : UrlRecord.Encoder(rules, UrlField),
			raw.encoder_for : UrlRecord.Encoder(raw, UrlField.Value),
			value.encoder_for : UrlRecord.Encoder(value, UrlField.Value),
			value.parser_for : UrlRecord -> UrlRecord.Parser(value),
		]
	record = |definition| {
		rules = UrlRecord.values(definition)
		decode = UrlRecord.decoder(rules.map(|(name, rule)| (name, rule.sample())))
		schema = JsonSchema.record(rules.map(|(name, rule)| (name, rule.schema())))
		validate = |raw| {
			inputs = Dict.from_list(UrlRecord.values(raw))
			if inputs.len() != rules.len() {
				# Both record types are fixed when the app compiles, so a mismatch fails
				# every request alike, never on user input.
				crash "Body fields and input must match"
			}
			var $errors = []
			var $values = []
			for (name, rule) in rules {
				input = inputs.get(name) ?? (crash "Missing input field: ${name}")
				match rule.decode(UrlField.value_to_str(input)) {
					Ok(v) => {
						$values = $values.append((name, v))
					}
					Err(reason) => {
						$errors = $errors.append((name, reason))
					}
				}
			}
			if $errors.is_empty() {
				(decode.read)($values).map_err(|BadRequest(reason)| [("body", reason)])
			} else {
				Err($errors)
			}
		}
		{ schema, validate }
	}

	## A string, unchanged.
	string = scalar(
		{ parse: |s| Ok(s), json_schema: { type: "string" } },
		"",
		|s| Ok(s),
		|s| Text(s),
	)

	## Text within inclusive UTF-8 byte bounds, measured after any trimming.
	text = |options| {
		if options.min_bytes > options.max_bytes {
			crash "Schema.text requires min_bytes <= max_bytes"
		}
		range = "${options.min_bytes.to_str()}–${options.max_bytes.to_str()} UTF-8 bytes"
		when_measured = if options.trim {
			" after trimming"
		} else {
			""
		}
		definition = {
			parse: |input| {
				value = if options.trim {
					input.trim()
				} else {
					input
				}
				size = value.count_utf8_bytes()
				if size < options.min_bytes or size > options.max_bytes {
					Err("Enter ${range}${when_measured}.")
				} else {
					Ok(value)
				}
			},
			json_schema: { type: "string", description: "Value must contain ${range}${when_measured}." },
		}
		scalar(definition, "", |s| Ok(s), |s| Text(s))
	}

	## A whole number of 0 or more within inclusive bounds. Only its canonical form is
	## accepted, so each number has one URL.
	count = |bounds| {
		range : { min : U64, max : U64 }
		range = bounds
		read = |s| Decimal.canonical_u64(s).map_err(|_| "Expected a count")
		scalar(bounded("integer", range), range.min, read, |v| Count(v))
	}

	## A whole number within inclusive bounds, in canonical form only.
	integer = |bounds| {
		range : { min : I64, max : I64 }
		range = bounds
		read = |s| Decimal.canonical_i64(s).map_err(|_| "Expected an integer")
		scalar(bounded("integer", range), range.min, read, |v| Integer(v))
	}

	## A decimal number within inclusive bounds. Infinite bounds crash at startup.
	number = |bounds| {
		if !bounds.min.is_finite() or !bounds.max.is_finite() {
			crash "Schema.number requires finite bounds"
		}
		read = |s| F64.from_str(s).map_err(|_| "Expected a number")
		scalar(bounded("number", bounds), bounds.min, read, |v| Number(v))
	}

	## Exactly `true` or `false`.
	boolean = scalar(
		{ parse: |v| Ok(v), json_schema: { type: "boolean" } },
		False,
		|s| match s {
			"true" => Ok(True)
			"false" => Ok(False)
			_ => Err("Expected true or false")
		},
		|v| Boolean(v),
	)

	## A checkbox in a form: `True` for on, true, 1 or yes in any case, `False` when it is
	## missing or for off, false, 0 or no.
	checkbox = scalar(
		{ parse: |v| Ok(v), json_schema: { type: "string", description: "`on` when checked; missing when not." } },
		False,
		|s| {
			answer = s.trim().with_ascii_lowercased()
			if ["on", "true", "1", "yes"].contains(answer) {
				Ok(True)
			} else if ["", "off", "false", "0", "no"].contains(answer) {
				Ok(False)
			} else {
				Err("Expected a checkbox value")
			}
		},
		|v| Boolean(v),
	)

	## An email address, trimmed. See `Validate.email` for what it checks.
	email = scalar(
		{
			parse: |s| Validate.email(s.trim()).map_err(|_| "Enter an email address."),
			json_schema: { type: "string", format: "email" },
		},
		"",
		|s| Ok(s),
		|s| Text(s),
	)

	null = Field.new({
		parse: |value| {
			checked : Null
			checked = value
			Ok(checked)
		},
		json_schema: { type: "null" },
	})

	array = |item| Field.new({
		parse: |values| List.map_try(values, |value| item.parse(value)),
		json_schema: { type: "array", items: item.json_schema() },
	})

	## A JSON object with its schemas and required field names. `parse` turns the
	## decoded record into the handler's value, and can refuse it.
	object :
		{ required : List(Str), properties : props },
		(raw -> Try(value, err)) -> Field(
			{
				parse : raw -> Try(value, err),
				json_schema : { type : Str, properties : props, required : List(Str) },
			},
		)
	object = |fields, parse| Field.new({
		parse,
		json_schema: { type: "object", properties: fields.properties, required: fields.required },
	})

	Null :: {}.{
		encoder_for : encoding -> (Null, state -> Try(state, err))
			where [encoding.encode_null : state -> Try(state, err)]
		encoder_for = |_encoding| {
			Encoding : encoding
			|_, state| Encoding.encode_null(state)
		}

		parser_for : encoding -> (state -> Try({ value : Null, rest : state }, [InvalidJson(Str)]))
			where [encoding.parse_null : encoding, state -> Try(state, [InvalidJson(Str)])]
		parser_for = |encoding| |state| Ok({ value: Null.{}, rest: encoding.parse_null(state)? })
	}

}

expect {
	read : { email : Str, news : Str } -> Try({ email : Str, news : Bool }, List((Str, Str)))
	read = Schema.record({ email: Schema.email, news: Schema.checkbox }).validate
	read({ email: " ann@example.com ", news: "on" }) == Ok({ email: "ann@example.com", news: True })
		and read({ email: "ann@example.com", news: "" }) == Ok({ email: "ann@example.com", news: False })
		and read({ email: "ann", news: "2" }) == Err([("email", "Enter an email address."), ("news", "Expected a checkbox value")])
}

expect {
	field = Schema.text({ trim: False, min_bytes: 0, max_bytes: 2 })
	parse = |v| field.parse(v)
	parse("") == Ok("") and parse("  ") == Ok("  ") and parse("é") == Ok("é") and parse("é ").is_err()
}

expect {
	field = Schema.text({ trim: True, min_bytes: 2, max_bytes: 2 })
	parse = |v| field.parse(v)
	parse(" é ") == Ok("é") and parse(" a ").is_err() and parse("   ").is_err()
}

bounded = |kind, bounds| {
	if bounds.min > bounds.max {
		crash "Schema bounds require min <= max"
	}
	{
		parse: |value| if value >= bounds.min and value <= bounds.max {
			Ok(value)
		} else {
			Err("Expected a value between ${bounds.min.to_str()} and ${bounds.max.to_str()}.")
		},
		json_schema: { type: kind, minimum: bounds.min, maximum: bounds.max },
	}
}

expect {
	field = Schema.array(Schema.integer({ min: -1, max: 2 }))
	parse = |v| field.parse(v)
	parse([-1, 2]) == Ok([-1, 2]) and parse([0, 3]).is_err() and field.json_schema().items.minimum == -1
}

expect {
	field = Schema.number({ min: -1.5, max: 2.25 })
	parse = |v| field.parse(v)
	parse(2.25) == Ok(2.25) and parse(-1.75).is_err()
}

expect {
	field = Schema.boolean
	parse = |v| field.parse(v)
	parse(False) == Ok(False) and field.json_schema().type == "boolean"
}

expect {
	valid : Try(Schema.Null, _)
	valid = Json.parse("null")
	invalid : Try(Schema.Null, _)
	invalid = Json.parse("{}")
	valid.map_ok(|v| Json.to_str(v)) == Ok("null") and invalid.is_err()
}

expect {
	item = Schema.number({ min: 0, max: 10 })
	values = Schema.array(item)
	parse_values = |v| values.parse(v)
	field = Schema.object(
		{ required: ["active", "values", "empty"], properties: { active: Schema.boolean.json_schema(), values: values.json_schema(), empty: Schema.null.json_schema() } },
		|raw| Ok({ active: raw.active, values: parse_values(raw.values)?, empty: raw.empty }),
	)
	Raw : { active : Bool, values : List(F64), empty : Schema.Null }
	raw : Try(Raw, _)
	raw = Json.parse("{\"active\":false,\"values\":[1.5],\"empty\":null}")
	parse = |v| field.parse(v)
	match raw {
		Ok(input) => match parse(input) {
			Ok(result) => result.values == [1.5] and field.json_schema().properties.values.items.type == "number"
			Err(_) => False
		}
		Err(_) => False
	}
}

scalar = |definition, sample, from_text, wrap| {
	validate = definition.parse
	rule = UrlField.new(JsonSchema.of(definition.json_schema), wrap(sample), |raw| Ok(wrap(validate(from_text(raw)?)?)))
	Field.new({ parse: validate, json_schema: definition.json_schema, url: rule, wrap })
}

expect {
	count = Schema.count({ min: 1, max: 2 })
	count.parse(1.U64) == Ok(1) and count.parse(0).is_err() and count.json_schema().maximum == 2
}
