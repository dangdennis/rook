app [Context, program] {
	dbos: "../../libraries/rook-dbos/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-6969628/8ebn7wDj6rXGL2K5JKSVKrzzy1h5VNMAj94YECNjKfHu.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
	sql: "../../libraries/rook-sql/main.roc",
}

import dbos.Dbos
import sql.Postgres
import rook.Duration
import rook.JsonValue
import pf.Env
import pf.Server
import pf.Stdout
import http.Response

Context : {}

program = { init!, respond!, shutdown! }

init! : () => Try({ config : Server.Config, context : Context }, [Exit(I64)])
init! = || {
	db = Postgres.open(Duration.seconds(10)) ? |_| Exit(1)
	id = Env.var_str!("ROOK_TEST_ID") ? |_| Exit(1)
	name = match Env.var_str!("ROOK_TEST_WORKFLOW") {
		Ok(value) => value
		Err(_) => "portable_example"
	}
	args = Env.var_str!("ROOK_TEST_ARGS") ?? "[\"O'Brien\"]"
	msg = { workflow_id: id, id: "${id}-message", topic: "ack", payload: "quoted ' value" }
	numbers : Try(List(I64), _)
	numbers = JsonValue.parse_typed(args)
	result = match numbers {
		Ok(values) => submit!(db, { name, queue: "jobs", id, application: Named("rook-test"), args: values }, msg)
		Err(_) => {
			words : List(Str)
			words = JsonValue.parse_typed(args) ? |_| Exit(1)
			submit!(db, { name, queue: "jobs", id, application: Named("rook-test"), args: words }, msg)
		}
	}
	match result {
		Ok(_) => {}
		Err(e) => {
			_ = Stdout.line!(Str.inspect(e))
			return Err(Exit(2))
		}
	}
	Stdout.line!("enqueued and signalled ${id}") ? |_| Exit(1)
	Err(Exit(0))
}

submit! = |db, work, msg|
	if (Env.var_str!("ROOK_DBOS_BATCH") ?? "1") == "1" {
		Dbos.enqueue_and_send!(db, work, msg)
	} else {
		match Dbos.enqueue!(db, work) {
			Ok(_) => Dbos.send!(db, msg)
			Err(e) => Err(e)
		}
	}

respond! : Server.Request, Context => Try(Server.Outcome, [ServerErr(Str)])
respond! = |_, _| Ok(Server.respond(Response.from_status(404)))

shutdown! : Server.ShutdownReason, Context => Try({}, [Exit(I64)])
shutdown! = |_, _| Ok({})
