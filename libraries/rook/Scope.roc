## An OAuth scope such as `books:read`: one permission that a person can grant to an
## agent. Literals are checked at compile time; use `parse` for run-time text.
Scope :: Str.{
	from_quote : Str -> Try(Scope, [BadQuotedBytes(Str)])
	from_quote = |text| parse(text).map_err(|InvalidScope| BadQuotedBytes("a scope is visible ASCII without spaces, \" or \\, such as books:read"))

	parse : Str -> Try(Scope, [InvalidScope])
	parse = |text|
		if !text.is_empty() and text.to_utf8().all(is_scope_byte) {
			Ok(Scope.(text))
		} else {
			Err(InvalidScope)
		}

	## Read a space-separated list, as `scope` parameters carry it, without repeats.
	## Text that is not a scope is skipped, so it never grants anything.
	parse_list : Str -> List(Scope)
	parse_list = |text| text.split_on(" ").fold(
		[],
		|scopes, item| match parse(item) {
			Ok(scope) if !scopes.contains(scope) => scopes.append(scope)
			_ => scopes
		},
	)

	join : List(Scope) -> Str
	join = |scopes| Str.join_with(scopes.map(to_str), " ")

	to_str : Scope -> Str
	to_str = |Scope.(text)| text

	is_eq : Scope, Scope -> Bool
	is_eq = |Scope.(a), Scope.(b)| a == b

	to_inspect : Scope -> Str
	to_inspect = |Scope.(text)| Str.inspect(text)
}

## RFC 6749, section 3.3.
is_scope_byte : U8 -> Bool
is_scope_byte = |byte| byte > ' ' and byte < 0x7F and byte != '"' and byte != '\\'

expect Scope.parse("books:read").map_ok(Scope.to_str) == Ok("books:read")
expect ["", "a b", "a\"b", "a\\b", "é", "a\n"].all(|text| Scope.parse(text) == Err(InvalidScope))
expect Scope.join(Scope.parse_list("books:read  é books:write books:read")) == "books:read books:write"
expect Scope.parse_list("").is_empty()
