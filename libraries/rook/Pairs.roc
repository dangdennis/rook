## Lookups in an ordered list of named values, such as headers, query
## parameters or form fields, where a name can repeat.
Pairs :: [].{

	first : List((Str, a)), Str -> Try(a, [Missing])
	first = |pairs, name| {
		(_, value) = pairs.find_first(|(key, _)| key == name) ? |_| Missing
		Ok(value)
	}

	last : List((Str, a)), Str -> Try(a, [Missing])
	last = |pairs, name| {
		(_, value) = pairs.find_last(|(key, _)| key == name) ? |_| Missing
		Ok(value)
	}

	all : List((Str, a)), Str -> List(a)
	all = |pairs, name| pairs.keep_if(|(key, _)| key == name).map(|(_, value)| value)
}

expect Pairs.first([("a", 1), ("b", 2), ("a", 3)], "a") == Ok(1)
expect Pairs.last([("a", 1), ("b", 2), ("a", 3)], "a") == Ok(3)
expect Pairs.all([("a", 1), ("b", 2), ("a", 3)], "a") == [1, 3]
expect Pairs.first([("a", 1)], "A") == Err(Missing) and Pairs.all([], "a") == []
