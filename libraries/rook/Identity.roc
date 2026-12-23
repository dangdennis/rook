import HttpHeaders
import BasicAuth
import Codec
import Req
import Res

## Service-to-service authentication with fixed tokens, sent as `Bearer <token>` or as
## Basic with the owner as the user name. For people signing in, use rook-auth.
Identity :: [].{

	Credential : { owner : Str, token : Str }

	## The owner that a request authenticated as. Only `authenticate` makes one.
	Principal :: { owner : Str }.{

		owner : Principal -> Str
		owner = |principal| principal.owner
	}

	## The credentials that `authenticate` accepts. `Str.inspect` hides them.
	Registry :: { users : List(Credential) }.{
		to_inspect : Registry -> Str
		to_inspect = |_| "Identity.Registry(<redacted>)"
	}

	## A registry of `users`. It refuses an empty list, an empty owner or one with `:`,
	## a token under 24 bytes and duplicates. The message names the rule and the owner,
	## never the token.
	registry : List(Credential) -> Try(Registry, [InvalidCredentials(Str)])
	registry = |users| {
		if users.is_empty() {
			return Err(InvalidCredentials("a registry needs at least one owner"))
		}
		for user in users {
			problem(user, users)?
		}
		Ok(Registry.{ users })
	}

	## The principal of the request's one `Authorization` header. A missing, repeated or
	## unknown credential is `Unauthenticated`. Tokens are compared in constant time.
	authenticate : Registry, Req -> Try(Principal, [Unauthenticated])
	authenticate = |known, req| {
		auth = HttpHeaders.authorization(req.headers()) ? |_| Unauthenticated
		found = match auth {
			Bearer(token) => {
				sent = Codec.sha256(token.to_utf8())
				known.users.keep_if(|candidate| Codec.sha256(candidate.token.to_utf8()) == sent)
			}
			Basic(encoded) => {
				{ user, password } = BasicAuth.decode_credentials(encoded) ? |_| Unauthenticated
				name = Codec.sha256(user.to_utf8())
				sent = Codec.sha256(password.reveal().to_utf8())
				known.users.keep_if(
					|candidate| {
						same_owner = Codec.sha256(candidate.owner.to_utf8()) == name
						same_token = Codec.sha256(candidate.token.to_utf8()) == sent
						both(same_owner, same_token)
					},
				)
			}
		}
		match found {
			[only] => Ok(Principal.{ owner: only.owner })
			_ => Err(Unauthenticated)
		}
	}

	## The uncacheable `401` for a request that `authenticate` refused, asking for both
	## schemes.
	unauthorized : Str -> Res
	unauthorized = |realm|
		Res.unauthorized("Bearer ${BasicAuth.realm(realm)}")
			.add_header("WWW-Authenticate", BasicAuth.challenge(realm))
			.no_store()
}

problem : Identity.Credential, List(Identity.Credential) -> Try({}, [InvalidCredentials(Str)])
problem = |user, users| {
	owner = Str.inspect(user.owner)
	if user.owner.is_empty() or user.owner.contains(":") {
		Err(InvalidCredentials("owner ${owner} must be non-empty and have no ':'"))
	} else if user.token.count_utf8_bytes() < 24 {
		Err(InvalidCredentials("the token of owner ${owner} must have at least 24 bytes"))
	} else if users.keep_if(|other| other.owner == user.owner).len() != 1 {
		Err(InvalidCredentials("owner ${owner} appears more than once"))
	} else if users.keep_if(|other| other.token == user.token).len() != 1 {
		Err(InvalidCredentials("the token of owner ${owner} is also another owner's token"))
	} else {
		Ok({})
	}
}

## `a and b` with both sides always evaluated, so timing does not show whether the user
## name matched.
both : Bool, Bool -> Bool
both = |a, b| a and b

test_registry : Identity.Registry
test_registry = Identity.registry([{ owner: "ann", token: "a demo credential for tests!" }, { owner: "bob", token: "another demo credential, bob" }]) ?? crash "Identity tests: the registry is valid"

owner_of : Req -> Try(Str, [Unauthenticated])
owner_of = |req| Identity.authenticate(test_registry, req).map_ok(Identity.Principal.owner)

with_auth : Str -> Req
with_auth = |value| Req.get("/").with_header("Authorization", value)

basic : Str -> Str
basic = |pair| Codec.base64_encode(pair.to_utf8())

expect owner_of(with_auth("Bearer a demo credential for tests!")) == Ok("ann")
expect owner_of(with_auth("Bearer another demo credential, bob")) == Ok("bob")

expect owner_of(with_auth("Basic ${basic("ann:a demo credential for tests!")}")) == Ok("ann")

expect {
	padded = basic("ann:a demo credential for tests!")
	padded.ends_with("=") and owner_of(with_auth("Basic ${padded.drop_suffix("=").drop_suffix("=")}")) == Ok("ann")
}

expect owner_of(with_auth("basic ${basic("bob:another demo credential, bob")}")) == Ok("bob")
expect owner_of(with_auth("bearer a demo credential for tests!")) == Ok("ann")
expect owner_of(with_auth("BEARER a demo credential for tests!")) == Ok("ann")

expect owner_of(with_auth("Basic ${basic("bob:a demo credential for tests!")}")) == Err(Unauthenticated)
expect owner_of(with_auth("Basic ${basic("ann:wrong")}")) == Err(Unauthenticated)
expect owner_of(with_auth("Bearer a demo credential")) == Err(Unauthenticated)
expect owner_of(with_auth("Bearer ")) == Err(Unauthenticated)
expect owner_of(with_auth("Token a demo credential for tests!")) == Err(Unauthenticated)
expect owner_of(Req.get("/")) == Err(Unauthenticated)

expect owner_of(with_auth("Bearer a demo credential for tests!").with_header("Authorization", "Bearer a demo credential for tests!")) == Err(Unauthenticated)

expect Str.inspect(test_registry) == "Identity.Registry(<redacted>)"

expect {
	res = Identity.unauthorized("Orders")
	res.status() == 401
		and res.headers().keep_if(|h| h.name == "WWW-Authenticate").map(|h| h.value) == ["Bearer realm=\"Orders\"", "Basic realm=\"Orders\", charset=\"UTF-8\""]
		and res.header("Cache-Control") == Ok("no-store")
}

expect Identity.unauthorized("a\"b\r\nX: 1").header("WWW-Authenticate") == Ok("Bearer realm=\"a\\\"bX: 1\"")

expect
	match Identity.registry([]) {
		Err(InvalidCredentials(message)) => message == "a registry needs at least one owner"
		Ok(_) => Bool.False
	}

expect {
	token = "a demo credential for tests!"
	refusal = |users|
		match Identity.registry(users) {
			Err(InvalidCredentials(message)) => message
			Ok(_) => "accepted"
		}
	refusal([{ owner: "", token }]) == "owner \"\" must be non-empty and have no ':'"
		and refusal([{ owner: "a:b", token }]) == "owner \"a:b\" must be non-empty and have no ':'"
		and refusal([{ owner: "ann", token: "short" }]) == "the token of owner \"ann\" must have at least 24 bytes"
		and refusal([{ owner: "ann", token }, { owner: "ann", token: "${token}2" }]) == "owner \"ann\" appears more than once"
		and refusal([{ owner: "ann", token }, { owner: "bob", token }]) == "the token of owner \"ann\" is also another owner's token"
		and !refusal([{ owner: "ann", token: "short" }]).contains("short\"")
}
