import pf.Env
import pf.OsStr
import pf.Stderr
import rook.Decimal
import rook.Duration
import rook.Middleware
import rook.Origin
import rook.HostPattern
import rook.Secret
import rook.KeyRing

## Read environment variables at startup. Values are trimmed, and blank counts as
## missing. Return `Fail(message)` from `config!` or `init!` to log an invalid setting
## and stop:
##
## ```roc
## config!: || {
##     port = Settings.port!("PORT", 8000) ? |InvalidSetting(message)| Fail(message)
##     Ok(Serve.behind_proxy({ port, max_body_bytes: 16_384 }))
## }
## ```
##
## The pure `x_from(name, value)` variants are for tests and other sources.
Settings :: [].{

	## Read NAME and optionally NAME_PREVIOUS.
	keys! : Str, [Hex, Text] => Try(KeyRing, [InvalidSetting(Str)])
	keys! = |name, format| keys_from(name, format, read_keys!(name))

	## Local development only. Warns and uses the fallback if neither key is set.
	dev_keys! : Str, [Hex, Text], Secret => Try(KeyRing, [InvalidSetting(Str)])
	dev_keys! = |name, format, fallback| {
		values = read_keys!(name)
		if values.current.is_err() and values.previous.is_err() {
			_ = Stderr.line!("warning: ${name} is not set; using a development secret")
			return Ok(KeyRing.single(fallback))
		}
		keys_from(name, format, values)
	}

	keys_from : Str, [Hex, Text], { current : Try(Str, [Missing]), previous : Try(Str, [Missing]) } -> Try(KeyRing, [InvalidSetting(Str)])
	keys_from = |name, format, values| {
		text = values.current ? |_| InvalidSetting("${name} is not set")
		current = parse_key(name, format, text)?
		match values.previous {
			Err(Missing) => Ok(KeyRing.single(current))
			Ok(value) => Ok(KeyRing.new({ current, previous: [parse_key(name.concat("_PREVIOUS"), format, value)?] }))
		}
	}

	## The trimmed value of a variable, or `Missing` when it is unset, empty or not
	## UTF-8.
	read! : Str => Try(Str, [Missing])
	read! = |name|
		match Env.var_str!(OsStr.from_str(name)) {
			Ok(value) => present(value)
			Err(_) => Err(Missing)
		}

	## Turn a setting error into the message a startup function returns.
	message : [InvalidSetting(Str)] -> Str
	message = |InvalidSetting(problem)| problem

	## A missing setting turns the feature off, but a malformed one stops startup. The
	## error never includes the value.
	optional! = |name, parse, requirement| Settings.optional_from(name, Settings.read!(name), parse, requirement)

	optional_from : Str, Try(Str, [Missing]), (Str -> Try(value, err)), Str -> Try([Off, On(value)], Str)
	optional_from = |name, found, parse, requirement| match found {
		Err(Missing) => Ok(Off)
		Ok(text) => Ok(On(parse(text) ? |_| "${name} ${requirement}"))
	}

	## Read milliseconds and check them with the app's own bounds, the fallback
	## included.
	checked_millis! : Str, Duration, (Str, Duration -> Try(value, Str)) => Try(value, Str)
	checked_millis! = |name, fallback, check| {
		time = Settings.millis!(name, fallback) ? Settings.message
		check(name, time)
	}

	## A TCP port from 1 to 65535, or `fallback` when the variable is missing.
	port! : Str, U16 => Try(U16, [InvalidSetting(Str)])
	port! = |name, fallback| Settings.port_from(name, Settings.read!(name), fallback)

	port_from : Str, Try(Str, [Missing]), U16 -> Try(U16, [InvalidSetting(Str)])
	port_from = |name, value, fallback|
		match value {
			Err(Missing) => Ok(fallback)
			Ok(text) =>
				match Decimal.u16(text) {
					Ok(number) if number != 0 => Ok(number)
					_ => Err(InvalidSetting("${name} must be a number from 1 to 65535"))
				}
		}

	## A length of time in milliseconds, or `fallback` when the variable is missing.
	millis! : Str, Duration => Try(Duration, [InvalidSetting(Str)])
	millis! = |name, fallback| Settings.millis_from(name, Settings.read!(name), fallback)

	millis_from : Str, Try(Str, [Missing]), Duration -> Try(Duration, [InvalidSetting(Str)])
	millis_from = |name, value, fallback|
		match value {
			Err(Missing) => Ok(fallback)
			Ok(text) =>
				match Decimal.i64(text) {
					Ok(number) if number >= 0 => Ok(Duration.millis(number))
					_ => Err(InvalidSetting("${name} must be a whole number of milliseconds, 0 or more"))
				}
		}

	## Comma-separated origins. A missing variable gives `[]`, which for the edge means
	## the request's own host.
	origins! : Str => Try(List(Origin), [InvalidSetting(Str)])
	origins! = |name| Settings.origins_from(name, Settings.read!(name))

	origins_from : Str, Try(Str, [Missing]) -> Try(List(Origin), [InvalidSetting(Str)])
	origins_from = |name, value| parse_list(value, Origin.parse, "${name} must be an origin such as https://app.example.com, or origins with commas between them")

	## Comma-separated names for `Middleware.allowed_hosts`. A missing variable gives
	## `[]`.
	hosts! : Str => Try(List(HostPattern), [InvalidSetting(Str)])
	hosts! = |name| Settings.hosts_from(name, Settings.read!(name))

	hosts_from : Str, Try(Str, [Missing]) -> Try(List(HostPattern), [InvalidSetting(Str)])
	hosts_from = |name, value| parse_list(value, HostPattern.parse, "${name} must be a host name such as app.example.com or .example.com, with no scheme or port, or names with commas between them")
}

