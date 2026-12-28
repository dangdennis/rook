app [Context, program] {
	host: "../../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	jobs: "../../libraries/rook-jobs/main.roc",
	log: "../../libraries/rook-log/main.roc",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-f469251/7rhu4DkuMb9V6ToFvQfHM9cpXhQQuXz9EKGkdC8qZGKo.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
	sql: "../../libraries/rook-sql/main.roc",
}

import host.Serve
import pf.Env
import pf.Server
import pf.Sleep
import pf.Sqlite
import pf.Sse
import pf.Stdout
import pf.UnixTime
import log.Log
import rook.Decimal
import rook.Duration
import rook.Edge
import rook.Middleware
import rook.Route
import rook.Req
import rook.Identity
import rook.Inertia
import rook.Res
import rook.PathSegment
import rook.Slug
import host.Credentials
import host.Local
import host.Settings
import sql.SQLite
import jobs.Jobs
import jobs.Runner
import Store
import Views
import Live

Handler : Req, {} => Try(Command, Route.Errors([]))

Context : {
	db : Sqlite.Db,
	users : Identity.Registry,
	runner : [On(Runner), Off],
	routes : Route.Table(Handler),
	inertia : Bool,
	defer_events : Bool,
	ssr : Bool,
}

program = { init!, respond!, shutdown! }

jobs = { ..Runner.defaults, lease: Duration.seconds(30) }

init! = || {
	db = SQLite.open!(Env.var_str!("ROOK_DB") ?? "order-workflow.sqlite", Wal) ? |_| Exit(1.I64)
	Store.migrate!(db) ? |_| Exit(2.I64)
	mode = Env.var_str!("ROOK_MODE") ?? "web"
	if mode == "status" or mode == "retry" {
		id = Env.var_str!("ROOK_RUN") ? |_| Exit(11.I64)
		job = Jobs.Id.parse(id) ? |_| Exit(11.I64)
		seen = match Jobs.find!(db, job) ? |_| Exit(12.I64) {
			Found(info) => info
			Missing => return Err(Exit(13.I64))
		}
		if mode == "status" {
			waiting = match seen.waiting {
				Ready => "ready"
				For(signal) => "signal ${signal.to_str()}"
			}
			error = match seen.error {
				Some(text) => text
				None => ""
			}
			shown = {
				id: seen.id.to_str(),
				trace: seen.trace,
				stage: seen.stage.to_str(),
				input: seen.input,
				state: Jobs.state_name(seen.state),
				attempt: seen.attempt,
				available: seen.available.to_unix_millis(),
				waiting,
				error,
				created: seen.created.to_unix_millis(),
				updated: seen.updated.to_unix_millis(),
			}
			_ = Stdout.line!(Json.to_str(shown)) ? |_| Exit(14.I64)
		} else {
			changed = Jobs.retry!(db, job) ? |_| Exit(16.I64)
			if !changed {
				return Err(Exit(15.I64))
			}
		}
		return Err(Exit(0.I64))
	}
	if mode == "work" or mode == "once" {
		work!(db, mode)?
		return Err(Exit(0.I64))
	}
	if mode != "web" {
		return Err(Exit(6.I64))
	}
	registry = match Credentials.load!() {
		Ok(principals) => principals
		Err(Missing) => {
			token = Settings.read!("ROOK_WRITE_TOKEN") ? |_| cannot_start!("set ROOK_PRINCIPALS, or ROOK_WRITE_TOKEN for one owner")
			Identity.registry([{ owner: "default", token }]) ? |_| cannot_start!("ROOK_WRITE_TOKEN must have at least 24 bytes")
		}

		Err(InvalidSetting(message)) => return Err(cannot_start!(message))
	}
	config = Local.config!() ? |failure| match failure {
		Exit(code) => Exit(code)
		Fail(message) => cannot_start!(message)
	}
	inertia = (Env.var_str!("ROOK_VIEW") ?? "template") == "inertia"
	actual = if inertia {
		dir = Env.var_str!("ROOK_ASSETS") ? |_| Exit(9.I64)
		Serve.static_files(config, [{ at: "/assets", dir }])
	} else config
	runner = if (Env.var_str!("ROOK_RUNNER") ?? "") == "off" {
		Off
	} else {
		On(Runner.start!(jobs) ? |_| Exit(10.I64))
	}
	context = {
		db,
		users: registry,
		runner,
		routes: order_routes,
		inertia,
		defer_events: (Env.var_str!("ROOK_DEFER_EVENTS") ?? "") == "1",
		ssr: (Env.var_str!("ROOK_REACT_SSR") ?? "") == "1",
	}
	Ok({ config: actual, context })
}

