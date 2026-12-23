import rook.Identity
import rook.Codec
import rook.Req

## Private-channel subscription signing for a Pusher-compatible WebSocket server.
##
## ```roc
## channels = Channels.App.new({ key: app_key, secret: app_secret })?
## signed = Channels.authorize(channels, principal, { socket_id: socket_id, channel: channel })?
## ```
Channels :: [].{

	## The key and secret of one app on the broker. `Str.inspect` hides the secret.
	App :: { key : Str, secret : List(U8) }.{

		## The key is 1 to 128 printable ASCII characters without `:`, because the
		## broker reads `key:signature`. The secret must not be empty.
		new : { key : Str, secret : Str } -> Try(App, [InvalidInput])
		new = |{ key, secret }| {
			length = key.count_utf8_bytes()
			valid_key = length >= 1 and length <= 128 and key.to_utf8().all(is_key_byte)
			if valid_key and !secret.is_empty() {
				Ok(App.{ key, secret: secret.to_utf8() })
			} else {
				Err(InvalidInput)
			}
		}

		to_inspect : App -> Str
		to_inspect = |a| "Channels.App(${a.key}, <redacted>)"
	}

	private_name : Identity.Principal -> Str
	private_name = |principal| {
		owner = Identity.Principal.owner(principal)
		"private-owner-".concat(Codec.hex_encode(owner.to_utf8()))
	}

	Subscription : { socket_id : Str, channel : Str }

	## Sign a subscription. A channel other than the principal's own is `Forbidden`.
	authorize : App, Identity.Principal, Subscription -> Try({ auth : Str }, [Forbidden, InvalidInput])
	authorize = |a, principal, { socket_id, channel }| {
		wanted = private_name(principal)
		if wanted != channel {
			return Err(Forbidden)
		}
		# Pusher's limits: channel names up to 164 bytes, socket ids up to 64.
		if wanted.count_utf8_bytes() > 164 or socket_id.count_utf8_bytes() > 64 {
			return Err(InvalidInput)
		}
		valid = match socket_id.split_on(".") {
			[first, second] => is_socket_part(first) and is_socket_part(second)
			_ => False
		}
		if !valid {
			return Err(InvalidInput)
		}
		message = "${socket_id}:${channel}".to_utf8()
		signature = Codec.hex_encode(Codec.hmac_sha256(a.secret, message))
		Ok({ auth: "${a.key}:${signature}" })
	}
}

is_key_byte : U8 -> Bool
is_key_byte = |c| c > ' ' and c < 127 and c != ':'

is_socket_part : Str -> Bool
is_socket_part = |part| !part.is_empty() and part.to_utf8().all(|c| c >= '0' and c <= '9')

test_principal : Str -> Identity.Principal
test_principal = |owner| {
	registry = Identity.registry([{ owner, token: "a demo credential for the tests" }]) ?? crash "Channels tests: the registry is valid"
	Identity.authenticate(registry, Req.get("/").with_header("Authorization", "Bearer a demo credential for the tests")) ?? crash "Channels tests: the token is in the registry"
}

expect {
	one = test_principal("one")
	match Channels.App.new({ key: "app", secret: "fixture" }) {
		Ok(a) => Channels.authorize(a, one, { socket_id: "12.34", channel: Channels.private_name(one) }) == Ok({ auth: "app:3f30ad9dc7b329402242bab17aec5fa862c571bdb9f330ab9e62ca710792efa4" })
		Err(_) => False
	}
}

expect {
	one = test_principal("one")
	match Channels.App.new({ key: "app", secret: "fixture" }) {
		Ok(a) => Channels.authorize(a, test_principal("two"), { socket_id: "12.34", channel: Channels.private_name(one) }) == Err(Forbidden) and Channels.authorize(a, one, { socket_id: "12.x", channel: Channels.private_name(one) }) == Err(InvalidInput)
		Err(_) => False
	}
}

expect Channels.App.new({ key: "app", secret: "" }).is_err() and Channels.App.new({ key: "", secret: "fixture" }).is_err() and Channels.App.new({ key: "a:b", secret: "fixture" }).is_err()

expect match Channels.App.new({ key: "app", secret: "fixture" }) {
	Ok(a) => Str.inspect(a) == "Channels.App(app, <redacted>)"
	Err(_) => False
}
