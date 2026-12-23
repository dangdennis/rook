import rook.Body
import rook.ClientAddress
import rook.Codec
import rook.Duration
import rook.Password
import rook.Req
import PasswordHash
import Throttle

## Check a user name and password under rate limits:
##
## ```roc
## account = SignIn.Account.new({ username: "reader", password: stored })
## store = Logins.Store.for_account(SqliteAuth.logins(db), "reader")?
## throttle = SqliteAuth.throttle(db)
## window = Duration.minutes(15)
## rules = { global: { max_failures: 50, window }, per_client: On({ max_failures: 10, window }) }
## submit = Route.post("/login").body(Body.form(SignIn.form))
##
## match SignIn.check!(throttle, rules, account, req, submitted)? {
##     Match(verified) => Logins.start!(store, config, verified, req, Res.redirect("/"))
##     Mismatch => Ok(form_again)
##     Blocked(wait) => Ok(Res.too_many_requests(wait))
## }
## ```
SignIn :: [].{

	## The account that a sign-in checks. It keeps a digest of the name, so comparing
	## takes the same time for any length. `Str.inspect` shows neither value.
	Account :: { name : Codec.Digest, password : PasswordHash }.{
		new : { username : Str, password : PasswordHash } -> Account
		new = |{ username, password }| Account.{ name: Codec.sha256(username.to_utf8()), password }

		to_inspect : Account -> Str
		to_inspect = |_| "SignIn.Account(<redacted>)"
	}

	## The user name and password that a client sent. For JSON, make one with `{
	## username, password: Password.new(text) }`.
	Submitted : { username : Str, password : Password }

	## The `username` and `password` fields of a sign-in form. A missing password counts
	## as a failed guess.
	form : Body.Schema({ username : Str, password : Str }, Submitted)
	form = Body.fields(
		{ username: "", password: "" },
		|fields| Ok({ username: fields.username, password: Password.new(fields.password) }),
	)

	## `global` counts all clients' failures together. It stops an attacker with many
	## addresses, but also blocks the owner until its window ends. `per_client` counts
	## by `req.client_address()`; a request without an address gets only the global
	## rule.
	Rules : { global : Throttle.Rule, per_client : [Off, On(Throttle.Rule)] }

	Checked : [Match(PasswordHash.Verified), Mismatch, Blocked(Duration)]

	## `Blocked` means a rule has no failures left, and the password was not checked.
	## Otherwise both the name and the password are always checked, and the result
	## recorded. A password of no bytes or over 4096 is a `Mismatch`.
	##
	## `Unavailable` means the request has no time, or the store or the hash function
	## failed. That is not a guess, so it records nothing.
	check! : Throttle.Storage, Rules, Account, Req, Submitted => Try(Checked, [Unavailable])
	check! = |throttle, rules, account, req, submitted| {
		now = req.time() ? |_| Unavailable
		attempt = match Throttle.begin!(throttle, limits_for(rules, req), now)? {
			Allowed(allowed) => allowed
			Blocked(wait) => return Ok(Blocked(wait))
		}
		name_matches = names_match(account, submitted)
		password = match account.password.verify!(submitted.password) {
			Ok(Match(verified)) => Match(verified)
			Ok(Mismatch) => Mismatch
			Err(InvalidPassword) => Mismatch
			Err(InvalidHash) | Err(ProviderUnavailable) => {
				Throttle.finish!(throttle, attempt, Cancelled)?
				return Err(Unavailable)
			}
		}
		match both(name_matches, password) {
			Match(verified) => {
				Throttle.finish!(throttle, attempt, Succeeded)?
				Ok(Match(verified))
			}
			Mismatch => {
				Throttle.finish!(throttle, attempt, Charged)?
				Ok(Mismatch)
			}
		}
	}
}

limits_for : SignIn.Rules, Req -> Throttle.Limits
limits_for = |rules, req| {
	all_clients = Throttle.global(rules.global)
	match (rules.per_client, req.client_address()) {
		(On(rule), Ok(address)) => Throttle.Limits.new(Throttle.per_client(address, rule), [all_clients])
		_ => Throttle.Limits.new(all_clients, [])
	}
}

names_match : SignIn.Account, SignIn.Submitted -> Bool
names_match = |account, submitted| Codec.sha256(submitted.username.to_utf8()) == account.name

both : Bool, [Match(proof), Mismatch] -> [Match(proof), Mismatch]
both = |name_matches, password|
	match password {
		Match(proof) if name_matches => Match(proof)
		_ => Mismatch
	}

test_account : SignIn.Account
test_account = {
	stored = PasswordHash.parse("$argon2id$v=19$m=19456,t=2,p=1$wmppRQMiRaEyT2EjBfSvyA$yfkv9jnkinbF+gCxB+y5g8sQzlA57RVGt6kmkDeeEtg") ?? crash "SignIn tests: the hash is valid"
	SignIn.Account.new({ username: "reader", password: stored })
}

sent : Str -> SignIn.Submitted
sent = |username| { username, password: Password.new("a password") }

test_rule : Throttle.Rule
test_rule = { max_failures: 3, window: Duration.minutes(15) }

expect names_match(test_account, sent("reader"))
expect ["Reader", "reader ", " reader", "read", "readers", "", "reader\u(0)"].all(|name| !names_match(test_account, sent(name)))

expect both(True, Match("proof")) == Match("proof")
expect both(False, Match("proof")) == Mismatch
expect both(True, Mismatch) == Mismatch and both(False, Mismatch) == Mismatch

expect {
	shown = Str.inspect(test_account)
	shown == "SignIn.Account(<redacted>)" and !shown.contains("reader") and !shown.contains("argon2id")
}

expect {
	submitted : SignIn.Submitted
	submitted = { username: "reader", password: Password.new("hunter2-hunter2") }
	shown = Str.inspect(submitted)
	shown == "{ password: Password(<redacted>), username: \"reader\" }" and !shown.contains("hunter2")
}

expect {
	validate = SignIn.form.validate
	match validate({ username: "reader", password: "" }) {
		Ok(submitted) => submitted.username == "reader" and submitted.password.reveal() == ""
		Err(_) => False
	}
}

expect SignIn.form.schema.to_str() == "{\"properties\":{\"password\":{\"type\":\"string\"},\"username\":{\"type\":\"string\"}},\"required\":[\"password\",\"username\"],\"type\":\"object\"}"

expect {
	body = Body.form(SignIn.form)
	decode = body.input
	validate = body.validate
	full = validate(decode(Req.post("/login").with_form([("username", "reader"), ("password", "first"), ("extra", "x"), ("password", "last")]))?)
	partial = validate(decode(Req.post("/login").with_form([("username", "reader")]))?)
	match (full, partial) {
		(Ok(a), Ok(b)) => a.username == "reader" and a.password.reveal() == "last" and b.username == "reader" and b.password.reveal() == ""
		_ => False
	}
}

expect {
	address = ClientAddress.parse("203.0.113.7") ?? crash "SignIn tests: an address"
	from_client = Req.post("/login").with_client_address(address)
	on = { global: test_rule, per_client: On(test_rule) }
	off = { global: test_rule, per_client: Off }
	limits_for(on, from_client).to_list().len() == 2
		and limits_for(on, Req.post("/login")).to_list().len() == 1
		and limits_for(off, from_client).to_list().len() == 1
}
