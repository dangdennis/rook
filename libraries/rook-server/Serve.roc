import http.Header
import pf.Path
import pf.Server
import pf.Stderr
import pf.Stdout
import pf.UnixTime
import rook.App
import rook.Edge
import rook.Instant
import rook.Layer
import rook.Req
import rook.RoutePath
import rook.Res
import rook.Testing
import Settings

## Serve a Rook app on Rook's web platform.
##
## ```roc
## app [Context, program] {
##     pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-f469251/7rhu4DkuMb9V6ToFvQfHM9cpXhQQuXz9EKGkdC8qZGKo.tar.zst",
##     rook: "../../libraries/rook/main.roc",
##     serve: "../../libraries/rook-server/main.roc",
## }
##
## import pf.Server
## import rook.App
## import rook.Res
## import rook.Route
## import serve.Serve
##
## Context : Serve.Running({})
##
## program = Serve.program({
##     app_name: "app",
##     web: || App.new([Route.get("/").handle(|_| Ok(Res.text("hello")))]),
##     init!: || Ok({}),
##     config!: || Ok(Server.default_config),
## })
## ```
##
## `config!` sets server limits and `init!` opens the resources that handlers share.
## Both run once at startup. A body over the limit gets 413, and one that times out gets
## 408.
Serve :: [].{

	## The compiled handler and the app's state, kept between requests.
	Running(ctx) : { handle! : Req, ctx => Res, context : ctx }

	Program(ctx) : {
		init! : () => Try({ config : Server.Config, context : Running(ctx) }, [Exit(I64)]),
		respond! : Server.Request, Running(ctx) => Try(Server.Outcome, [ServerErr(Str)]),
		shutdown! : Server.ShutdownReason, Running(ctx) => Try({}, [Exit(I64)]),
	}

	## A program behind a reverse proxy, on the port in `PORT`. The app supplies its
	## edge and trust policy through `web`.
	proxy = |{ app_name, default_port, max_body_bytes, web, init! }| Serve.program({
		app_name,
		web,
		config!: || {
			port = Settings.port!("PORT", default_port) ? |InvalidSetting(problem)| Fail(problem)
			Ok(Serve.behind_proxy({ port, max_body_bytes }))
		},
		init!: || init!().map_err(|problem| Fail(problem)),
	})

	## Run `config!`, `init!` and `web` once, in order. `Fail(message)` logs the reason
	## and exits with 1; `Exit(code)` exits silently.
	program : {
		app_name : Str,
		web : () -> App(ctx, err),
		init! : () => Try(ctx, [Exit(I64), Fail(Str)]),
		config! : () => Try(Server.Config, [Exit(I64), Fail(Str)]),
	} -> Program(ctx)
	program = |{ app_name, web, init!, config! }| {
		init!: || {
			stop! = |failure| match failure {
				Exit(code) => Exit(code)
				Fail(message) => {
					Serve.log!("${app_name}: cannot start: ${message}")
					Exit(1)
				}
			}
			config = config!() ? stop!
			context = init!() ? stop!
			handle! = web().handler(log!)
			Ok({ config, context: { handle!, context } })
		},
		respond!: |request, running| respond_with!(running.handle!, request, running.context),
		shutdown!: |_reason, _running| Ok({}),
	}

	## Run tests against initialized state without opening a listener. Exits with 0 on
	## success or 1 on failure.
	##
	## ```roc
	## program = Serve.test_program({ web: || Web.app, init!: Web.init!, tests: Web.tests })
	## ```
	test_program : {
		web : () -> App(ctx, err),
		init! : () => Try(ctx, [Exit(I64)]),
		tests : List(Testing.Test(ctx, err)),
	} -> Program(ctx)
	test_program = |{ web, init!, tests }| {
		init!: || {
			context = init!()?
			summary = Testing.run!(web(), context, tests, print!)
			Err(Exit(if (summary.failed == 0) 0 else 1))
		},
		respond!: |_request, _context| Ok(Server.respond(Res.server_error().to_response())),
		shutdown!: |_reason, _context| Ok({}),
	}

	## Serve directories straight from the platform, with ETags and range requests,
	## before the app: `[{ at: "/assets", dir: "public" }]` serves `public/app.css` at
	## `/assets/app.css`. Paths are relative to the server's working directory.
	static_files : Server.Config, List({ at : RoutePath, dir : Str }) -> Server.Config
	static_files = |config, mounts| {
		roots = mounts.map_with_index(|{ at, dir }, i| (at.to_str(), Server.file_root({ id: "static_${i.to_str()}", path: Path.unix(dir) })))
		config
			.with_file_roots(roots.map(|(_, root)| root))
			.with_native_routes({
				files: roots.map(|(at, root)| Server.static_mount({ at, files: root })),
				liveness: [],
				readiness: [],
			})
	}

	## The edge of the app, logging to standard error. Put it first:
	## `App.with_layer(Serve.edge(Edge.defaults))`.
	edge : Edge.Config -> Layer(ctx, ctx)
	edge = |config| Edge.layer({ log!: Serve.log!, now!: Serve.now! }, config)

	## `edge` for settings that `init!` reads: `Serve.edge_from(|state| state.edge)`.
	edge_from : (ctx -> Edge.Config) -> Layer(ctx, ctx)
	edge_from = |config_of| Edge.layer_from({ log!: Serve.log!, now!: Serve.now! }, config_of)

	now! : () => Instant
	now! = || Instant.from_unix_nanos(UnixTime.now!().nanos_since_epoch())

	## Server settings for an app behind a proxy (Railway, Fly.io, a load balancer),
	## listening on all addresses. Slow clients are cut off after 5 seconds. Shutdown
	## takes up to 40 seconds, so give the proxy a longer drain time.
	##
	## This does not tell the edge which header the proxy sets. Set `proxy` in the
	## `Edge.Config`, or limits per client, such as sign-in limits, do not apply.
	behind_proxy : { port : U16, max_body_bytes : U64 } -> Server.Config
	behind_proxy = |{ port, max_body_bytes }|
		Server.default_config
			.with_listen({ host: "0.0.0.0", port })
			.with_request_body_limit(max_body_bytes)
			.with_timeouts({ header_ms: 5_000, body_idle_ms: 5_000, keep_alive_idle_ms: 60_000, handler_queue_ms: 5_000, response_idle_ms: 30_000 })
			.with_graceful_shutdown({ drain_timeout_ms: 30_000, hook_timeout_ms: 10_000 })

	## A platform request as a Rook request with no body. Its `Host` is the authority
	## that the platform checked; a `Host` header that disagrees is dropped.
	##
	## `program` reads the body too. A server without `App` reads it itself, with its
	## own limit:
	##
	## ```roc
	## req = Serve.stamp!(Serve.head(request))
	## ```
	head : Server.Request -> Req
	head = |request| Req.new(request.method(), target_text(request.target())).with_headers(host_headers(request.headers(), request.authority()))

	## Add the time now and a nonce. Without a nonce, equal requests get the same
	## request id.
	stamp! : Req => Req
	stamp! = |req| {
		now = UnixTime.now!()
		timed = req.with_time(Instant.from_unix_nanos(now.nanos_since_epoch()))
		timed.with_nonce(nonce(timed, now.seconds_since_epoch(), now.subsecond_nanoseconds()))
	}

	log! : Str => {}
	log! = |line| {
		_ = Stderr.line!(line)
		{}
	}
}

