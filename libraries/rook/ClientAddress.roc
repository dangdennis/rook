import HttpHeaders
import Codec
import http.Header
import Decimal

## A canonical IPv4 or IPv6 address for logs and rate limits. Parsing removes
## ports, shortens IPv6 addresses and converts IPv4-mapped addresses to IPv4.
##
## Use `req.client_address()` after configuring the trusted proxy in `Edge`.
## Clients can forge forwarding headers that the proxy leaves untouched.
ClientAddress :: Str.{

	## Which header holds the client address:
	##
	## - `NoProxy`: none, so the request has no client address.
	## - `XRealIp`: the proxy replaces `X-Real-IP` (Railway, nginx with
	##   `proxy_set_header X-Real-IP $remote_addr`). A repeated header is refused.
	## - `LastForwardedFor`: the proxy appends to `X-Forwarded-For`. Only the last entry
	##   is the proxy's; clients can forge the others.
	Proxy : [NoProxy, XRealIp, LastForwardedFor]

	## Parse an IPv4 or IPv6 address, with or without a port. In an app, the edge makes
	## the address; use this in tests.
	parse : Str -> Try(ClientAddress, [InvalidClientAddress])
	parse = |text|
		match canonical(text.trim()) {
			Ok(address) => Ok(ClientAddress.(address))
			Err(Invalid) => Err(InvalidClientAddress)
		}

	## The address in the header that `proxy` names. A repeated `X-Real-IP` or an
	## invalid address counts as `Missing`.
	from_headers : List(Header), Proxy -> Try(ClientAddress, [Missing])
	from_headers = |headers, proxy| {
		value = match proxy {
			NoProxy => ""
			XRealIp =>
				match HttpHeaders.all(headers, "X-Real-IP") {
					[one] => one
					_ => ""
				}

			LastForwardedFor => {
				entries = HttpHeaders.all(headers, "X-Forwarded-For").join_map(|line| line.split_on(","))
				entries.last() ?? ""
			}
		}
		match parse(value) {
			Ok(address) => Ok(address)
			Err(InvalidClientAddress) => Err(Missing)
		}
	}

	to_str : ClientAddress -> Str
	to_str = |ClientAddress.(value)| value

	## What to count one client's requests by: an IPv4 address, or the /64
	## network of an IPv6 address, such as `2001:db8::/64`. One IPv6 client
	## usually has a whole /64, so it can use a new address per request.
	network : ClientAddress -> Str
	network = |ClientAddress.(value)|
		match ipv6(value) {
			Ok(all) => "${show_ipv6(all.take_first(4).concat([0, 0, 0, 0]))}/64"
			Err(Invalid) => value
		}

	is_eq : ClientAddress, ClientAddress -> Bool
	is_eq = |ClientAddress.(a), ClientAddress.(b)| a == b

	to_inspect : ClientAddress -> Str
	to_inspect = |ClientAddress.(value)| "ClientAddress(${value})"
}

canonical : Str -> Try(Str, [Invalid])
canonical = |text| {
	if text.count_utf8_bytes() > 64 {
		return Err(Invalid)
	}
	if text.starts_with("[") {
		{ before: inside, after: rest } = text.drop_prefix("[").split_first("]") ? |_| Invalid
		if !rest.is_empty() {
			if !rest.starts_with(":") {
				return Err(Invalid)
			}
			port(rest.drop_prefix(":"))?
		}
		ipv6(inside).map_ok(show_ipv6)
	} else {
		match text.split_on(":") {
			[host] => ipv4(host).map_ok(show_ipv4)
			[host, number] => {
				port(number)?
				ipv4(host).map_ok(show_ipv4)
			}

			_ => ipv6(text).map_ok(show_ipv6)
		}
	}
}

ipv4 : Str -> Try(List(U8), [Invalid])
ipv4 = |text| {
	parts = text.split_on(".")
	if parts.len() != 4 {
		return Err(Invalid)
	}
	parts.map_try(
		|part| {
			if part.count_utf8_bytes() > 3 {
				return Err(Invalid)
			}
			Decimal.u8(part).map_err(|_| Invalid)
		},
	)
}

port : Str -> Try({}, [Invalid])
port = |text| {
	if text.count_utf8_bytes() > 5 {
		return Err(Invalid)
	}
	Decimal.u16(text).map_ok(|_| {}).map_err(|_| Invalid)
}

ipv6 : Str -> Try(List(U16), [Invalid])
ipv6 = |text|
	match text.split_first("::") {
		Ok({ before, after }) => {
			if after.contains("::") {
				return Err(Invalid)
			}
			head = groups(before, NoIpv4)?
			tail = groups(after, Ipv4Last)?
			given = head.len() + tail.len()
			if given > 7 {
				return Err(Invalid)
			}
			Ok(head.concat(List.repeat(0, 8 - given)).concat(tail))
		}

		Err(_) => {
			all = groups(text, Ipv4Last)?
			if (all.len() == 8) Ok(all) else Err(Invalid)
		}
	}