parse_key : Str, [Hex, Text], Str -> Try(Secret, [InvalidSetting(Str)])
parse_key = |name, format, text| match format {
	Text => Secret.from_str(text).map_err(|_| InvalidSetting("${name} must have at least 32 bytes"))
	Hex => match Secret.from_hex(text) {
		Ok(secret) => Ok(secret)
		Err(InvalidHex) => Err(InvalidSetting("${name} must be hex digits, such as the output of openssl rand -hex 32"))
		Err(_) => Err(InvalidSetting("${name} must be at least 64 hex digits"))
	}
}

read_keys! = |name| {
	current = Settings.read!(name)
	previous = Settings.read!(name.concat("_PREVIOUS"))
	{ current, previous }
}

parse_list : Try(Str, [Missing]), (Str -> Try(value, err)), Str -> Try(List(value), [InvalidSetting(Str)])
parse_list = |found, parse, message| match found {
	Err(Missing) => Ok([])
	Ok(text) => text.split_on(",").map_try(|entry| parse(entry.trim())).map_err(|_| InvalidSetting(message))
}

present : Str -> Try(Str, [Missing])
present = |value| {
	trimmed = value.trim()
	if (trimmed.is_empty()) Err(Missing) else Ok(trimmed)
}

expect present("  value\n") == Ok("value")
expect present(" \n") == Err(Missing) and present("") == Err(Missing)

expect Settings.port_from("PORT", Err(Missing), 8000) == Ok(8000)
expect Settings.port_from("PORT", Ok("9000"), 8000) == Ok(9000)
expect Settings.port_from("PORT", Ok("65535"), 8000) == Ok(65535)
expect Settings.port_from("PORT", Ok("0"), 8000) == Err(InvalidSetting("PORT must be a number from 1 to 65535"))
expect Settings.port_from("PORT", Ok("65536"), 8000).is_err() and Settings.port_from("PORT", Ok("-1"), 8000).is_err()
expect Settings.port_from("PORT", Ok("80a"), 8000).is_err() and Settings.port_from("PORT", Ok("8000.0"), 8000).is_err()
expect ["+8000", "0x1F40", "8_000", "8e3"].all(|text| Settings.port_from("PORT", Ok(text), 8000) == Err(InvalidSetting("PORT must be a number from 1 to 65535")))

expect Settings.millis_from("SYNC_MS", Err(Missing), Duration.hours(6)) == Ok(Duration.hours(6))
expect Settings.millis_from("SYNC_MS", Ok("0"), Duration.hours(6)) == Ok(Duration.zero)
expect Settings.millis_from("SYNC_MS", Ok("1500"), Duration.hours(6)) == Ok(Duration.millis(1_500))

expect Settings.millis_from("SYNC_MS", Ok("-5"), Duration.hours(6)) == Err(InvalidSetting("SYNC_MS must be a whole number of milliseconds, 0 or more"))
expect ["1.5", "ten", "-0.5", "9223372036854775808", "+1500", "0x10", "1_500", "1e3"].all(|text| Settings.millis_from("SYNC_MS", Ok(text), Duration.hours(6)).is_err())

