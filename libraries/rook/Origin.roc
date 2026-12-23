import Decimal
import Host
import UriSyntax

## A scheme, a host and a port, such as `https://app.example.com`, as browsers send in
## the `Origin` header. Literals are checked at compile time; use `parse` for run-time
## text.
##
## Case, a default port and one trailing `/` do not matter. A path, a query, user
## information, `*` and `null` are refused.
Origin :: { scheme : Str, host : Str, port : [DefaultPort, Port(U16)] }.{

	from_quote : Str -> Try(Origin, [BadQuotedBytes(Str)])
	from_quote = |text| Origin.parse(text).map_err(|InvalidOrigin| BadQuotedBytes(quote_rule))

	parse : Str -> Try(Origin, [InvalidOrigin])
	parse = |text| {
		{ before: scheme_text, after: rest_text } =
			text.trim().split_first("://") ? |_| InvalidOrigin
		lower_scheme = scheme_text.with_ascii_lowercased()
		rest = rest_text.drop_suffix("/")
		well_formed =
			UriSyntax.is_scheme(lower_scheme.to_utf8())
				and !rest.is_empty()
				and !rest.to_utf8().any(is_refused_byte)
		if !well_formed {
			return Err(InvalidOrigin)
		}
		{ host: host_text, port_text } = split_host_port(rest)?
		if !Host.is_name(host_text) {
			return Err(InvalidOrigin)
		}
		port =
			if port_text.is_empty() {
				DefaultPort
			} else {
				number = Decimal.port(port_text) ? |_| InvalidOrigin
				if (number == default_port(lower_scheme)) DefaultPort else Port(number)
			}
		Ok(Origin.{ scheme: lower_scheme, host: host_text.with_ascii_lowercased(), port })
	}

	scheme : Origin -> Str
	scheme = |origin| origin.scheme

	host : Origin -> Str
	host = |origin| origin.host

	to_str : Origin -> Str
	to_str = |origin|
		match origin.port {
			DefaultPort => "${origin.scheme}://${origin.host}"
			Port(number) => "${origin.scheme}://${origin.host}:${number.to_str()}"
		}

	## Whether `origin` has the scheme and port of `site`, and the same host or a
	## subdomain of it. `https://evilexample.com` is not under `https://example.com`.
	is_under : Origin, Origin -> Bool
	is_under = |origin, site|
		if origin.scheme != site.scheme or !same_port(origin, site) {
			Bool.False
		} else if origin.host == site.host {
			Bool.True
		} else {
			has_subdomains(site.host) and origin.host.ends_with(".${site.host}")
		}

	## Whether `origin` matches a `Host` header value. A default port is the same as no
	## port.
	matches_host : Origin, Str -> Bool
	matches_host = |origin, header|
		match Origin.parse("${origin.scheme}://${header.trim()}") {
			Ok(other) => other == origin
			Err(_) => Bool.False
		}

	is_eq : Origin, Origin -> Bool
	is_eq = |a, b| a.scheme == b.scheme and a.host == b.host and same_port(a, b)

	to_inspect : Origin -> Str
	to_inspect = |origin| "Origin(${Origin.to_str(origin)})"
}

quote_rule : Str
quote_rule = "an origin is scheme://host or scheme://host:port, such as https://app.example.com, with no path"

is_refused_byte : U8 -> Bool
is_refused_byte = |byte|
	byte <= ' '
		or byte >= 0x7F
		or List.contains(['/', '?', '#', '@', '\\', '*', '%', ',', ';'], byte)

## 0 for schemes without a default, which `Decimal.port` never gives.
default_port : Str -> U16
default_port = |scheme|
	match scheme {
		"https" => 443
		"http" => 80
		_ => 0
	}

same_port : Origin, Origin -> Bool
same_port = |a, b|
	match (a.port, b.port) {
		(DefaultPort, DefaultPort) => Bool.True
		(Port(x), Port(y)) => x == y
		_ => Bool.False
	}

