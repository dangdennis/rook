import rook.ClientAddress
import rook.Codec
import rook.Duration
import rook.Instant
import Token

## Limit failed attempts per client, per account or globally in fixed time windows.
## Storage sees keys only as SHA-256 digests.
##
## Use `SignIn.check!` for passwords. In other flows, call `begin!` before verification
## and finish each allowed attempt once:
##
## ```roc
## window = Duration.minutes(15)
## limits = Throttle.Limits.new(
##     Throttle.per_account(username, { max_failures: 10, window }),
##     [Throttle.global({ max_failures: 50, window })],
## )
## match Throttle.begin!(storage, limits, req.time()?)? {
##     Blocked(wait) => return Ok(Res.too_many_requests(wait))
##     Allowed(attempt) =>
##         match stored.verify!(password) {
##             Err(err) => {
##                 Throttle.finish!(storage, attempt, Cancelled)?
##                 return Err(err)
##             }
##             Ok(Match(verified)) => {
##                 Throttle.finish!(storage, attempt, Succeeded)?
##                 ...
##             }
##             Ok(Mismatch) => {
##                 Throttle.finish!(storage, attempt, Charged)?
##                 ...
##             }
##         }
## }
## ```
Throttle :: [].{

	## One attempt's reservation. `bucket` is a digest, and `slot` adds a unique suffix
	## so another completion cannot free it.
	Slot : { bucket : Str, slot : Str, ends : I64, capacity : I64, clear_local : Bool }
	Outcome : [Charged, Succeeded, Cancelled]

	## `begin!` checks every bucket and reserves all slots or none, atomically. It
	## returns the longest remaining wait in seconds, or zero on admission. Abandoned
	## slots expire with their window.
	Storage := {
		reserve! : { now : I64, slots : List(Slot) } => Try(I64, [Unavailable]),
		finish! : List(Slot), Outcome => Try({}, [Unavailable]),
	}

	## At most `max_failures` in each `window`. Checks in progress count too. A zero
	## maximum still permits one attempt per window.
	Rule : { max_failures : U64, window : Duration }

	## One limit. Its scope decides what `Succeeded` clears.
	Limit :: { key : Str, scope : [Client, Account, Global], max_failures : U64, window_seconds : I64 }

	## One limit or more, so a check with no limit does not compile.
	Limits :: { first : Limit, more : List(Limit) }.{
		new : Limit, List(Limit) -> Limits
		new = |first, more| Limits.{ first, more }

		to_list : Limits -> List(Limit)
		to_list = |limits| [limits.first].concat(limits.more)
	}

	## An attempt that `begin!` allowed, for `finish!`.
	Attempt :: { slots : List(Slot) }

	## Count one client's failures, by `req.client_address()`: an IPv4 address,
	## or an IPv6 /64 network (see `ClientAddress.network`).
	per_client : ClientAddress, Rule -> Limit
	per_client = |address, rule| limit(Client, address.network(), rule)

	## Count one account's failures from all clients, by its canonical name.
	per_account : Str, Rule -> Limit
	per_account = |account, rule| limit(Account, account, rule)

	## Count all clients' failures. `Succeeded` does not clear it, so one valid login
	## cannot reset it.
	global : Rule -> Limit
	global = |rule| limit(Global, "", rule)

	## Reserve capacity before verification. Always finish an allowed attempt, with
	## `Cancelled` when the provider is unavailable.
	begin! : Storage, Limits, Instant => Try([Allowed(Attempt), Blocked(Duration)], [Unavailable])
	begin! = |storage, wanted, now| {
		at = clock(now)?
		id = Token.new!()?.digest()
		slots = wanted.to_list().map(
			|l| {
				bucket = digest(l.key)
				{ bucket, slot: "${bucket}:${id}", ends: window_end(l, at), capacity: capacity(l), clear_local: clears_on_success(l) }
			},
		)
		reserve! = storage.reserve!
		wait = reserve!({ now: at, slots })?
		if wait < 0 {
			return Err(Unavailable)
		}
		Ok(if (wait == 0) Allowed(Attempt.{ slots }) else Blocked(Duration.seconds(wait)))
	}

	## `Charged` records a failure, `Succeeded` clears the client's and account's
	## failures, and `Cancelled` releases the slot without recording a guess.
	finish! : Storage, Attempt, Outcome => Try({}, [Unavailable])
	finish! = |storage, attempt, outcome| {
		complete! = storage.finish!
		complete!(attempt.slots, outcome)
	}
}

