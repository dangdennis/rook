import rook.Codec
import rook.Instant
import rook.Layer
import rook.LocalUrl
import rook.Middleware
import rook.Req
import rook.Res
import rook.Session
import PasswordHash
import Token

## Logins that the server can end. The cookie holds a random id and the storage keeps
## only its SHA-256 digest, so revoking a login deletes it there.
##
## `start!` needs the proof from `PasswordHash.verify!`. Operations that read the
## request need `Req.time`, and return `Unavailable` without it.
Logins :: [].{

	## Where logins are kept. It gets only digests of cookie ids, never the ids, and
	## always the owner. Times are Unix seconds.
	##
	## - `find!`: the expiry of the owner's login with this digest, if it expires after
	##   `now`.
	## - `start!`: in one transaction, delete every login that expired by `now` and the
	##   owner's login `old`, then add the new one.
	## - `list!`: the owner's logins that expire after `now`, latest expiry first, then
	##   by digest.
	## - `revoke!`: delete the owner's logins that `Which` names.
	Storage := {
		find! : { owner : Str, digest : Str, now : I64 } => Try([Some(I64), None], [Unavailable]),
		start! : NewLogin => Try({}, [Unavailable]),
		list! : { owner : Str, now : I64 } => Try(List({ digest : Str, expires : I64 }), [Unavailable]),
		revoke! : { owner : Str, which : Which } => Try({}, [Unavailable]),
	}

	## The new login's digest and expiry, and the digest of the login it replaces.
	NewLogin : {
		owner : Str,
		old : Str,
		digest : Str,
		expires : I64,
		now : I64,
	}

	## Logins by digest.
	Which : [One(Str), AllBut(Str), All]

	## The logins of one account.
	Store :: { storage : Storage, owner : Str }.{

		## An empty `owner` is refused, because it would mix the logins of different
		## accounts.
		for_account : Storage, Str -> Try(Store, [EmptyOwner])
		for_account = |storage, owner| {
			if owner.is_empty() {
				return Err(EmptyOwner)
			}
			Ok(Store.{ storage, owner })
		}
	}

	## Proof that a request carries a live login. Only `active!` makes one.
	Login :: { expires : I64, digest : Str, owner : Str }.{

		expires_at : Login -> Instant
		expires_at = |login| Instant.from_unix_seconds(login.expires)

		owner : Login -> Str
		owner = |login| login.owner
	}

	## How `require` finds the request's login, usually with `active!`.
	Check(outer) : Req, outer => Try(Login, [NotLoggedIn, Unavailable])

	## Protect browser pages: only a verified login reaches `project`, and others are
	## redirected. Every response is private, errors included.
	require : LocalUrl, Check(outer), (outer, Login -> inner) -> Layer(outer, inner)
	require = |login, verify!, project| {
		anonymous = Layer.denial(Res.redirect(login))
		down = Layer.denial(Res.unavailable())
		check = Layer.guard(
			[anonymous, down],
			|req, ctx| match verify!(req, ctx) {
				Ok(proof) => Ok(project(ctx, proof))
				Err(NotLoggedIn) => Err(anonymous)
				Err(Unavailable) => Err(down)
			},
		)
		Middleware.after(|_, response| Logins.vary(response)).then(check)
	}

	## Add this to error responses made outside the login layer.
	vary : Res -> Res
	vary = |response| response.add_vary("Cookie").add_vary("Accept")

	active! : Store, Session.Config, Req => Try(Login, [NotLoggedIn, Unavailable])
	active! = |Store.{ storage, owner }, config, req| {
		id = Session.load(req, config).get("id") ? |_| NotLoggedIn
		at = clock(req)?
		digest = digest_id(id)
		find! = storage.find!
		match find!({ owner, digest, now: at })? {
			Some(expires) => Ok(Login.{ expires, digest, owner })
			None => Err(NotLoggedIn)
		}
	}

	## Start a login and set its cookie on `response`. The id is always new, so an id
	## planted before login is useless afterwards. The request's previous login and all
	## expired rows are removed in the same transaction.
	start! : Store, Session.Config, PasswordHash.Verified, Req, Res => Try(Res, [Unavailable])
	start! = |Store.{ storage, owner }, config, _verified, req, response| {
		at = clock(req)?
		nonce = Token.new!()?
		id = config.keys.sign("rook.session.id", nonce.to_str().to_utf8()).to_base64url()
		session = Session.load(req, config)
		fresh = session.clear().insert("id", id)
		res = Session.save(response.no_store(), fresh, config) ? |_| Unavailable
		old = digest_id(session.get("id") ?? "")
		digest = digest_id(id)
		lifetime = Session.server_lifetime(config)
		expires = Instant.from_unix_seconds(at).plus(lifetime).to_unix_seconds()
		start_login! = storage.start!
		start_login!({ owner, old, digest, expires, now: at })?
		Ok(res)
	}

	end! : Store, Session.Config, Req, Res => Try(Res, [Unavailable])
	end! = |store, config, req, response| {
		session = Session.load(req, config)
		match session.get("id") {
			Ok(id) => Logins.revoke!(store, digest_id(id))?
			Err(_) => {}
		}
		Session.save(response.no_store(), session.clear(), config).map_err(|_| Unavailable)
	}

	SessionInfo : { id : Str, expires : Instant, current : Bool }

	## The account's live sessions, with identifiers that cannot be used as cookies.
	sessions! : Store, Login, Instant => Try(List(SessionInfo), [Unavailable])
	sessions! = |Store.{ storage, owner }, login, now| {
		if owner != login.owner {
			return Err(Unavailable)
		}
		list! = storage.list!
		rows = list!({ owner, now: now.to_unix_seconds() })?
		Ok(
			rows.map(
				|row| {
					id: row.digest,
					expires: Instant.from_unix_seconds(row.expires),
					current: row.digest == login.digest,
				},
			),
		)
	}

	## Revoke the account's session with this `SessionInfo.id`.
	revoke! : Store, Str => Try({}, [Unavailable])
	revoke! = |Store.{ storage, owner }, id| {
		revoke_logins! = storage.revoke!
		revoke_logins!({ owner, which: One(id) })
	}

	revoke_others! : Store, Login => Try({}, [Unavailable])
	revoke_others! = |Store.{ storage, owner }, login| {
		if owner != login.owner {
			return Err(Unavailable)
		}
		revoke_logins! = storage.revoke!
		revoke_logins!({ owner, which: AllBut(login.digest) })
	}

	## Revoke every session of this account, as after a password reset.
	revoke_all! : Store => Try({}, [Unavailable])
	revoke_all! = |Store.{ storage, owner }| {
		revoke_logins! = storage.revoke!
		revoke_logins!({ owner, which: All })
	}
}

digest_id = |id| Codec.sha256_hex(id.to_utf8())

clock : Req -> Try(I64, [Unavailable])
clock = |req| {
	seconds = (req.time() ? |_| Unavailable).to_unix_seconds()
	if (seconds > 0) Ok(seconds) else Err(Unavailable)
}

expect clock(Req.get("/").with_time(Instant.from_unix_seconds(1_700_000_000))) == Ok(1_700_000_000)
expect clock(Req.get("/")) == Err(Unavailable)
expect clock(Req.get("/").with_time(Instant.from_unix_millis(999))) == Err(Unavailable) and clock(Req.get("/").with_time(Instant.from_unix_seconds(0))) == Err(Unavailable)

expect Logins.vary(Logins.vary(Res.unavailable())).header_all("Vary") == ["Cookie, Accept"]