step! : Jobs.Job => Jobs.Step
step! = |job| {
	_ = Stdout.line!(job_event("claimed", job).line(Json))
	next = match job.stage {
		"reserve" => Continue("confirm")
		"confirm" => Complete
		_ => Fail("unknown stage ${job.stage.to_str()}")
	}
	Store.step(job, next, Jobs.now!())
}

ran! : [Ran(Jobs.Job, Jobs.Outcome), Idle] => {}
ran! = |result| match result {
	Ran(job, Committed) => {
		_ = Stdout.line!(job_event("checkpoint", job).line(Json))
	}
	Ran(job, LostLease) => {
		_ = Stdout.line!(job_event("lost_lease", job).line(Json))
	}
	Idle => {}
}

work! : Sqlite.Db, Str => Try({}, [Exit(I64)])
work! = |db, mode| {
	idle = U64.from_str(Env.var_str!("ROOK_POLL_MS") ?? "250") ? |_| Exit(10.I64)
	if idle == 0 or idle > 5000 {
		return Err(Exit(10.I64))
	}
	var $running = True
	while $running {
		match Runner.step!(jobs, db, Jobs.now!, step!) {
			Ok(Idle) => if (mode == "work") Sleep.millis!(idle) else {}
			Ok(result) => ran!(result)
			Err(e) => {
				_ = Stdout.line!(Log.event("queue.error").field("error_code", Text(error_code(e))).line(Json))
				if mode == "once" or e != Busy {
					return Err(Exit(5.I64))
				}
				Sleep.millis!(idle)
			}
		}
		$running = mode == "work"
	}
	Ok({})
}

job_event : Str, Jobs.Job -> Log
job_event = |name, job| Log.event(name)
	.field("trace_id", Text(job.trace))
	.field("run", Text(job.id.to_str()))
	.field("step", Text(job.stage.to_str()))
	.field("attempt", Number(job.attempt.to_i128()))
	.field("generation", Number(job.generation.to_i128()))

error_code : Jobs.Error -> Str
error_code = |e| match e {
	Invalid => "invalid"
	Busy => "busy"
	Storage(_) => "storage"
}

ShopId :: { value : PathSegment }.{
	codec : Route.PathCodec(ShopId)
	codec = Route.text.map({ wrap: |value| ShopId.{ value }, unwrap: |id| id.value })

	parser_for = codec.parser()

	encoder_for = codec.encoder()

	text : ShopId -> Str
	text = |id| id.value.to_str()
}

OrderId :: { value : Slug }.{
	codec : Route.PathCodec(OrderId)
	codec = Route.slug.map({ wrap: |value| OrderId.{ value }, unwrap: |id| id.value })

	parser_for = codec.parser()

	encoder_for = codec.encoder()

	text : OrderId -> Str
	text = |id| id.value.to_str()
}

order = Route.get("/orders").capture_with("id", OrderId.codec)

ShopOrder : { shop : ShopId, order : OrderId }

shop_order : Route.Endpoint(ShopOrder)
shop_order = Route.get("/shops/:shop/orders/:order").params({ shop: ShopId.codec, order: OrderId.codec })

order_routes = Route.router([
	order.handle(|i| Ok(Show(i.params.text()))),
	order.path("/events").handle(|i| Ok(Follow(i.params.text()))),
	Route.post("/orders").capture_with("id", OrderId.codec).handle(|i| Ok(Submit(i.params.text()))),
	shop_order.handle(|i| Ok(ShopShow(i.params))),
])

Command : [Show(Str), Follow(Str), Submit(Str), ShopShow(ShopOrder)]

respond! = |request, ctx| {
	req = Serve.stamp!(Serve.head(request))
	if req.path() == Runner.path {
		return Ok(Server.respond(background!(request, ctx).add_header("Cache-Control", "no-store").to_response()))
	}
	edge! = |handle!| Ok(Server.respond(Edge.respond!({ log!: Serve.log!, now!: Serve.now! }, Edge.defaults, req, handle!).to_response()))
	match admit!(req, ctx) {
		Ok({ command: Follow(id), principal }) =>
			match follow!(req, ctx, principal, id) {
				Ok(events) => Ok(Server.stream(events))
				Err(Refused(res)) => edge!(|_| res)
			}

		Ok({ command, principal }) => edge!(|prepared| answer!(prepared, ctx, principal.owner(), command))
		Err(Refused(res)) => edge!(|_| res)
	}
}

admit! : Req, Context => Try({ command : Command, principal : Identity.Principal }, [Refused(Res)])
admit! = |req, ctx| {
	if !Middleware.host_allowed(Middleware.local_hosts, req) {
		return Err(Refused(Res.bad_request("unknown host")))
	}
	match ctx.routes.find(req.method(), req.path()) {
		Matched({ handler, params, .. }) => {
			principal = Identity.authenticate(ctx.users, req) ? |_| Refused(Identity.unauthorized("Orders"))
			command = handler(req.with_params(params), {}) ? |_| Refused(Res.bad_request("Invalid shop or order"))
			Ok({ command, principal })
		}

		MethodNotAllowed(methods) => Err(Refused(Res.method_not_allowed(methods)))
		NotFound => Err(Refused(Res.new(404)))
	}
}

