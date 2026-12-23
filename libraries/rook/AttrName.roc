## The name of an ordinary HTML attribute. Literals are checked at compile time; use
## `parse` for run-time text.
##
## A name is refused if it could break out of the tag, or if its value is code the
## browser runs (`on*`, `srcdoc`, `hx-on*`, `hx-trigger`, `hx-vars` and Alpine
## directives, with or without `data-`). Escaping does not make user text safe there;
## use `Attr.script`, `Htmx.on` or `Htmx.trigger`.
AttrName :: Str.{

	from_quote : Str -> Try(AttrName, [BadQuotedBytes(Str)])
	from_quote = |text| parse(text).map_err(|InvalidAttrName(reason)| BadQuotedBytes(reason))

	parse : Str -> Try(AttrName, [InvalidAttrName(Str)])
	parse = |text|
		match problem(text) {
			Ok({}) => Ok(AttrName.(text))
			Err(reason) => Err(InvalidAttrName(reason))
		}

	to_str : AttrName -> Str
	to_str = |AttrName.(text)| text

	## Whether a name cannot end the attribute or the tag. It does not check for code.
	is_well_formed : Str -> Bool
	is_well_formed = |text| !text.is_empty() and text.to_utf8().all(is_name_byte)
}

problem : Str -> Try({}, Str)
problem = |text|
	if !AttrName.is_well_formed(text) {
		Err(
			"an attribute name is ASCII, not empty, with no space, control character or any of \" ' < > / = `",
		)
	} else if runs_script(text) {
		Err(
			"the value of ${text} is code; use Attr.script, Htmx.on or Htmx.trigger with a string literal",
		)
	} else {
		Ok({})
	}

is_name_byte : U8 -> Bool
is_name_byte = |byte|
	byte > 0x20
		and byte < 0x7F
		and byte != '"'
		and byte != '\''
		and byte != '<'
		and byte != '>'
		and byte != '/'
		and byte != '='
		and byte != '`'

runs_script : Str -> Bool
runs_script = |text| {
	lower = text.with_ascii_lowercased()
	htmx = if (lower.starts_with("data-hx-")) lower.drop_prefix("data-") else lower
	lower.starts_with("on")
		or lower == "srcdoc"
		or lower.starts_with("x-")
		or lower.starts_with("@")
		or lower.starts_with(":")
		or htmx.starts_with("hx-on")
		or htmx == "hx-trigger"
		or htmx == "hx-vars"
}

expect AttrName.parse("lang").map_ok(|name| name.to_str()) == Ok("lang")
expect AttrName.from_quote("aria-label").is_ok()
expect AttrName.parse("data-user-id").is_ok()
expect AttrName.parse("hx-get").is_ok() and AttrName.parse("hx-vals").is_ok()
expect AttrName.parse("xlink:href").is_ok()
expect AttrName.parse("http-equiv").is_ok() and AttrName.parse("viewBox").is_ok()

expect AttrName.parse("").is_err()
expect AttrName.parse("a b").is_err()
expect AttrName.parse("x\"onclick").is_err()
expect AttrName.parse("x'y").is_err()
expect AttrName.parse("x>").is_err()
expect AttrName.parse("x<").is_err()
expect AttrName.parse("a/b").is_err()
expect AttrName.parse("a=b").is_err()
expect AttrName.parse("a`b").is_err()
expect AttrName.parse("a\tb").is_err()
expect AttrName.parse("a\nb").is_err()
expect AttrName.parse("é").is_err()

expect AttrName.parse("onclick").is_err()
expect AttrName.from_quote("OnLoad").is_err()
expect AttrName.parse("srcdoc").is_err()
expect AttrName.parse("hx-on:click").is_err()
expect AttrName.parse("hx-on::after-request").is_err()
expect AttrName.parse("hx-on-click").is_err()
expect AttrName.parse("data-hx-on:click").is_err()
expect AttrName.parse("hx-trigger").is_err()
expect AttrName.parse("data-hx-trigger").is_err()
expect AttrName.parse("hx-vars").is_err()
expect AttrName.parse("x-data").is_err()
expect AttrName.parse("@click").is_err()
expect AttrName.parse(":class").is_err()