expect Settings.origins_from("ORIGIN", Err(Missing)) == Ok([])
expect Settings.origins_from("ORIGIN", Ok("https://reader.example")).map_ok(|all| all.map(|o| o.to_str())) == Ok(["https://reader.example"])
expect Settings.origins_from("ORIGIN", Ok("https://a.example, http://127.0.0.1:8080")).map_ok(|all| all.map(|o| o.to_str())) == Ok(["https://a.example", "http://127.0.0.1:8080"])

expect Settings.origins_from("ORIGIN", Ok("reader.example")) == Err(InvalidSetting("ORIGIN must be an origin such as https://app.example.com, or origins with commas between them"))
expect ["https://a.example,reader.example", "https://a.example,", ",", "https://a.example/path"].all(|text| Settings.origins_from("ORIGIN", Ok(text)).is_err())

expect Settings.hosts_from("HOSTS", Err(Missing)) == Ok([])
expect Settings.hosts_from("HOSTS", Ok("App.Example.com")).map_ok(|all| all.map(|h| h.to_str())) == Ok(["app.example.com"])
expect Settings.hosts_from("HOSTS", Ok("rook-site.fly.dev, .example.org,10.0.0.7")).map_ok(|all| all.map(|h| h.to_str())) == Ok(["rook-site.fly.dev", ".example.org", "10.0.0.7"])

expect Settings.hosts_from("HOSTS", Ok("app.example.com:443")) == Err(InvalidSetting("HOSTS must be a host name such as app.example.com or .example.com, with no scheme or port, or names with commas between them"))
expect ["https://app.example.com", "app.example.com,", ",", "a.example, *.example.com", ".com"].all(|text| Settings.hosts_from("HOSTS", Ok(text)).is_err())

hex_key : Str
hex_key = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"

text_key : Str
text_key = "0123456789abcdef0123456789abcdef"

expect {
	match (Settings.keys_from("KEY", Hex, { current: Ok(hex_key), previous: Err(Missing) }), Secret.from_hex(hex_key), Secret.from_str(hex_key)) {
		(Ok(keys), Ok(decoded), Ok(raw)) => {
			mac = keys.sign("test", [])
			!keys.is_rotating() and mac == decoded.sign("test", []) and mac != raw.sign("test", []) and !Str.inspect(keys).contains(hex_key)
		}
		_ => False
	}
}

expect match Settings.keys_from("KEY", Text, { current: Ok(text_key), previous: Ok(hex_key) }) {
	Ok(keys) => keys.is_rotating() and !Str.inspect(keys).contains(text_key)
	Err(_) => False
}

expect match Settings.keys_from("KEY", Hex, { current: Err(Missing), previous: Ok(hex_key) }) {
	Err(InvalidSetting(message)) => message == "KEY is not set"
	_ => False
}

expect match Settings.keys_from("KEY", Text, { current: Ok(text_key), previous: Ok("invalid") }) {
	Err(InvalidSetting(message)) => message == "KEY_PREVIOUS must have at least 32 bytes"
	_ => False
}

expect {
	match (Settings.keys_from("KEY", Text, { current: Ok(text_key), previous: Err(Missing) }), Secret.from_str(text_key)) {
		(Ok(keys), Ok(raw)) => keys.sign("test", []) == raw.sign("test", []) and !Str.inspect(keys).contains(text_key)
		_ => False
	}
}

expect [
	(Hex, Ok("00112233445566778899aabbccddeeff"), "KEY must be at least 64 hex digits"),
	(Hex, Ok("not hex"), "KEY must be hex digits, such as the output of openssl rand -hex 32"),
	(Text, Err(Missing), "KEY is not set"),
	(Text, Ok("only-31-bytes-of-a-signing-key!"), "KEY must have at least 32 bytes"),
].all(
	|(format, current, expected)| match Settings.keys_from("KEY", format, { current, previous: Err(Missing) }) {
		Err(InvalidSetting(message)) => message == expected
		Ok(_) => False
	},
)

expect Settings.optional_from("KEY", Err(Missing), U64.from_str, "must be numeric") == Ok(Off)
expect Settings.optional_from("KEY", Ok("42"), U64.from_str, "must be numeric") == Ok(On(42))
expect Settings.optional_from("KEY", Ok("secret"), U64.from_str, "must be numeric") == Err("KEY must be numeric")
