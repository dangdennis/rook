import rook.Instant
import Stripe

## Stripe's form encoding, shared by the generated resource modules: a
## nested value becomes keys with brackets, so `metadata` becomes
## `metadata[plan]=pro` and the second line item's price becomes
## `line_items[1][price]=price_123`. Each encoder takes the key to write
## under and gives the pairs; `Stripe.to_http_request` escapes them. The
## package does not expose this module.
Form :: [].{

	text : Str, Str -> List((Str, Str))
	text = |key, value| [(key, value)]

	i64 : Str, I64 -> List((Str, Str))
	i64 = |key, value| [(key, value.to_str())]

	f64 : Str, F64 -> List((Str, Str))
	f64 = |key, value| [(key, value.to_str())]

	bool : Str, Bool -> List((Str, Str))
	bool = |key, value| [(key, if (value) "true" else "false")]

	## A Unix time in seconds.
	instant : Str, Instant -> List((Str, Str))
	instant = |key, value| [(key, value.to_unix_seconds().to_str())]

	limit : Str, Stripe.Limit -> List((Str, Str))
	limit = |key, value| [(key, value.to_u64().to_str())]

	id : Str, Stripe.Id(kind) -> List((Str, Str))
	id = |key, value| [(key, value.to_str())]

	currency : Str, Stripe.Currency -> List((Str, Str))
	currency = |key, value| [(key, value.to_str())]

	## Text values by key, such as `metadata`.
	pairs : Str, List((Str, Str)) -> List((Str, Str))
	pairs = |key, values| values.map(|(name, value)| ("${key}[${name}]", value))

	## Every item under its index: `key[0]`, `key[1]` and so on.
	list : (Str, a -> List((Str, Str))) -> (Str, List(a) -> List((Str, Str)))
	list = |encode| |key, items| {
		var $out = []
		var $index = 0.U64
		for item in items {
			$out = $out.concat(encode("${key}[${$index.to_str()}]", item))
			$index = $index + 1
		}
		$out
	}

	## A field of a nested object: `key[name]`.
	field : Str, Str -> Str
	field = |key, name| if (key.is_empty()) name else "${key}[${name}]"

	## Nothing for `None`.
	optional : Str, [None, Some(a)], (Str, a -> List((Str, Str))) -> List((Str, Str))
	optional = |key, value, encode|
		match value {
			None => []
			Some(given) => encode(key, given)
		}

	## Nothing for `Keep` and the value for `Set`.
	set : Str, [Keep, Set(a)], (Str, a -> List((Str, Str))) -> List((Str, Str))
	set = |key, value, encode|
		match value {
			Keep => []
			Set(new) => encode(key, new)
		}

	## Where a list starts, as `starting_after`.
	start : Stripe.Start(kind) -> List((Str, Str))
	start = |value|
		match value {
			FirstPage => []
			After(last) => [("starting_after", last.to_str())]
		}

	## Nothing for `Keep`, the value for `Set`, and an empty value for
	## `Clear`, which is how Stripe erases a field.
	change : Str, [Keep, Set(a), Clear], (Str, a -> List((Str, Str))) -> List((Str, Str))
	change = |key, value, encode|
		match value {
			Keep => []
			Set(given) => encode(key, given)
			Clear => [(key, "")]
		}
}

## Tests

expect Form.list(Form.pairs)("line_items", [[("price", "price_1")], [("price", "price_2")]]) == [("line_items[0][price]", "price_1"), ("line_items[1][price]", "price_2")]

expect Form.field("", "email") == "email" and Form.field("shipping", "name") == "shipping[name]"

expect Form.change("name", Clear, Form.text) == [("name", "")]

expect Form.change("name", Keep, Form.text) == [] and Form.set("name", Keep, Form.text) == []

expect Form.optional("active", Some(Bool.False), Form.bool) == [("active", "false")]
