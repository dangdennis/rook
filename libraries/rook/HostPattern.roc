import Decimal
import Host

## A name that `allowed_hosts` accepts in the `Host` header:
##
## - a host name or an IPv4 address;
## - a bracketed IPv6 address, such as `[::1]`;
## - `.example.com`, for the name and every subdomain. It needs two labels or more,
##   except `.localhost`.
##
## Literals are checked at compile time; use `parse` for run-time text. A scheme, a
## port, a path and `*` are refused, because a `Host` would never match them and every
## request would get 400.
HostPattern :: Str.{

	from_quote : Str -> Try(HostPattern, [BadQuotedBytes(Str)])
	from_quote = |text|
		HostPattern.parse(text).map_err(|InvalidHostPattern| BadQuotedBytes(quote_rule))

	parse : Str -> Try(HostPattern, [InvalidHostPattern])
	parse = |text| {
		lowered = text.trim().with_ascii_lowercased()
		if (is_host_pattern(lowered)) Ok(HostPattern.(lowered)) else Err(InvalidHostPattern)
	}

	## Whether a `Host` header value names this pattern, ignoring its port.
	matches : HostPattern, Str -> Bool
	matches = |HostPattern.(allowed), value| {
		name = host_name(value.trim())
		!name.is_empty() and host_matches(allowed, name)
	}

	to_str : HostPattern -> Str
	to_str = |HostPattern.(text)| text

	is_eq : HostPattern, HostPattern -> Bool
	is_eq = |HostPattern.(a), HostPattern.(b)| a == b

	to_inspect : HostPattern -> Str
	to_inspect = |HostPattern.(text)| "HostPattern(${text})"
}

quote_rule : Str
quote_rule = "a host pattern is a host name such as app.example.com, .example.com for a name and its subdomains, an IPv4 address or an IPv6 address in brackets, with no scheme, port or path"

## The lower-case host without its port and trailing dot, or `""` if invalid.
host_name : Str -> Str
host_name = |value| {
	host =
		if value.starts_with("[") {
			match value.split_first("]") {
				Ok({ before, after }) if after.is_empty() or Host.is_port_suffix(after) => "${before}]"
				Ok(_) => ""
				Err(_) => ""
			}
		} else {
			match value.split_last(":") {
				Ok({ before, after }) => if (Host.is_port(after)) before else ""
				Err(_) => value
			}
		}
	host.drop_suffix(".").with_ascii_lowercased()
}

host_matches : Str, Str -> Bool
host_matches = |allowed, name|
	if allowed.starts_with(".") {
		name == allowed.drop_prefix(".") or name.ends_with(allowed)
	} else {
		name == allowed
	}

is_host_pattern : Str -> Bool
is_host_pattern = |text|
	if text.starts_with("[") {
		Host.is_name(text)
	} else if text.starts_with(".") {
		suffix = text.drop_prefix(".")
		is_domain(suffix) and (suffix == "localhost" or suffix.contains("."))
	} else {
		is_ipv4(text) or is_domain(text)
	}

## A host name whose last label is not a number, so not an IPv4 address.
is_domain : Str -> Bool
is_domain = |name| {
	last =
		match name.split_last(".") {
			Ok({ after, .. }) => after
			Err(_) => name
		}
	last_is_number = last.is_empty() or Decimal.u64(last) != Err(InvalidDecimal)
	!name.starts_with("[") and Host.is_name(name) and !last_is_number
}

## Four decimal octets in canonical form, without leading zeros.
is_ipv4 : Str -> Bool
is_ipv4 = |text| {
	parts = text.split_on(".")
	parts.len() == 4
		and parts.all(
			|part|
				match Decimal.u8(part) {
					Ok(number) => number.to_str() == part
					Err(_) => Bool.False
				},
		)
}

expect {
	parsed = |text| HostPattern.parse(text).map_ok(|pattern| pattern.to_str())
	parsed("App.Example.com") == Ok("app.example.com")
		and parsed(" localhost ") == Ok("localhost")
		and parsed(".example.com") == Ok(".example.com")
		and parsed(".localhost") == Ok(".localhost")
		and parsed("127.0.0.1") == Ok("127.0.0.1")
		and parsed("[::1]") == Ok("[::1]")
		and parsed("[2001:DB8::1]") == Ok("[2001:db8::1]")
		and parsed("my_service") == Ok("my_service")
}

expect {
	refused = [
		"",
		".",
		"localhost:8000",
		"https://app.example.com",
		"app.example.com/",
		"::1",
		"[::1]:8000",
		"[:::]",
		"*.example.com",
		"*",
		".com",
		".test",
		"example..com",
		"1.2.3",
		"256.0.0.1",
		"127.0.0.01",
		"127.0.0.1.",
		".127.0.0.1",
		"a b",
		"app.example.com.",
	]
	refused.all(|text| HostPattern.parse(text) == Err(InvalidHostPattern))
}

expect HostPattern.parse("App.Example.com") == HostPattern.parse("app.example.com")

expect {
	pattern : HostPattern
	pattern = ".example.com"
	pattern.matches("example.com")
		and pattern.matches("api.example.com:8000")
		and pattern.matches("API.Example.com.")
		and !pattern.matches("evilexample.com")
		and !pattern.matches("example.com:99999")
		and !pattern.matches("")
}

expect HostPattern.from_quote("localhost:8000") == Err(BadQuotedBytes(quote_rule))
