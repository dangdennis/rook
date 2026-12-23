import pf.WebAuthn
import rook.Origin
import rook.Codec
import rook.Instant
import Token

## Discoverable, user-verified credentials. Send only `public_json` to the browser, keep
## `pending` in the app's store, and consume it atomically with the credential update
## when finishing.
##
## `binding` is a random value that the app keeps in a short-lived cookie. Finishing
## needs the same value, which ties a ceremony to its browser.
Passkeys :: WebAuthn.RelyingParty.{

	## `Rejected` is an invalid ceremony or credential; `Unavailable` is a host failure.
	Error : [Rejected, Unavailable]

	## A started ceremony, for the app to store on the server only. It holds digests of
	## the challenge and the binding, and expires after three minutes.
	Pending : {
		id : Str,
		challenge_digest : Str,
		binding_digest : Str,
		state : Str,
		expires_ms : I64,
	}

	Start : { public_json : Str, pending : Pending }

	## The stored ceremony, the binding from the cookie, the time and the browser's JSON
	## `response`.
	Answer : {
		pending : Pending,
		binding : Str,
		now : Instant,
		response : Str,
	}

	## An opaque credential for the app to store.
	Credential : WebAuthn.Credential

	## The origin must be HTTPS and the name, shown to people, must not be blank.
	new : Origin, Str -> Try(Passkeys, Error)
	new = |origin, name| {
		if origin.scheme() != "https" or name.trim().is_empty() {
			return Err(Rejected)
		}
		Ok(Passkeys.({ origin: origin.to_str(), name }))
	}

	## The account a new passkey is for: a stable opaque `user` id, the `username` shown
	## to the person, and the credential ids it already has.
	Account : { user : Str, username : Str, exclude : List(Str) }

	begin_registration! : Passkeys, Account, Str, Instant => Try(Start, Error)
	begin_registration! = |Passkeys.(rp), account, binding, now| {
		challenge = WebAuthn.start_registration!(rp, account.user, account.username, account.exclude)?
		start!(challenge, binding, now)
	}

	begin_login! : Passkeys, Str, Instant => Try(Start, Error)
	begin_login! = |Passkeys.(rp), binding, now| {
		challenge = WebAuthn.start_authentication!(rp)?
		start!(challenge, binding, now)
	}

	## Check the browser's answer and return the new credential to store.
	finish_registration! : Passkeys, Answer => Try(Credential, Error)
	finish_registration! = |Passkeys.(rp), answer| {
		check(answer)?
		WebAuthn.finish_registration!(rp, answer.pending.state, answer.response)
	}

	## Check the browser's answer against the user's stored credential, and return it
	## with its new signature counter to store.
	finish_login! : Passkeys, Answer, { user : Str, credential : Str } => Try(Credential, Error)
	finish_login! = |Passkeys.(rp), answer, stored| {
		check(answer)?
		state = answer.pending.state
		WebAuthn.finish_authentication!(rp, state, answer.response, stored.user, stored.credential)
	}
}

ceremony_ms : I64
ceremony_ms = 180_000

start! : WebAuthn.Challenge, Str, Instant => Try(Passkeys.Start, Passkeys.Error)
start! = |challenge, binding, now| {
	if binding.is_empty() {
		return Err(Rejected)
	}
	id = (Token.new!() ? |_| Unavailable).to_str()
	pending = {
		id,
		challenge_digest: Codec.sha256_hex(challenge.challenge.to_utf8()),
		binding_digest: Codec.sha256_hex(binding.to_utf8()),
		state: challenge.state,
		expires_ms: now.to_unix_millis() + ceremony_ms,
	}
	Ok({ public_json: "{\"ceremony\":\"${id}\",\"publicKey\":${challenge.options}}", pending })
}

check : Passkeys.Answer -> Try({}, Passkeys.Error)
check = |{ pending, binding, now, .. }| {
	expired = now.to_unix_millis() >= pending.expires_ms
	bound = !binding.is_empty() and pending.binding_digest == Codec.sha256_hex(binding.to_utf8())
	if (expired or !bound) Err(Rejected) else Ok({})
}
