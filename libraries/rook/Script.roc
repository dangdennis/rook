## Code that the browser runs, such as an `onclick` value. Only a string literal without
## interpolation makes one, so user text cannot get into the code:
##
## ```roc
## Htmx.on("htmx:after-request", "this.reset()")  # compiles
## Htmx.on("click", "pick('${name}')")            # does not compile
## ```
##
## Escaping cannot make user text safe here, because the browser decodes entities before
## it runs the code. To give data to a script, use `Attr.data` or `Html.json_script`.
Script :: Str.{

	from_quote : Str -> Try(Script, [BadQuotedBytes(Str)])
	from_quote = |code| Ok(Script.(code))

	to_str : Script -> Str
	to_str = |Script.(code)| code
}

expect {
	code : Script
	code = "this.reset()"
	code.to_str() == "this.reset()"
}
