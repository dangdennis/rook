import ClientAddress
import Decimal

## Host checks shared by `Origin` and `HostPattern`. Not exposed.
Host :: [].{

	## Whether `host` is a host name or a bracketed IPv6 address. An IPv4 address passes
	## as a name; callers that care tell the two apart.
	is_name : Str -> Bool
	is_name = |host|
		if host.starts_with("[") {
			inside = host.drop_prefix("[").drop_suffix("]")
			host.ends_with("]") and inside.contains(":") and ClientAddress.parse(inside).is_ok()
		} else {
			host.split_on(".").all(is_label)
		}

	is_port_suffix : Str -> Bool
	is_port_suffix = |text| text.starts_with(":") and Host.is_port(text.drop_prefix(":"))

	## A port from 1 to 65535, or empty: RFC 3986 allows `host:`.
	is_port : Str -> Bool
	is_port = |text| text.is_empty() or Decimal.port(text).is_ok()
}

is_label : Str -> Bool
is_label = |label| !label.is_empty() and label.to_utf8().all(is_label_byte)

is_label_byte : U8 -> Bool
is_label_byte = |byte|
	(byte >= 'a' and byte <= 'z')
		or (byte >= 'A' and byte <= 'Z')
		or (byte >= '0' and byte <= '9')
		or byte == '-'
		or byte == '_'

expect Host.is_name("app.example.com") and Host.is_name("localhost") and Host.is_name("127.0.0.1")
expect Host.is_name("[::1]") and Host.is_name("[2001:db8::1]") and Host.is_name("[::ffff:1.2.3.4]")

expect
	["", ".", "a..b", "a b", "é.com", "[::1", "[]", "[:]", "[:::]", "[1.2.3.4]", "[::g]"]
		.all(|host| !Host.is_name(host))

expect Host.is_port("") and Host.is_port("1") and Host.is_port("65535")
expect ["0", "65536", "99999", "x", "+80", "8_0"].all(|text| !Host.is_port(text))
expect Host.is_port_suffix(":443") and !Host.is_port_suffix("443") and !Host.is_port_suffix(":0")
