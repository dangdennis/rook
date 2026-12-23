import Decimal
import Pairs

## Checks on typed values, for a `Body.Schema` validator or a decoded JSON body.
##
## Each check returns the value or a message that reads after the field name. `field`
## attaches the name and `all` collects every failure, so a JSON handler gives the same
## 422 as a form:
##
## ```roc
## create_user! = |req, ctx| {
##     input : { name : Str, email : Str, age : I64 }
##     input = req.json()?                     # malformed JSON -> 400
##     Validate.all(
##         [
##             Validate.field("name", Validate.max_length(input.name, 80)),
##             Validate.field("email", Validate.email(input.email)),
##             Validate.field("age", Validate.min(input.age, { at_least: 13 })),
##         ],
##     )?                                      # Err(Invalid(errors)) -> 422
##     Users.create!(ctx.db, input)
## }
## ```
Validate :: [].{

	required : a -> Try(a, Str) where [a.is_empty : a -> Bool]
	required = |value| if (value.is_empty()) Err("is required") else Ok(value)

	## At least this many Unicode scalar values.
	min_length : Str, U64 -> Try(Str, Str)
	min_length = |value, limit|
		if char_count(value) < limit {
			Err("must be at least ${characters(limit)}")
		} else {
			Ok(value)
		}

	## At most this many Unicode scalar values.
	max_length : Str, U64 -> Try(Str, Str)
	max_length = |value, limit|
		if char_count(value) > limit {
			Err("must be at most ${characters(limit)}")
		} else {
			Ok(value)
		}

	## `Validate.min(12, { at_least: 13 })` gives `"must be at least 13"`.
	min : a, { at_least : a } -> Try(a, Str)
		where [a.order_relative_to : a, a -> [Before, Same, After], a.to_str : a -> Str]
	min = |value, { at_least }|
		match value.order_relative_to(at_least) {
			Before => Err("must be at least ${show_number(at_least.to_str())}")
			_ => Ok(value)
		}

	## `Validate.max(121, { at_most: 120 })` gives `"must be at most 120"`.
	max : a, { at_most : a } -> Try(a, Str)
		where [a.order_relative_to : a, a -> [Before, Same, After], a.to_str : a -> Str]
	max = |value, { at_most }|
		match value.order_relative_to(at_most) {
			After => Err("must be at most ${show_number(at_most.to_str())}")
			_ => Ok(value)
		}

	one_of : a, List(a) -> Try(a, Str) where [a.is_eq : a, a -> Bool, a.to_str : a -> Str]
	one_of = |value, allowed|
		if allowed.contains(value) {
			Ok(value)
		} else {
			Err("must be one of ${allowed.map(|item| item.to_str()) |> Str.join_with(", ")}")
		}

	## Check address syntax and the 254-byte limit. Verify ownership separately.
	email : Str -> Try(Str, Str)
	email = |value| if (is_email(value)) Ok(value) else Err("must be an email address")

	url : Str -> Try(Str, Str)
	url = |value|
		if (is_http_url(value)) Ok(value) else Err("must be a URL starting with http:// or https://")

	## A `YYYY-MM-DD` date, including leap days.
	date : Str -> Try(Str, Str)
	date = |value| if (is_date(value)) Ok(value) else Err("must be a date written YYYY-MM-DD")

	## Attach a name to a failure. Success gives an empty list.
	field : Str, Try(_a, Str) -> List((Str, Str))
	field = |name, result|
		match result {
			Ok(_) => []
			Err(message) => [(name, message)]
		}

	## Collect all field errors into `Invalid` or return `Ok({})`.
	all : List(List((Str, Str))) -> Try({}, [Invalid(List((Str, Str)))])
	all = |results| {
		errors = results.join()
		if (errors.is_empty()) Ok({}) else Err(Invalid(errors))
	}

	## The messages of one field, to show beside its input.
	errors_for : List((Str, Str)), Str -> List(Str)
	errors_for = |errors, name| Pairs.all(errors, name)

	char_count : Str -> U64
	char_count = |value| value.to_utf8().count_if(|byte| byte.bitwise_and(0xC0) != 0x80)
}