groups : Str, [NoIpv4, Ipv4Last] -> Try(List(U16), [Invalid])
groups = |text, last_part|
	if text.is_empty() {
		Ok([])
	} else {
		parts = text.split_on(":")
		var $all = []
		var $index = 0.U64
		for part in parts {
			$index = $index + 1
			if $index == parts.len() and last_part == Ipv4Last and part.contains(".") {
				octets = ipv4(part)?
				$all = $all.concat(pairs(octets))
			} else {
				group = hex_group(part)?
				$all = $all.append(group)
			}
		}
		Ok($all)
	}

pairs : List(U8) -> List(U16)
pairs = |octets|
	match octets {
		[a, b, c, d] => [U8.to_u16(a) * 256 + U8.to_u16(b), U8.to_u16(c) * 256 + U8.to_u16(d)]
		_ => []
	}

hex_group : Str -> Try(U16, [Invalid])
hex_group = |text| {
	digits = text.to_utf8()
	if digits.len() < 1 or digits.len() > 4 {
		return Err(Invalid)
	}
	var $value = 0.U16
	for c in digits {
		digit = Codec.hex_value(c) ? |_| Invalid
		$value = $value * 16 + digit.to_u16()
	}
	Ok($value)
}

show_ipv4 : List(U8) -> Str
show_ipv4 = |octets| Str.join_with(octets.map(U8.to_str), ".")