follow! : Req, Context, Identity.Principal, Str => Try(Sse.Source, [Refused(Res)])
follow! = |req, ctx, principal, id| {
	visible =
		match Store.visible!(ctx.db, { owner: principal.owner(), order: id }) {
			Ok(found) => found
			Err(_) => return Err(Refused(failed!("Read failed")))
		}
	if !visible {
		return Err(Refused(Res.not_found()))
	}
	cursor = match req.header_all("Last-Event-ID") {
		[] => -1.I64
		[value] => Decimal.i64(value) ? |_| Refused(Res.bad_request("Invalid event cursor"))
		_ => return Err(Refused(Res.bad_request("Duplicate event cursor")))
	}
	if cursor < -1 {
		return Err(Refused(Res.bad_request("Invalid event cursor")))
	}
	Ok(Live.stream!(ctx.db, principal, id, cursor))
}

answer! : Req, Context, Str, Command => Res
answer! = |req, ctx, owner, command|
	match page!(req, ctx, owner, command) {
		Ok(res) => res
		Err(ServerErr(message)) => failed!(message)
	}

cannot_start! : Str => [Exit(I64)]
cannot_start! = |message| {
	Serve.log!("order-workflow: cannot start: ${message}")
	Exit(1)
}

failed! : Str => Res
failed! = |message| {
	Serve.log!("order-workflow: ${message}")
	Res.server_error()
}

page! : Req, Context, Str, Command => Try(Res, [ServerErr(Str)])
page! = |req, ctx, owner, command|
	match command {
		Follow(_) => Ok(Res.not_found())
		ShopShow(location) => {
			if location.shop.text() != owner {
				Ok(Res.not_found())
			} else {
				id = location.order.text()
				history = Store.events!(ctx.db, { owner, order: id }) ?? (return Ok(Res.server_error()))
				if history.is_empty() {
					Ok(Res.not_found())
				} else {
					Ok(Res.json({ id, events: history }).add_header("Cache-Control", "private, no-store"))
				}
			}
		}

		Submit(id) => {
			start = UnixTime.now!().nanos_since_epoch()
			saved = Store.submit!(ctx.db, { owner, order: id }, Jobs.now!()) ? |_| ServerErr("Submission failed")
			Jobs.wake!()
			trace = match saved {
				[row] => row.trace
				[] => return Ok(Res.new(404))
				_ => return Err(ServerErr("Missing trace"))
			}
			elapsed = UnixTime.now!().nanos_since_epoch() - start
			event = Log.event("order.accepted")
				.field("run", Text(id))
				.field("trace_id", Text(trace))
				.field("db_ns", Number(elapsed))
			_ = Stdout.line!(event.line(Json))

			Ok(Res.json({ run: id, trace_id: trace }).add_header("X-Trace-Id", trace).with_status(202).add_header("Location", "/orders/${id}"))
		}

		Show(id) => {
			mode = if (ctx.inertia) Inertia.mode(Views.orders, req) else Template
			partial = mode == Visit and Inertia.partial(req, Views.show(id, {}))
			need_events = !partial or Inertia.wants(req, Views.show(id, {}), "events")
			defer = ctx.defer_events and !partial and (mode == Shell or mode == Visit)
			if (partial and !need_events) or defer {
				visible = Store.visible!(ctx.db, { owner, order: id }) ? |_| ServerErr("Read failed")
				if !visible {
					Ok(Res.not_found())
				} else if defer {
					Ok(Views.deferred!(id, mode, ctx.ssr))
				} else {
					Ok(Views.summary(id))
				}
			} else {
				history = Store.events!(ctx.db, { owner, order: id }) ? |_| ServerErr("Read failed")
				if history.is_empty() {
					Ok(Res.not_found())
				} else {
					Ok(Views.page!(id, history, mode, ctx.ssr))
				}
			}
		}
	}

shutdown! = |_reason, _ctx| Ok({})

background! : Server.Request, Context => Res
background! = |request, ctx| {
	call = Req.post(Runner.path).with_headers(request.headers())
	match ctx.runner {
		On(runner) if runner.allows(call) and request.method() != POST => Res.method_not_allowed(["POST"])
		On(runner) =>
			match runner.work!(call, ctx.db, step!) {
				Ok(_) => Res.no_content()
				Err(NotAllowed) => Res.new(404)
				Err(_) => Res.new(503)
			}
		Off => Res.new(404)
	}
}
