import QueryField
import UrlField

## A field of `Schema`: its parser, its JSON Schema and how it is written in a URL.
Field(definition) :: { data : definition }.{

	new = |data| Field.{ data }

	## A query field that takes `supplied` when the query leaves it out.
	default :
		Field({ parse : a -> Try(a, Str), wrap : a -> UrlField.Value, url : UrlField, .. }), a -> QueryField
	default = |field, supplied| {
		validate = field.data.parse
		wrap = field.data.wrap
		# Runs when routes are defined, so a bad default stops the app at startup.
		value = wrap(validate(supplied) ?? (crash "Query default violates its schema"))
		QueryField.new(field.data.url, value)
	}

	parse : Field({ parse : a -> result, .. }), a -> result
	parse = |field, value| {
		read = field.data.parse
		read(value)
	}

	json_schema : Field({ json_schema : meta, .. }) -> meta
	json_schema = |field| field.data.json_schema

	encoder_for : enc -> (Field({ url : UrlField, .. }), state -> Try(state, err))
		where [enc.encode_rule : UrlField, state -> Try(state, err)]
	encoder_for = |_| {
		Encoding : enc
		|field, state| Encoding.encode_rule(field.data.url, state)
	}
}
