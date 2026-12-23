import CaptureName
import RoutePath

## A route literal with optional named segments, such as `/books/:id/pages/:page`.
RoutePattern :: [Literal(RoutePath), Template(Str, List(Str))].{

	from_quote = |text| parse(text).map_err(|reason| BadQuotedBytes(reason))

	## Gives the reason when a segment is invalid or a capture name repeats.
	parse : Str -> Try(RoutePattern, Str)
	parse = |text| {
		if !text.contains(":") {
			path = RoutePath.parse(text) ? |InvalidRoutePath(reason)| reason
			return Ok(from_path(path))
		}
		if !text.starts_with("/") {
			return Err("A route path starts with /")
		}
		var $names = []
		for part in text.drop_prefix("/").split_on("/") {
			if part.starts_with(":") {
				name = part.drop_prefix(":")
				_ = CaptureName.parse(name) ? |InvalidCaptureName(reason)| reason
				if $names.contains(name) {
					return Err("Duplicate route capture: ${name}")
				}
				$names = $names.append(name)
			} else {
				if part.is_empty() {
					return Err("Empty route segment")
				}
				_ = RoutePath.parse("/${part}") ? |InvalidRoutePath(reason)| reason
			}
		}
		Ok(RoutePattern.Template(text, $names))
	}

	from_path : RoutePath -> RoutePattern
	from_path = |path| RoutePattern.Literal(path)

	to_str : RoutePattern -> Str
	to_str = |pattern| match pattern {
		Literal(path) => path.to_str()
		Template(text, _) => text
	}

	captures : RoutePattern -> List(Str)
	captures = |pattern| match pattern {
		Literal(_) => []
		Template(_, names) => names
	}

	## The path of a pattern with no captures; a template crashes. `Route` binds
	## captures with `params` before asking.
	literal : RoutePattern -> RoutePath
	literal = |pattern| match pattern {
		Literal(path) => path
		Template(_, _) => crash "Bind route captures with .params before use"
	}

	under : RoutePattern, RoutePath -> RoutePattern
	under = |pattern, prefix| match pattern {
		Literal(path) => from_path(prefix.join(path))
		Template(text, names) => {
			joined = prefix.to_str().drop_suffix("/").concat(text)
			RoutePattern.Template(joined, names)
		}
	}
}

expect RoutePattern.parse("/a/:page/:id").map_ok(RoutePattern.captures) == Ok(["page", "id"])

expect
	["/:a/:a", "/:a//x", "/:id/", "/:id/..", "/:", "/a:b", "/:bad-name"]
		.all(|s| RoutePattern.parse(s).is_err())