limit : [Client, Account, Global], Str, Throttle.Rule -> Throttle.Limit
limit = |scope, value, rule| {
	seconds = rule.window.to_seconds_rounded_up()
	window_seconds = if (seconds < 1) 1 else seconds
	name = match scope {
		Client => "client"
		Account => "account"
		Global => "global"
	}
	key = "${name}/${window_seconds.to_str()}/${value}"
	Throttle.Limit.{ key, scope, max_failures: rule.max_failures, window_seconds }
}

clears_on_success : Throttle.Limit -> Bool
clears_on_success = |l|
	match l.scope {
		Global => False
		Client | Account => True
	}

clock : Instant -> Try(I64, [Unavailable])
clock = |now| {
	seconds = now.to_unix_seconds()
	if (seconds > 0) Ok(seconds) else Err(Unavailable)
}

digest : Str -> Str
digest = |key| Codec.sha256_hex(key.to_utf8())

window_end : Throttle.Limit, I64 -> I64
window_end = |l, now| (now // l.window_seconds + 1) * l.window_seconds

capacity : Throttle.Limit -> I64
capacity = |l| l.max_failures.max(1).min(9_223_372_036_854_775_807).to_i64_wrap()

test_rule : Throttle.Rule
test_rule = { max_failures: 3, window: Duration.minutes(15) }

test_address : Str -> ClientAddress
test_address = |ip|
	match ClientAddress.parse(ip) {
		Ok(address) => address
		Err(InvalidClientAddress) => crash "not an address: ${ip}"
	}

expect window_end(Throttle.global(test_rule), 1000) == 1800
expect window_end(Throttle.global(test_rule), 1799) == 1800
expect window_end(Throttle.global(test_rule), 1800) == 2700
expect window_end(Throttle.global({ max_failures: 3, window: Duration.zero }), 5) == 6
expect window_end(Throttle.global({ max_failures: 3, window: Duration.millis(-5) }), 5) == 6
expect capacity(Throttle.global({ max_failures: 0, window: Duration.minutes(15) })) == 1
expect capacity(Throttle.global(test_rule)) == 3
expect capacity(Throttle.global({ max_failures: 18_446_744_073_709_551_615, window: Duration.minutes(15) })) == 9_223_372_036_854_775_807

expect window_end(Throttle.global({ max_failures: 3, window: Duration.millis(1_500) }), 5) == 6
expect window_end(Throttle.global({ max_failures: 3, window: Duration.millis(1_500) }), 6) == 8
expect Throttle.global({ max_failures: 3, window: Duration.millis(1_500) }).key != Throttle.global({ max_failures: 3, window: Duration.seconds(1) }).key
expect Throttle.global({ max_failures: 3, window: Duration.millis(1_500) }).key == Throttle.global({ max_failures: 3, window: Duration.seconds(2) }).key

expect {
	keys = [
		Throttle.per_client(test_address("203.0.113.7"), test_rule),
		Throttle.per_account("203.0.113.7", test_rule),
		Throttle.global(test_rule),
		Throttle.global({ max_failures: 3, window: Duration.hours(1) }),
		Throttle.per_account("", test_rule),
	].map(|l| digest(l.key))
	keys.all(|k| keys.keep_if(|other| other == k).len() == 1)
}

expect Throttle.per_client(test_address("2001:db8:1:2::1"), test_rule).key == Throttle.per_client(test_address("2001:db8:1:2:a:b:c:d"), test_rule).key
expect Throttle.per_client(test_address("2001:db8:1:2::1"), test_rule).key != Throttle.per_client(test_address("2001:db8:1:3::1"), test_rule).key

expect Throttle.per_account("reader", test_rule).key == Throttle.per_account("reader", { max_failures: 9, window: Duration.seconds(900) }).key

expect [Throttle.global(test_rule), Throttle.per_client(test_address("203.0.113.7"), test_rule), Throttle.per_account("reader", test_rule)].map(clears_on_success) == [False, True, True]

expect clock(Instant.from_unix_seconds(1_700_000_000)) == Ok(1_700_000_000)
expect clock(Instant.from_unix_seconds(0)) == Err(Unavailable) and clock(Instant.from_unix_millis(-1)) == Err(Unavailable)

expect {
	keys = Throttle.Limits.new(Throttle.global(test_rule), [Throttle.per_account("reader", test_rule), Throttle.per_client(test_address("203.0.113.7"), test_rule)]).to_list().map(|l| l.key)
	keys == [Throttle.global(test_rule).key, Throttle.per_account("reader", test_rule).key, Throttle.per_client(test_address("203.0.113.7"), test_rule).key]
}

expect Throttle.Limits.new(Throttle.global(test_rule), []).to_list().map(|l| l.key) == [Throttle.global(test_rule).key]