print! : Str => {}
print! = |line| {
	_ = Stdout.line!(line)
	{}
}

respond_with! : (Req, ctx => Res), Server.Request, ctx => Try(Server.Outcome, [ServerErr(Str)])
respond_with! = |handle!, request, context|
	match to_req!(request) {
		Ok(req) => Ok(Server.respond(Res.to_response(handle!(req, context))))
		Err(TooLarge) => Ok(Server.respond(Res.too_large().to_response()))
		Err(Timeout) => Ok(Server.respond(Res.text("request body timed out").with_status(408).to_response()))
		Err(BadBody(message)) => Ok(Server.respond(Res.bad_request(message).to_response()))
		Err(Gone(message)) => Err(ServerErr(message))
	}

to_req! : Server.Request => Try(Req, [TooLarge, Timeout, BadBody(Str), Gone(Str)])
to_req! = |request| {
	body =
		match request.body().read_all!() {
			Ok(bytes) => bytes
			Err(RequestBodyErr(TooLarge(_))) => return Err(TooLarge)
			Err(RequestBodyErr(Timeout)) => return Err(Timeout)
			Err(RequestBodyErr(InvalidBody(message))) => return Err(BadBody(message))
			Err(RequestBodyErr(other)) => return Err(Gone(Str.inspect(other)))
		}
	Ok(Serve.stamp!(Serve.head(request).with_body(body)))
}