show_ipv6 : List(U16) -> Str
show_ipv6 = |all|
	if all.take_first(6) == [0, 0, 0, 0, 0, 0xFFFF] {
		octets = all.drop_first(6).join_map(|group| [U16.to_u8_wrap(group // 256), U16.to_u8_wrap(group % 256)])
		show_ipv4(octets)
	} else {
		var $best = { start: 0.U64, len: 0.U64 }
		var $run = { start: 0.U64, len: 0.U64 }
		var $index = 0.U64
		for group in all {
			if group == 0 {
				$run = { start: if ($run.len == 0) $index else $run.start, len: $run.len + 1 }
				if $run.len > $best.len {
					$best = $run
				}
			} else {
				$run = { start: 0, len: 0 }
			}
			$index = $index + 1
		}
		texts = all.map(hex_text)
		if $best.len < 2 {
			Str.join_with(texts, ":")
		} else {
			head = Str.join_with(texts.take_first($best.start), ":")
			tail = Str.join_with(texts.drop_first($best.start + $best.len), ":")
			"${head}::${tail}"
		}
	}

hex_text : U16 -> Str
hex_text = |group| {
	var $left = group
	var $digits = []
	while $left > 0 or $digits.is_empty() {
		digit = U16.to_u8_wrap($left % 16)
		$digits = $digits.prepend(if (digit < 10) '0' + digit else 'a' + digit - 10)
		$left = $left // 16
	}
	Str.from_utf8_lossy($digits)
}

read : List((Str, Str)), ClientAddress.Proxy -> Try(Str, [Missing])
read = |pairs_of_headers, proxy| {
	headers = pairs_of_headers.map(|(name, value)| { name, value })
	ClientAddress.from_headers(headers, proxy).map_ok(|address| address.to_str())
}

key : Str -> Try(Str, [InvalidClientAddress])
key = |text| ClientAddress.parse(text).map_ok(|a| a.to_str())

client_network : Str -> Try(Str, [InvalidClientAddress])
client_network = |text| ClientAddress.parse(text).map_ok(|a| a.network())

expect read([("X-Real-IP", " 203.0.113.7 ")], XRealIp) == Ok("203.0.113.7")
expect read([("x-real-ip", "2001:db8::1")], XRealIp) == Ok("2001:db8::1")
expect read([("X-Forwarded-For", "198.51.100.1, 203.0.113.9")], LastForwardedFor) == Ok("203.0.113.9")
expect read([("X-Forwarded-For", "6.6.6.6"), ("X-Forwarded-For", "203.0.113.9")], LastForwardedFor) == Ok("203.0.113.9")
expect read([("X-Forwarded-For", "198.51.100.1, [2001:DB8::1]:443")], LastForwardedFor) == Ok("2001:db8::1")
expect read([("X-Forwarded-For", "198.51.100.1, 203.0.113.7:5000")], LastForwardedFor) == Ok("203.0.113.7")

expect read([("X-Real-IP", "203.0.113.7"), ("X-Forwarded-For", "198.51.100.1")], LastForwardedFor) == Ok("198.51.100.1")
expect read([("X-Forwarded-For", "198.51.100.1")], XRealIp) == Err(Missing)
expect read([("X-Real-IP", "203.0.113.7")], LastForwardedFor) == Err(Missing)

expect read([("X-Real-IP", "203.0.113.7"), ("X-Forwarded-For", "198.51.100.1")], NoProxy) == Err(Missing)

expect read([], XRealIp) == Err(Missing) and read([], LastForwardedFor) == Err(Missing)
expect read([("X-Real-IP", "6.6.6.6"), ("X-Real-IP", "203.0.113.7")], XRealIp) == Err(Missing)
expect read([("X-Forwarded-For", "6.6.6.6,")], LastForwardedFor) == Err(Missing)
expect read([("X-Real-IP", "unknown")], XRealIp) == Err(Missing)
expect read([("X-Real-IP", "203.0.113.7\r\nX-Evil: 1")], XRealIp) == Err(Missing)

expect read([("X-Real-IP", Str.repeat("1", 65))], XRealIp) == Err(Missing)
expect read([("X-Real-IP", Str.repeat("1", 64))], XRealIp) == Err(Missing)
expect read([("X-Real-IP", "[ffff:ffff:ffff:ffff:ffff:ffff:255.255.255.255]:65535")], XRealIp) == Ok("ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff")

expect ClientAddress.parse("203.0.113.7").map_ok(|a| a.to_str()) == Ok("203.0.113.7")
expect ClientAddress.parse("") == Err(InvalidClientAddress)
expect ClientAddress.parse("host.example") == Err(InvalidClientAddress)
expect ClientAddress.parse("203.0.113.7") == ClientAddress.parse(" 203.0.113.7")
expect Str.inspect(ClientAddress.parse("::1")) == "Ok(ClientAddress(::1))"

expect client_network("203.0.113.7") == Ok("203.0.113.7") and client_network("::ffff:203.0.113.7") == Ok("203.0.113.7")
expect ["2001:db8:1:2::1", "2001:db8:1:2:ffff:ffff:ffff:ffff"].all(|text| client_network(text) == Ok("2001:db8:1:2::/64"))
expect client_network("2001:db8:1:3::1") == Ok("2001:db8:1:3::/64") and client_network("::1") == Ok("::/64")

expect key("203.0.113.7:5000") == Ok("203.0.113.7") and key("203.0.113.7:5001") == Ok("203.0.113.7")
expect key("203.000.113.007") == Ok("203.0.113.7") and key("0.0.0.0") == Ok("0.0.0.0")
expect key("255.255.255.255:0") == Ok("255.255.255.255")

expect
	[
		"2001:DB8::1",
		"2001:db8::1",
		"2001:0db8:0000:0000:0000:0000:0000:0001",
		"[2001:db8::1]",
		"[2001:Db8:0::1]:443",
	]
		.all(|text| key(text) == Ok("2001:db8::1"))

expect key("::") == Ok("::") and key("::1") == Ok("::1") and key("fe80::") == Ok("fe80::")
expect key("1:2:3:4:5:6:7::") == Ok("1:2:3:4:5:6:7:0")

expect key("2001:db8:0:1:1:1:1:1") == Ok("2001:db8:0:1:1:1:1:1")
expect key("2001:0:0:1:0:0:0:1") == Ok("2001:0:0:1::1")
expect key("2001:db8:0:0:1:0:0:1") == Ok("2001:db8::1:0:0:1")

expect key("64:ff9b::192.0.2.33") == Ok("64:ff9b::c000:221")
expect key("::ffff:203.0.113.7") == Ok("203.0.113.7")
expect key("[::FFFF:CB00:7107]:80") == Ok("203.0.113.7")

expect
	[
		"ffff",
		"....",
		"999.999.999.999",
		"256.0.0.1",
		"1.2.3",
		"1.2.3.4.5",
		"1.2.3.",
		"+1.2.3.4",
		"1.2.3.-4",
		"0x1.2.3.4",
		"1.2.3.4:",
		"1.2.3.4:65536",
		"1.2.3.4:x",
		"1.2.3.4:123456",
		"1.2.3.4:+80",
		"1.2.3.4:0x50",
		"1_2.3.4.5",
	]
		.all(|text| key(text) == Err(InvalidClientAddress))

expect
	[
		":::",
		":1",
		"1:2",
		"1::2::3",
		"12345::",
		"1:2:3:4:5:6:7",
		"1:2:3:4:5:6:7:8:9",
		"1:2:3:4:5:6:7::8",
		"1.2.3.4::",
		"::1.2.3.4.5",
		"2001:db8::g",
		"fe80::1%eth0",
		"1::2:",
	]
		.all(|text| key(text) == Err(InvalidClientAddress))

expect
	[
		"[::1",
		"[::1]x",
		"[::1]:",
		"[::1]:65536",
		"[1.2.3.4]:80",
		"[]",
		"[::1]:80:80",
		" ",
		"203.0.113.7 , 1",
	]
		.all(|text| key(text) == Err(InvalidClientAddress))
