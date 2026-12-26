import rook.Instant
import rook.JsonValue
import Stripe

## Readers of response fields that the generated resource modules share.
## Each reader takes a JSON value and gives the value or a short
## description of what was wrong, which the field readers prefix with the
## field's name. A resource's `read` turns it into `InvalidResponse`. The
## package does not expose this module.
Read :: [].{

	## The value of a field that must be there and not `null`.
	required : JsonValue, Str, (JsonValue -> Try(a, Str)) -> Try(a, Str)
	required = |object, name, reader|
		match object.get(name) {
			Ok(Null) => Err("${name} is null")
			Ok(value) => reader(value).map_err(|problem| "${name}: ${problem}")
			Err(Missing) => Err("${name} is missing")
		}

	## The value of a field that can be missing or `null`, both `None`.
	optional : JsonValue, Str, (JsonValue -> Try(a, Str)) -> Try([None, Some(a)], Str)
	optional = |object, name, reader|
		match object.get(name) {
			Ok(Null) => Ok(None)
			Ok(value) =>
				match reader(value) {
					Ok(read) => Ok(Some(read))
					Err(problem) => Err("${name}: ${problem}")
				}
			Err(Missing) => Ok(None)
		}

	str : JsonValue -> Try(Str, Str)
	str = |value|
		match value {
			String(text) => Ok(text)
			_ => Err("not a string")
		}

	i64 : JsonValue -> Try(I64, Str)
	i64 = |value| value.as_i64().map_err(|_| "not a whole number")

	f64 : JsonValue -> Try(F64, Str)
	f64 = |value|
		match value {
			Number(text) => F64.from_str(text).map_err(|_| "not a number")
			_ => Err("not a number")
		}

	bool : JsonValue -> Try(Bool, Str)
	bool = |value| value.as_bool().map_err(|_| "not true or false")

	## A Unix time in seconds.
	instant : JsonValue -> Try(Instant, Str)
	instant = |value| {
		seconds = i64(value)?
		Ok(Instant.from_unix_seconds(seconds))
	}

	currency : JsonValue -> Try(Stripe.Currency, Str)
	currency = |value| {
		text = str(value)?
		Stripe.Currency.parse(text).map_err(|_| "not a currency code")
	}

	id : JsonValue -> Try(Stripe.Id(kind), Str)
	id = |value| {
		text = str(value)?
		Stripe.Id.parse(text).map_err(|_| "not an id")
	}

	## An id, or the object when the request expanded the field.
	expandable : JsonValue -> Try(Stripe.Expandable(kind), Str)
	expandable = |value|
		match value {
			String(_) => {
				read = id(value)?
				Ok(Id(read))
			}
			Object(_) => Ok(Expanded(value))
			_ => Err("neither an id nor an object")
		}

	## Any JSON, for a field this package does not model.
	json : JsonValue -> Try(JsonValue, Str)
	json = |value| Ok(value)

	## Text values by key, such as `metadata`.
	pairs : JsonValue -> Try(List((Str, Str)), Str)
	pairs = |value|
		match value {
			Object(fields) => {
				var $out = []
				for (key, field) in fields {
					text = str(field) ? |_| "${key} is not a string"
					$out = $out.append((key, text))
				}
				Ok($out)
			}
			_ => Err("not an object")
		}

	## A list whose every item `reader` reads.
	list : (JsonValue -> Try(a, Str)) -> (JsonValue -> Try(List(a), Str))
	list = |reader| |value| {
		items = value.as_list() ? |_| "not a list"
		var $out = []
		for item in items {
			$out = $out.append(reader(item)?)
		}
		Ok($out)
	}

	## A list object (`{"data": [...], "has_more": ...}`) read into a
	## page, with `next` after the last item's id while Stripe has more.
	page : JsonValue, (JsonValue -> Try(item, Str)), (item -> Stripe.Id(kind)) -> Try(Stripe.Page(item, kind), Str)
	page = |doc, reader, id_of| {
		data = required(doc, "data", |value| value.as_list().map_err(|_| "not a list"))?
		more = required(doc, "has_more", bool)?
		var $items = []
		for item in data {
			$items = $items.append(reader(item) ? |problem| "data: ${problem}")
		}
		next = match (more, $items.last()) {
			(True, Ok(last)) => After(id_of(last))
			_ => Done
		}
		Ok({ items: $items, next })
	}
}