characters : U64 -> Str
characters = |n| if (n == 1) "1 character" else "${n.to_str()} characters"

show_number : Str -> Str
show_number = |printed| printed.drop_suffix(".0")

is_email : Str -> Bool
is_email = |value| {
	bytes = value.to_utf8()
	if bytes.len() > 254 or bytes.any(is_forbidden_in_email) {
		False
	} else {
		match value.split_last("@") {
			Ok({ before: local, after: domain }) => is_email_local(local) and is_domain(domain)
			Err(_) => False
		}
	}
}

is_forbidden_in_email : U8 -> Bool
is_forbidden_in_email = |byte|
	byte <= ' ' or byte == 0x7F or List.contains("\"(),:;<>[]\\".to_utf8(), byte)

is_email_local : Str -> Bool
is_email_local = |local| {
	bytes = local.to_utf8()
	!bytes.is_empty()
		and bytes.len() <= 64
		and !bytes.contains('@')
		and !local.starts_with(".")
		and !local.ends_with(".")
		and !local.contains("..")
}

is_domain : Str -> Bool
is_domain = |domain| {
	labels = domain.split_on(".")
	domain.count_utf8_bytes() <= 253 and labels.len() >= 2 and labels.all(is_host_label)
}

is_host_label : Str -> Bool
is_host_label = |label| {
	bytes = label.to_utf8()
	!bytes.is_empty()
		and bytes.len() <= 63
		and !label.starts_with("-")
		and !label.ends_with("-")
		and bytes.all(|byte| is_alphanumeric(byte) or byte == '-' or byte >= 0x80)
}

is_alphanumeric : U8 -> Bool
is_alphanumeric = |byte|
	(byte >= 'a' and byte <= 'z') or (byte >= 'A' and byte <= 'Z') or is_digit(byte)

is_digit : U8 -> Bool
is_digit = |byte| byte >= '0' and byte <= '9'

is_http_url : Str -> Bool
is_http_url = |value| {
	rest =
		match value.drop_prefix_caseless_ascii("https://") {
			Ok(after) => Ok(after)
			Err(_) => value.drop_prefix_caseless_ascii("http://")
		}
	match rest {
		Ok(after_scheme) =>
			if value.to_utf8().any(is_forbidden_in_url) {
				False
			} else {
				after_bytes = after_scheme.to_utf8()
				authority = Str.from_utf8_lossy(after_bytes.take_first(authority_len(after_bytes)))
				host_and_port =
					match authority.split_last("@") {
						Ok({ after, .. }) => after
						Err(_) => authority
					}
				is_host_and_port(host_and_port)
			}

		Err(_) => False
	}
}

is_forbidden_in_url : U8 -> Bool
is_forbidden_in_url = |byte|
	byte <= ' ' or byte == 0x7F or List.contains("\"<>\\^`{|}".to_utf8(), byte)

authority_len : List(U8) -> U64
authority_len = |bytes|
	match bytes.find_first_index(|byte| byte == '/' or byte == '?' or byte == '#') {
		Ok(index) => index
		Err(_) => bytes.len()
	}

is_host_and_port : Str -> Bool
is_host_and_port = |host_and_port|
	if host_and_port.starts_with("[") {
		match host_and_port.drop_prefix("[").split_first("]") {
			Ok({ before: address, after }) =>
				!address.is_empty()
					and address.to_utf8().all(is_address_byte)
					and (after.is_empty() or is_port_suffix(after))

			Err(_) => False
		}
	} else {
		(host, port_ok) =
			match host_and_port.split_last(":") {
				Ok({ before, after }) => (before, Decimal.port(after).is_ok())
				Err(_) => (host_and_port, Bool.True)
			}
		port_ok and host.split_on(".").all(is_host_label)
	}

is_port_suffix : Str -> Bool
is_port_suffix = |suffix|
	match suffix.split_first(":") {
		Ok({ before, after }) => before.is_empty() and Decimal.port(after).is_ok()
		Err(_) => False
	}

