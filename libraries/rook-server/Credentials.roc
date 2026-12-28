import rook.Identity
import rook.JsonValue
import Serve
import Settings

## The principals of an app that authenticates with `Identity`, read from
## `ROOK_PRINCIPALS`: a JSON array such as `[{"owner": "jo", "token": "..."}]`.
Credentials :: [].{

	## The principals, if the variable is set. The message of `InvalidSetting` never
	## shows a token.
	load! : () => Try(Identity.Registry, [Missing, InvalidSetting(Str)])
	load! = || Credentials.load_from(Settings.read!("ROOK_PRINCIPALS"))

	## The pure form of `load!`.
	load_from : Try(Str, [Missing]) -> Try(Identity.Registry, [Missing, InvalidSetting(Str)])
	load_from = |value|
		match value {
			Err(Missing) => Err(Missing)
			Ok(json) => {
				users : List(Identity.Credential)
				users = JsonValue.parse_typed(json) ? |_| InvalidSetting("ROOK_PRINCIPALS must be a JSON array of records with an owner and a token")
				Identity.registry(users).map_err(|InvalidCredentials(reason)| InvalidSetting("ROOK_PRINCIPALS: ${reason}"))
			}
		}

	## The principals of an app that cannot start without them.
	required! : () => Try(Identity.Registry, [Exit(I64), Fail(Str)])
	required! = ||
		match Credentials.load!() {
			Ok(registry) => Ok(registry)
			Err(Missing) => Err(Fail("ROOK_PRINCIPALS is not set"))
			Err(InvalidSetting(message)) => Err(Fail(message))
		}
}

token : Str
token = "a demo credential for tests!"

expect {
	match Credentials.load_from(Err(Missing)) {
		Err(Missing) => Bool.True
		_ => Bool.False
	}
}

expect {
	match Credentials.load_from(Ok("[{\"owner\": \"jo\", \"token\": \"${token}\"}]")) {
		Ok(registry) => Str.inspect(registry) == "Identity.Registry(<redacted>)"
		Err(_) => Bool.False
	}
}

expect {
	match Credentials.load_from(Ok("broken")) {
		Err(InvalidSetting(message)) => message == "ROOK_PRINCIPALS must be a JSON array of records with an owner and a token"
		_ => Bool.False
	}
}

expect {
	nested = "${Str.repeat("[", 512)}0${Str.repeat("]", 512)}"
	match Credentials.load_from(Ok("[{\"owner\":\"jo\",\"token\":\"${token}\",\"extra\":${nested}}]")) {
		Err(InvalidSetting(message)) => !message.contains(token)
		_ => Bool.False
	}
}

expect {
	refused = [
		"[]",
		"[{\"owner\": \"jo\", \"token\": \"short\"}]",
		"[{\"owner\": \"jo:x\", \"token\": \"${token}\"}]",
		"[{\"owner\": \"jo\", \"token\": \"${token}\"}, {\"owner\": \"sam\", \"token\": \"${token}\"}]",
	]
	refused.all(
		|json|
			match Credentials.load_from(Ok(json)) {
				Err(InvalidSetting(message)) =>
					message.starts_with("ROOK_PRINCIPALS: ") and !message.contains(token) and !message.contains("short\"")
				_ => Bool.False
			},
	)
}