split_host_port : Str -> Try({ host : Str, port_text : Str }, [InvalidOrigin])
split_host_port = |text|
	if text.starts_with("[") {
		match text.split_first("]") {
			Ok({ before, after }) if after.is_empty() or Host.is_port_suffix(after) =>
				Ok({ host: "${before}]", port_text: after.drop_prefix(":") })
			_ => Err(InvalidOrigin)
		}
	} else {
		match text.split_last(":") {
			Ok({ after, .. }) if after.is_empty() => Err(InvalidOrigin)
			Ok({ before, after }) => Ok({ host: before, port_text: after })
			Err(_) => Ok({ host: text, port_text: "" })
		}
	}

has_subdomains : Str -> Bool
has_subdomains = |host|
	match host.split_last(".") {
		Ok({ after, .. }) => !host.starts_with("[") and Decimal.u64(after) == Err(InvalidDecimal)
		Err(_) => Bool.False
	}

expect Origin.parse("https://a.example:8443").map_ok(|o| o.to_str()) == Ok("https://a.example:8443")
expect Origin.parse("https://a.example:0443").map_ok(|o| o.to_str()) == Ok("https://a.example")
expect Origin.parse("http://a.example:443").map_ok(|o| o.to_str()) == Ok("http://a.example:443")
expect Origin.parse("https://a.example") == Origin.parse("https://a.example:443")
expect Origin.parse("https://a.example") != Origin.parse("https://a.example:8443")

expect
	["https://a.example:+443", "https://a.example:0x1bb", "https://a.example:4_43", "https://a.example:0", "https://a.example:65536"]
		.all(|text| Origin.parse(text) == Err(InvalidOrigin))

expect
	["https://[:]", "https://[:::]", "https://[1::2::3]", "https://[::1]:0"]
		.all(|text| Origin.parse(text) == Err(InvalidOrigin))

expect {
	origin : Origin
	origin = "https://app.example.com"
	origin.matches_host("app.example.com")
		and origin.matches_host("app.example.com:443")
		and !origin.matches_host("app.example.com:8443")
		and !origin.matches_host("evil.example")
}

expect Origin.from_quote("app.example.com") == Err(BadQuotedBytes(quote_rule))

expect {
	parsed = |text| Origin.parse(text).map_ok(|origin| origin.to_str())
	parsed("https://App.Example.COM") == Ok("https://app.example.com")
		and parsed("HTTPS://app.example.com:443/") == Ok("https://app.example.com")
		and parsed("http://localhost:80") == Ok("http://localhost")
		and parsed("http://localhost:05173") == Ok("http://localhost:5173")
		and parsed(" https://a.example ") == Ok("https://a.example")
		and parsed("http://[::1]:8080") == Ok("http://[::1]:8080")
		and parsed("capacitor://localhost") == Ok("capacitor://localhost")
}

expect [
	"",
	"null",
	"app.example.com",
	"https://",
	"https:///",
	"https://app.example.com/login",
	"https://app.example.com//",
	"https://app.example.com?x",
	"https://app.example.com#x",
	"https://user@app.example.com",
	"https://*.example.com",
	"https://app..example.com",
	"https://.example.com",
	"https://app.example.com.",
	"https://app.example.com:",
	"https://app.example.com:0",
	"https://app.example.com:65536",
	"https://app.example.com:443443",
	"https://app.example.com:8o",
	"https://a b.example",
	"https://a.example, https://b.example",
	"https://[::1",
	"https://[::1]x",
	"https://[zz]",
	"1https://a.example",
	"https://exa%6dple.com",
]
	.all(|text| Origin.parse(text) == Err(InvalidOrigin))

expect {
	site : Origin
	site = "https://example.com"
	Origin.parse("https://www.example.com").map_ok(|origin| origin.is_under(site)) == Ok(Bool.True)
		and Origin.parse("https://wwwexample.com").map_ok(|origin| origin.is_under(site)) == Ok(Bool.False)
		and Str.inspect(site) == "Origin(https://example.com)"
}