is_hex_digit : U8 -> Bool
is_hex_digit = |byte|
	is_digit(byte) or (byte >= 'a' and byte <= 'f') or (byte >= 'A' and byte <= 'F')

## A byte of a bracketed IPv6 address, which may end in IPv4 form.
is_address_byte : U8 -> Bool
is_address_byte = |byte| is_hex_digit(byte) or byte == ':' or byte == '.'

has_date_widths : Str, Str, Str -> Bool
has_date_widths = |year, month, day|
	year.count_utf8_bytes() == 4 and month.count_utf8_bytes() == 2 and day.count_utf8_bytes() == 2

is_date : Str -> Bool
is_date = |value|
	match value.split_on("-") {
		[year_text, month_text, day_text] if has_date_widths(year_text, month_text, day_text) =>
			match (Decimal.u64(year_text), Decimal.u64(month_text), Decimal.u64(day_text)) {
				(Ok(year), Ok(month), Ok(day)) =>
					year >= 1 and month >= 1 and month <= 12 and day >= 1 and day <= days_in_month(year, month)

				_ => False
			}

		_ => False
	}

days_in_month : U64, U64 -> U64
days_in_month = |year, month|
	if month == 2 {
		if ((year % 4 == 0 and year % 100 != 0) or year % 400 == 0) 29 else 28
	} else if month == 4 or month == 6 or month == 9 or month == 11 {
		30
	} else {
		31
	}

expect Validate.required("x") == Ok("x")
expect Validate.required("") == Err("is required")

expect {
	none : List(Str)
	none = []
	Validate.required(none) == Err("is required") and Validate.required(["a"]) == Ok(["a"])
}

expect Validate.min_length("abc", 3) == Ok("abc")
expect Validate.min_length("ab", 3) == Err("must be at least 3 characters")
expect Validate.min_length("", 1) == Err("must be at least 1 character")
expect Validate.max_length("abc", 3) == Ok("abc")
expect Validate.max_length("abcd", 3) == Err("must be at most 3 characters")
expect Validate.max_length("ab", 1) == Err("must be at most 1 character")
expect Validate.max_length("héllo", 5) == Ok("héllo")
expect Validate.max_length("日本", 2) == Ok("日本")
expect Validate.min_length("日本", 3) == Err("must be at least 3 characters")
expect Validate.char_count("👍👍") == 2
expect Validate.char_count("") == 0
expect Validate.char_count("a\u(301)") == 2

expect Validate.min(13.I64, { at_least: 13 }) == Ok(13)
expect Validate.min(12.I64, { at_least: 13 }) == Err("must be at least 13")
expect Validate.min(-5.I64, { at_least: -3 }) == Err("must be at least -3")
expect Validate.max(120.U64, { at_most: 120 }) == Ok(120)
expect Validate.max(121.U64, { at_most: 120 }) == Err("must be at most 120")
expect Validate.min(0.5.Dec, { at_least: 1.0 }) == Err("must be at least 1")
expect Validate.max(9.99.Dec, { at_most: 9.5 }) == Err("must be at most 9.5")
expect Validate.min(0.01.Dec, { at_least: 0.01 }) == Ok(0.01)
expect Validate.min(9.I64, { at_least: 13 }) == Err("must be at least 13")
expect Validate.min(13.I64, { at_least: 9 }) == Ok(13)

expect Validate.one_of("draft", ["draft", "published"]) == Ok("draft")
expect Validate.one_of("deleted", ["draft", "published"]) == Err("must be one of draft, published")
expect Validate.one_of(3.I64, [1, 2]) == Err("must be one of 1, 2")
expect Validate.one_of("v3", ["v1.0", "v2.0"]) == Err("must be one of v1.0, v2.0")

expect Validate.email("ann@example.com") == Ok("ann@example.com")
expect Validate.email("ann.lee+news@mail.example.co.uk") == Ok("ann.lee+news@mail.example.co.uk")
expect Validate.email("josé@exämple.de") == Ok("josé@exämple.de")
expect Validate.email("o'brien@example.ie") == Ok("o'brien@example.ie")