target_text : Server.Target -> Str
target_text = |target|
	match target {
		Resource({ raw_path, raw_query }) =>
			match raw_query {
				Present(query) => "${raw_path}?${query}"
				Absent => raw_path
			}

		Authority(_) => "/"
		Asterisk => "*"
	}

host_headers : List(Header), [Absent, Present(Server.Authority)] -> List(Header)
host_headers = |headers, authority| {
	is_host = |header| header.name.caseless_ascii_equals("Host")
	match authority {
		Present(known) => {
			host =
				match known.port() {
					Present(port) => "${known.host()}:${port.to_str()}"
					Absent => known.host()
				}
			if headers.count_if(is_host) == 1 and headers.any(|header| is_host(header) and header.value == host) {
				headers
			} else {
				headers.drop_if(is_host).append({ name: "Host", value: host })
			}
		}

		Absent => if (headers.any(is_host)) headers.drop_if(is_host) else headers
	}
}

nonce : Req, I64, U32 -> List(U8)
nonce = |req, seconds, nanosecond| {
	material = "${seconds.to_str()}.${nanosecond.to_str()} ${req.method_str()} ${req.target()} ${req.headers().len().to_str()} ${(req.header("User-Agent") ?? "")}"
	Crypto.SHA256.hash(material.to_utf8()).to_bytes()
}

expect {
	h2 = host_headers([{ name: "accept", value: "*/*" }], Present(Server.Authority.from_host("app.example.com", Bool.True, 8443)))
	ipv6 = host_headers([], Present(Server.Authority.from_host("[::1]", Bool.True, 8000)))
	no_port = host_headers([], Present(Server.Authority.from_host("app.example.com", Bool.False, 0)))
	h2 == [{ name: "accept", value: "*/*" }, { name: "Host", value: "app.example.com:8443" }]
		and ipv6 == [{ name: "Host", value: "[::1]:8000" }]
		and no_port == [{ name: "Host", value: "app.example.com" }]
}

expect {
	sent = [{ name: "host", value: "app.example.com" }, { name: "accept", value: "*/*" }]
	host_headers(sent, Present(Server.Authority.from_host("app.example.com", Bool.False, 0))) == sent
}

expect {
	other = host_headers([{ name: "host", value: "evil.example" }, { name: "accept", value: "*/*" }], Present(Server.Authority.from_host("app.example.com", Bool.False, 0)))
	twice = host_headers([{ name: "Host", value: "app.example.com" }, { name: "Host", value: "app.example.com" }], Present(Server.Authority.from_host("app.example.com", Bool.False, 0)))
	other == [{ name: "accept", value: "*/*" }, { name: "Host", value: "app.example.com" }]
		and twice == [{ name: "Host", value: "app.example.com" }]
}

expect host_headers([{ name: "Host", value: "" }, { name: "accept", value: "*/*" }], Absent) == [{ name: "accept", value: "*/*" }]
expect host_headers([], Absent) == []

expect target_text(Resource({ raw_path: "/a%20b", raw_query: Present("x=1") })) == "/a%20b?x=1"
expect target_text(Resource({ raw_path: "/a", raw_query: Absent })) == "/a" and target_text(Asterisk) == "*"

expect {
	config = Serve.static_files(Server.default_config, [{ at: "/assets", dir: "public" }])
	config.to_host().native_file_routes.map(|route| route.at) == ["/assets"]
}
