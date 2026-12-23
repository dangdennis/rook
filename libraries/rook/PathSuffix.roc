import RoutePath

## A literal path to add after a capture: `.path("/edit")`. It follows the rules of
## `RoutePath`, and cannot be `/`.
PathSuffix :: RoutePath.{
	from_quote : Str -> Try(PathSuffix, [BadQuotedBytes(Str)])
	from_quote = |text| parse(text).map_err(|InvalidRoutePath(reason)| BadQuotedBytes(reason))

	parse : Str -> Try(PathSuffix, [InvalidRoutePath(Str)])
	parse = |text| {
		path = RoutePath.parse(text)?
		if text == "/" {
			Err(InvalidRoutePath("a path suffix is not /, because / adds nothing"))
		} else {
			Ok(PathSuffix.(path))
		}
	}

	to_str : PathSuffix -> Str
	to_str = |PathSuffix.(path)| path.to_str()

	to_path : PathSuffix -> RoutePath
	to_path = |PathSuffix.(path)| path

	is_eq : PathSuffix, PathSuffix -> Bool
	is_eq = |PathSuffix.(a), PathSuffix.(b)| a.to_str() == b.to_str()

	to_inspect : PathSuffix -> Str
	to_inspect = |suffix| Str.inspect(suffix.to_str())
}

expect PathSuffix.parse("/edit/v2").map_ok(PathSuffix.to_str) == Ok("/edit/v2")
expect ["/", "", "edit", "/edit/", "/:id", "/.."].all(|text| PathSuffix.parse(text).is_err())
