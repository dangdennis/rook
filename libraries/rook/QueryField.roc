import JsonSchema
import UrlField

## An optional query parameter and its fallback.
QueryField :: { rule : UrlField, fallback : UrlField.Value }.{

	## The fallback must be of the kind that the rule produces.
	new : UrlField, UrlField.Value -> QueryField
	new = |rule, default| QueryField.{ rule, fallback: default }

	schema : QueryField -> JsonSchema
	schema = |field| {
		rule = field.rule.schema()
		match field.fallback {
			Text(text) => rule.with_default(text)
			Count(count) => rule.with_default(count)
			Integer(integer) => rule.with_default(integer)
			Boolean(flag) => rule.with_default(flag)
			Number(number) => rule.with_default(number)
		}
	}

	## Decode a supplied parameter. The fallback is for absence, not for a value the
	## rule rejects.
	decode : QueryField, Str -> Try(UrlField.Value, Str)
	decode = |field, text| field.rule.decode(text)

	fallback : QueryField -> UrlField.Value
	fallback = |field| field.fallback

	encoder_for : encoding -> (QueryField, state -> Try(state, err))
		where [encoding.encode_query_field : QueryField, state -> Try(state, err)]
	encoder_for = |_| {
		Encoding : encoding
		|field, state| Encoding.encode_query_field(field, state)
	}
}

on_off : UrlField
on_off = UrlField.new(
	JsonSchema.of({ type: "boolean" }),
	Boolean(True),
	|text| if text == "on" {
		Ok(Boolean(True))
	} else {
		Err("Expected on")
	},
)

expect {
	field = QueryField.new(on_off, Boolean(False))
	decoded =
		match field.decode("on") {
			Ok(Boolean(value)) => value
			_ => False
		}
	default =
		match field.fallback() {
			Boolean(value) => !value
			_ => False
		}
	decoded and default and field.schema().to_str() == "{\"type\":\"boolean\",\"default\":false}"
}

expect
	match QueryField.new(on_off, Boolean(False)).decode("maybe") {
		Err(message) => message == "Expected on"
		Ok(_) => False
	}