expect
	[
		"",
		"ann",
		"ann@",
		"@example.com",
		"ann@example",
		"ann@@example.com",
		"a@b@example.com",
		"ann lee@example.com",
		"ann@exam ple.com",
		".ann@example.com",
		"ann.@example.com",
		"an..n@example.com",
		"ann@example..com",
		"ann@.example.com",
		"ann@example.com.",
		"ann@-example.com",
		"ann@exa_mple.com",
		"<ann@example.com>",
		"ann@example.com\r\nBcc: victim@example.com",
		"\"ann\"@example.com",
		"ann@[127.0.0.1]",
	]
		.all(|bad| Validate.email(bad) == Err("must be an email address"))

expect Validate.email("${Str.repeat("a", 64)}@example.com").is_ok()
expect Validate.email("${Str.repeat("a", 65)}@example.com").is_err()
expect Validate.email("a@${Str.repeat("b", 63)}.com").is_ok()
expect Validate.email("a@${Str.repeat("b", 64)}.com").is_err()
expect Validate.email("a@${Str.repeat("abcdefghi.", 25)}com").is_err()

expect Validate.url("https://example.com") == Ok("https://example.com")

expect
	[
		"http://example.com/a/b?q=1#top",
		"HTTPS://Example.COM",
		"http://localhost:3000/",
		"http://localhost:65535/",
		"http://user:pw@example.com/",
		"http://[::1]:8080/x",
		"https://例え.jp/パス",
		"http://127.0.0.1",
		"https://example.com?",
	]
		.all(|good| Validate.url(good).is_ok())

expect
	[
		"",
		"example.com",
		"ftp://example.com",
		"javascript:alert(1)",
		"JavaScript://example.com/%0aalert(1)",
		"http://",
		"https:///path",
		"http://exa mple.com",
		"http://example.com/a b",
		"http://example.com/\"onmouseover=\"x",
		"http://example.com/<script>",
		"http://:80",
		"http://example.com:port",
		"http://example.com:123456",
		"http://example.com:65536",
		"http://example.com:0",
		"http://example.com:+80",
		"http://example.com:0x50",
		"http://example.com:8_0",
		"http://-example.com",
		"http://example..com",
		"http://[::1",
		"http://[]/",
		"http://[::1]x",
		" http://example.com",
		"http://example.com\n",
		"data:text/html,<b>x</b>",
	]
		.all(|bad| Validate.url(bad) == Err("must be a URL starting with http:// or https://"))

expect Validate.date("2024-02-29") == Ok("2024-02-29")
expect Validate.date("2000-02-29").is_ok()
expect Validate.date("1900-02-29").is_err()
expect Validate.date("2023-02-29").is_err()
expect Validate.date("2023-04-31").is_err()
expect Validate.date("2023-12-31").is_ok()
expect Validate.date("0001-01-01").is_ok()

expect
	["", "2023-1-01", "2023-13-01", "2023-00-10", "2023-01-00", "0000-01-01", "2023/01/01", "20230101", "2023-01-01T00:00", "２０２３-01-01", "+023-01-01", "2023-01-0a", "2023-+1-01", "2023-01-+1", "2023-1_-01"]
		.all(|bad| Validate.date(bad) == Err("must be a date written YYYY-MM-DD"))

expect Validate.field("age", Validate.min(20.I64, { at_least: 13 })) == []
expect Validate.field("age", Validate.min(2.I64, { at_least: 13 })) == [("age", "must be at least 13")]

expect {
	input = { name: "", email: "nope", age: 9.I64 }
	result = Validate.all([
		Validate.field("name", Validate.required(input.name)),
		Validate.field("email", Validate.email(input.email)),
		Validate.field("age", Validate.min(input.age, { at_least: 13 })),
	])
	result == Err(Invalid([("name", "is required"), ("email", "must be an email address"), ("age", "must be at least 13")]))
}

expect Validate.all([Validate.field("name", Validate.max_length("Ann", 80))]) == Ok({})
expect Validate.all([]) == Ok({})
expect Validate.errors_for([("a", "x"), ("b", "y"), ("a", "z")], "a") == ["x", "z"]
