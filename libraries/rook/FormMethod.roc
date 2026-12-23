## The `method` of a form: `get`, `post` or `dialog`. Browsers send any other method as
## a GET, so `Attr.method("delete")` does not compile. For other methods, use
## `Middleware.method_override` or htmx.
FormMethod :: Str.{

	from_quote : Str -> Try(FormMethod, [BadQuotedBytes(Str)])
	from_quote = |text| {
		lower = to_lower(text)
		if lower == "get" or lower == "post" or lower == "dialog" {
			Ok(FormMethod.(lower))
		} else {
			Err(BadQuotedBytes("a form method is get, post or dialog; browsers send any other method as GET"))
		}
	}

	to_str : FormMethod -> Str
	to_str = |FormMethod.(text)| text
}

to_lower : Str -> Str
to_lower = |text| Str.from_utf8_lossy(text.to_utf8().map(|byte| if (byte >= 'A' and byte <= 'Z') byte + 32 else byte))

expect FormMethod.from_quote("POST").map_ok(|method| method.to_str()) == Ok("post")
expect FormMethod.from_quote("get").is_ok() and FormMethod.from_quote("Dialog").is_ok()
expect FormMethod.from_quote("delete").is_err()
expect FormMethod.from_quote("put").is_err()
expect FormMethod.from_quote("").is_err()
expect FormMethod.from_quote("post ").is_err()
