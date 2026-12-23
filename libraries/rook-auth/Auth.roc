import rook.Duration
import rook.Req
import rook.Res
import rook.LocalUrl
import rook.Layer
import rook.Session
import Logins
import SignIn
import Throttle

## Sign-in with passwords that this app verifies. Give each account a stable, distinct
## owner.
Auth :: {
	throttle : Throttle.Storage,
	store : Logins.Store,
	account : SignIn.Account,
	session : Session.Config,
	rules : SignIn.Rules,
}.{

	Storage : { logins : Logins.Storage, throttle : Throttle.Storage }

	Settings : {
		storage : Storage,
		owner : Str,
		account : SignIn.Account,
		session : Session.Config,
		rules : SignIn.Rules,
	}

	## Auth for one account. An empty `owner` is refused, because it would mix the
	## logins of different accounts.
	local : Settings -> Try(Auth, [EmptyOwner])
	local = |{ storage, owner, account, session, rules }| {
		logins = Logins.Store.for_account(storage.logins, owner)?
		Ok(Auth.{ throttle: storage.throttle, store: logins, account, session, rules })
	}

	## `Blocked` is the wait after too many failed attempts.
	Outcome : [SignedIn(Res), Mismatch, Blocked(Duration)]

	## Check a submitted password under the throttle and, when it matches, start a login
	## on `response`.
	sign_in! : Auth, Req, SignIn.Submitted, Res => Try(Outcome, [Unavailable])
	sign_in! = |auth, req, submitted, response| {
		checked = SignIn.check!(auth.throttle, auth.rules, auth.account, req, submitted)?
		match checked {
			Match(proof) => Ok(SignedIn(Logins.start!(auth.store, auth.session, proof, req, response)?))
			Mismatch => Ok(Mismatch)
			Blocked(wait) => Ok(Blocked(wait))
		}
	}

	verify! : Auth, Req => Try(Logins.Login, [NotLoggedIn, Unavailable])
	verify! = |auth, req| Logins.active!(auth.store, auth.session, req)

	sign_out! : Auth, Req, Res => Try(Res, [Unavailable])
	sign_out! = |auth, req, response| Logins.end!(auth.store, auth.session, req, response)

	## Require a live login, and refresh older signatures after authorization.
	require : LocalUrl, (outer -> Auth), (outer, Logins.Login -> inner) -> Layer(outer, inner)
	require = |login, select, project| {
		keep_session = |ctx, proof| (select(ctx).session, project(ctx, proof))
		rekey = Layer.new(|next!| |req, (session, ctx)| Session.rekey(req, next!(req, ctx), session))
		Logins.require(login, |req, ctx| select(ctx).verify!(req), keep_session).then(rekey)
	}

	store : Auth -> Logins.Store
	store = |auth| auth.store
}
