app [Context, program] {
	host: "../../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	jobs: "../../libraries/rook-jobs/main.roc",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-8f3ba9a/2QhQNqXrK8wxEEnxsGZ4aeu8xvYHjy7nh3hKm6K61z5P.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
	sql: "../../libraries/rook-sql/main.roc",
}

import pf.Server
import rook.Csp
import rook.Decimal
import rook.Edge
import rook.Middleware
import rook.PathSegment
import rook.Req
import rook.Route
import rook.Res
import host.Local
import host.Serve
import jobs.Ledger
import sql.Database
import Store

Command : [Show(Str), Increment(Ledger.Key)]

Handler : Req, {} => Try(Command, Route.Errors([]))

Context : { db : Database.Connection, routes : Route.Table(Handler) }

program = { init!, respond!, shutdown! }

init! = || {
	db = Database.open!("counter.sqlite") ? |_| Exit(1.I64)
	Store.migrate!(db) ? |_| Exit(2.I64)
	config = Local.config!()?
	Ok({ config, context: { db, routes: counter_routes } })
}

increment : Route.Endpoint({ name : PathSegment, key : PathSegment })
increment = Route.post("/counters/:name/increments/:key").params({ name: Route.text, key: Route.text })

counter_routes = Route.router([
	Route.get("/counters").capture_with("name", Route.text).handle(|i| Ok(Show(i.params.to_str()))),
	increment.handle(|i| Ok(Increment({ run: i.params.name.to_str(), step: i.params.key.to_str() }))),
])

edge : Edge.Config
edge = { ..Edge.defaults, security: { ..Middleware.security_defaults, content_security_policy: policy, referrer_policy: NoReferrer } }

policy : Csp
policy = Csp.empty.default_src(["'none'"]).frame_ancestors(["'none'"]).base_uri(["'none'"]).form_action(["'none'"])

respond! = |request, ctx| {
	req = Serve.stamp!(Serve.head(request))
	res = Edge.respond!({ log!: Serve.log!, now!: Serve.now! }, edge, req, |prepared| answer!(request, prepared, ctx))
	Ok(Server.respond(res.default_header("Cache-Control", "no-cache").to_response()))
}

answer! : Server.Request, Req, Context => Res
answer! = |request, req, ctx|
	if !Middleware.host_allowed(Middleware.local_hosts, req) {
		Res.bad_request("unknown host")
	} else {
		match dispatch!(request, req, ctx) {
			Ok(res) => res
			Err(ServerErr(message)) => {
				Serve.log!("counter: ${message}")
				Res.server_error()
			}
		}
	}

dispatch! : Server.Request, Req, Context => Try(Res, [ServerErr(Str)])
dispatch! = |request, req, { db, routes }| {
	command = match routes.find(request.method(), req.path()) {
		Matched({ handler, params, .. }) => handler(req.with_params(params), {}) ?? (return Ok(Res.bad_request("Invalid counter path")))
		MethodNotAllowed(methods) => return Ok(Res.method_not_allowed(methods))
		NotFound => return Ok(Res.text("Not found").with_status(404))
	}
	response = match command {
		Show(name) => {
			rows = Store.read!(db, name) ? |_| ServerErr("Counter read failed")
			match rows {
				[row, ..] => Res.text(row.value.to_str())
				[] => Res.text("Unknown counter").with_status(404)
			}
		}
		Increment(key) => {
			bytes = match request.body().with_limit(32).read_all!() {
				Ok(body) => body
				Err(_) => return Ok(Res.text("Body limit is 32 bytes").with_status(413))
			}
			amount = match Decimal.i64(Str.from_utf8_lossy(bytes)) {
				Ok(n) if n >= 1 and n <= 1000 => n
				_ => return Ok(Res.unprocessable("Expected an integer from 1 to 1000"))
			}
			completion = Store.increment!(db, key, amount) ? |_| ServerErr("Counter transaction failed")
			match completion {
				Applied(value) => Res.text(value).with_status(201)
				Replayed(value) => Res.text(value)
				InputConflict => Res.text("Key already used with another input").with_status(409)
				InvalidKey => Res.text("Invalid key").with_status(422)
			}
		}
	}
	Ok(response)
}

shutdown! = |_reason, _context| Ok({})
