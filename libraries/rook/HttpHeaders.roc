import http.Header

## Header lists as `Req` and `Res` keep them. Names compare without case.
HttpHeaders :: [].{

	first : List(Header), Str -> Try(Str, [Missing])
	first = |fields, name|
		match fields.find_first(|h| h.name.caseless_ascii_equals(name)) {
			Ok(header) => Ok(header.value)
			Err(_) => Err(Missing)
		}

	all : List(Header), Str -> List(Str)
	all = |fields, name| fields.keep_if(|h| h.name.caseless_ascii_equals(name)).map(|h| h.value)

	remove : List(Header), Str -> List(Header)
	remove = |fields, name| fields.drop_if(|h| h.name.caseless_ascii_equals(name))

	replace : List(Header), Str, Str -> List(Header)
	replace = |fields, name, value| remove(fields, name).append({ name, value })

	## The credentials of the one `Authorization` header. Two headers are `Malformed`;
	## another scheme is `Missing`.
	authorization : List(Header) -> Try([Basic(Str), Bearer(Str)], [Missing, Malformed])
	authorization = |fields| {
		line = match all(fields, "Authorization") {
			[one] => one
			[] => return Err(Missing)
			_ => return Err(Malformed)
		}
		{ before, after } = line.trim().split_first(" ") ? |_| Missing
		if before.caseless_ascii_equals("Basic") {
			Ok(Basic(after.trim()))
		} else if before.caseless_ascii_equals("Bearer") and line.trim_start() == line {
			Ok(Bearer(after.trim()))
		} else {
			Err(Missing)
		}
	}

	## A header value up to its first `;`, trimmed.
	before_params : Str -> Str
	before_params = |value| match value.split_first(";") {
		Ok({ before, .. }) => before.trim()
		Err(_) => value.trim()
	}

	## Whether text is an HTTP token (RFC 9110, section 5.6.2).
	is_token : Str -> Bool
	is_token = |text| !text.is_empty() and text.to_utf8().all(is_tchar)

	is_tchar : U8 -> Bool
	is_tchar = |byte|
		(byte >= 'a' and byte <= 'z')
			or (byte >= 'A' and byte <= 'Z')
			or (byte >= '0' and byte <= '9')
			or List.contains("!#$%&'*+-.^_`|~".to_utf8(), byte)
}

expect {
	fields = [{ name: "X-A", value: "1" }, { name: "X-B", value: "2" }, { name: "x-a", value: "3" }]
	HttpHeaders.first(fields, "x-A") == Ok("1")
		and HttpHeaders.all(fields, "x-A") == ["1", "3"]
		and HttpHeaders.replace(fields, "x-A", "4") == [{ name: "X-B", value: "2" }, { name: "x-A", value: "4" }]
		and HttpHeaders.first(HttpHeaders.remove(fields, "x-a"), "X-A") == Err(Missing)
}

expect HttpHeaders.authorization([]) == Err(Missing)

expect HttpHeaders.authorization([
	{ name: "Authorization", value: "Basic local-test" },
	{ name: "authorization", value: "Basic different-test" },
]) == Err(Malformed)
