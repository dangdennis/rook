import Host

## Native discoverable passkeys. Keep state and serialized credentials server-side.
WebAuthn :: [].{
	RelyingParty : { origin : Str, name : Str }

	Challenge : { options : Str, state : Str, challenge : Str }

	Credential : { id : Str, serialized : Str, counter : I64, eligible : Bool, backed_up : Bool }

	Error : [Rejected, Unavailable]

	start_registration! : RelyingParty, Str, Str, List(Str) => Try(Challenge, Error)
	start_registration! = |rp, user, name, exclude| decode(Host.webauthn!(Json.to_str({ op: "register", rp, user, name, exclude })))

	finish_registration! : RelyingParty, Str, Str => Try(Credential, Error)
	finish_registration! = |rp, state, response| decode(Host.webauthn!(Json.to_str({ op: "attest", rp, state, response })))

	start_authentication! : RelyingParty => Try(Challenge, Error)
	start_authentication! = |rp| decode(Host.webauthn!(Json.to_str({ op: "login", rp })))

	finish_authentication! : RelyingParty, Str, Str, Str, Str => Try(Credential, Error)
	finish_authentication! = |rp, state, response, user, credential| decode(Host.webauthn!(Json.to_str({ op: "assert", rp, state, response, user, credential })))
}

decode = |raw| if raw == "rejected" {
	Err(Rejected)
} else {
	Json.parse(raw).map_err(|_| Unavailable)
}
