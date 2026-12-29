app [Context, program] {
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-8f3ba9a/2QhQNqXrK8wxEEnxsGZ4aeu8xvYHjy7nh3hKm6K61z5P.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
}

import pf.Dbos
import pf.Env
import pf.Server
import pf.Stdout
import http.Response
import Jobs

Context : {}

program = { init!, respond!, shutdown! }

init! : () => Try({ config : Server.Config, context : Context }, [Exit(I64)])
init! = || {
	id = Env.var_str!("ROOK_DBOS_ID") ? |_| Exit(1)
	mode = Env.var_str!("ROOK_DBOS_PROBE") ? |_| Exit(1)
	result = match mode {
		"enqueue" => {
			value = U64.from_str(Env.var_str!("ROOK_DBOS_VALUE") ?? "7") ? |_| Exit(1)
			Jobs.echo!(id, value).map_ok(
				|returned_id| if returned_id == id {
					"enqueued"
				} else {
					"unexpected id"
				},
			)
		}
		"send" => Dbos.send!({ workflow_id: id, id: "${id}-ack", topic: "ack" }, Env.var_str!("ROOK_DBOS_ACK") ?? "received").map_ok(|_| "sent")
		"status" => Dbos.status!(id).map_ok(|status| Str.inspect(status))
		_ => return Err(Exit(1))
	}
	value = result ? |error| {
		_ = Stdout.line!(Str.inspect(error))
		Exit(2.I64)
	}
	Stdout.line!(value) ? |_| Exit(3)
	Err(Exit(0))
}

respond! : Server.Request, Context => Try(Server.Outcome, [ServerErr(Str)])
respond! = |_, _| Ok(Server.respond(Response.from_status(404)))

shutdown! : Server.ShutdownReason, Context => Try({}, [Exit(I64)])
shutdown! = |_, _| Ok({})
