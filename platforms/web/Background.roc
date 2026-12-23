import Host

## Work that runs inside the server without a request from outside.
##
## Roc code runs only when the host calls it, so the host does the calling:
## after the listener is bound it sends `POST <path>` to it over loopback on
## a fixed interval, one request at a time, carrying a secret that only this
## process knows. The request is an ordinary one. It takes a handler slot,
## appears in the access log and is drained at shutdown.
Background :: [].{

	## The request header that carries the secret.
	header : Str
	header = "X-Rook-Background"

	## Register the path and interval. Call once from `init!`. Returns the
	## secret: keep it in the context and answer the path only to a request
	## whose header equals it, compared in constant time. The path may hold
	## letters, digits, `/`, `-`, `_` and `.`, and the interval must be
	## between 100 ms and one day.
	##
	## The next call starts one interval after the previous one began, or
	## as soon as it has ended if it took longer. A call has no deadline.
	start! : { path : Str, every_ms : U64 } => Try(Str, [Invalid, AlreadyStarted, Unavailable])
	start! = |{ path, every_ms }| {
		result = Host.background_start!(path, every_ms)
		if result.starts_with("ok:") {
			Ok(result.drop_prefix("ok:"))
		} else {
			match result {
				"Invalid" => Err(Invalid)
				"AlreadyStarted" => Err(AlreadyStarted)
				_ => Err(Unavailable)
			}
		}
	}

	## Ask for a call now rather than at the next interval: after queueing
	## work, or from a call that left work behind. Wakes made while a call
	## runs become one call as soon as it ends, and the interval starts again
	## from that call. Before `start!`, or without it, nothing happens.
	wake! : () => {}
	wake! = || Host.background_wake!()
}
