import ClientAddress
import Csp
import Duration
import HeaderName
import Instant
import Layer
import Middleware
import Origin
import PathPrefix
import Req
import Res

## The security that every app needs at its edge, in one layer. For each request it:
##
## 1. sets the request id from a valid `X-Request-Id`, or makes one, and returns it in
## the response;
## 2. records the client address from the header that `proxy` names;
## 3. refuses a write that another site started (see `refuses`) with 403;
## 4. adds the `security` headers, keeping any that the app set;
## 5. sends `Cache-Control: no-store` with errors that set none, and adds `Vary: Cookie`
## when a request with a cookie gets a cacheable response;
## 6. logs the method, route pattern, status, request id and duration, but never path
## values, the query or headers.
##
## Put it first, so that it sees every request:
##
## ```roc
## web = App.new(actions) |> App.with_layer(Serve.edge(Edge.defaults).then(Csrf.middleware(|ctx| ctx.csrf)))
## ```
##
## For settings read at startup, use `Serve.edge_from(|ctx| ctx.edge)`. A server without
## `App` calls `respond!`.
Edge :: [].{

	## What the edge does for a site:
	##
	## - `origins`: who may send writes. With none, the site's origin is the request's
	##   `Host`; name the origins when a proxy changes `Host`.
	## - `proxy`: the header that holds the client address. Name one only if your proxy
	##   sets it, because a client can send any header.
	## - `exempt`: path prefixes that other sites may write to, such as a webhook at
	##   `/hooks`. The other checks still apply.
	## - `security`: the security headers, with the content security policy.
	## - `log_format`: `Json` (one object per line) or `Text`.
	Config : {
		origins : List(Origin),
		proxy : ClientAddress.Proxy,
		exempt : List(PathPrefix),
		security : Middleware.SecurityConfig,
		log_format : [Json, Text],
	}

	## The request's host as the origin, no proxy, no exemptions,
	## `Middleware.security_defaults` and JSON logs.
	defaults : Config
	defaults = {
		origins: [],
		proxy: NoProxy,
		exempt: [],
		security: Middleware.security_defaults,
		log_format: Json,
	}

	## Where log lines go, and the clock that times requests.
	Effects : { log! : Str => {}, now! : () => Instant }

	## The edge for settings known when the app is built.
	layer : Effects, Config -> Layer(ctx, ctx)
	layer = |effects, config| {
		headers = Middleware.security_header_list(config.security)
		Layer.new(|next!| |req, ctx| run!(effects, config, headers, next!, req, ctx))
	}

	## The edge for settings kept in the context.
	layer_from : Effects, (ctx -> Config) -> Layer(ctx, ctx)
	layer_from = |effects, config_of| Layer.new(
		|next!| |req, ctx| {
			config = config_of(ctx)
			run!(effects, config, Middleware.security_header_list(config.security), next!, req, ctx)
		},
	)

	## Answer one request through the edge, for a server that has no `App`. In
	## rook-server:
	##
	## ```roc
	## respond! = |request, db| {
	##     req = Serve.stamp!(Serve.head(request))
	##     effects = { log!: Serve.log!, now!: Serve.now! }
	##     res = Edge.respond!(effects, Edge.defaults, req, |prepared| answer!(prepared, db))
	##     Ok(Server.respond(res.to_response()))
	## }
	## ```
	respond! : Effects, Config, Req, (Req => Res) => Res
	respond! = |effects, config, req, handle!| {
		headers = Middleware.security_header_list(config.security)
		run!(effects, config, headers, |prepared, _| handle!(prepared), req, {})
	}

	## Whether a request is a write that another site started. It applies to unsafe
	## methods outside `exempt`, and refuses:
	##
	## - a `Sec-Fetch-Site` other than `same-origin` or `none`;
	## - an `Origin` that is not in `origins` or, when that is empty, does not match the
	##   request's host; also `null` and repeated headers.
	##
	## A request with neither header passes: browsers send one with every write, and
	## command-line clients send none.
	refuses : Config, Req -> Bool
	refuses = |config, req| {
		exempt = config.exempt.any(|prefix| prefix.covers(req.path()))
		if Middleware.is_safe_method(req) or exempt {
			Bool.False
		} else {
			Middleware.is_cross_site(config.origins, req)
		}
	}
}

run! : Edge.Effects, Edge.Config, List((HeaderName, Str)), (Req, ctx => Res), Req, ctx => Res
run! = |effects, config, headers, next!, req, ctx| {
	started = (effects.now!)()
	prepared = prepare(config, req)
	answer = if (Edge.refuses(config, prepared)) Res.forbidden() else next!(prepared, ctx)
	res = complete(headers, prepared, answer)
	finished = (effects.now!)()
	duration = Timed({ started, finished })
	(effects.log!)(Middleware.access_line(prepared, res, duration, config.log_format))
	res
}

prepare : Edge.Config, Req -> Req
prepare = |config, req| {
	identified = req.with_request_id(Middleware.request_id_for(req, "X-Request-Id"))
	match ClientAddress.from_headers(req.headers(), config.proxy) {
		Ok(address) => identified.with_client_address(address)
		Err(Missing) => identified
	}
}

finish : Edge.Config, Req, Res -> Res
finish = |config, req, res| complete(Middleware.security_header_list(config.security), req, res)

complete : List((HeaderName, Str)), Req, Res -> Res
complete = |headers, req, res| {
	identified =
		match req.request_id() {
			Ok(id) => res.default_header("X-Request-Id", id)
			Err(_) => res
		}
	secured = identified.default_headers(headers)
	# An error page may name the request, so a cache must not keep it
	# unless the app chose a Cache-Control itself.
	is_error = secured.status().to_u16() >= 400
	stored =
		if is_error and secured.header("Cache-Control").is_err() {
			secured.set_header("Cache-Control", "no-store")
		} else {
			secured
		}
	cacheable = !Middleware.is_no_store(stored) and !Middleware.is_private(stored)
	if (cacheable and req.header("Cookie").is_ok()) stored.add_vary("Cookie") else stored
}

site : Edge.Config
site = { ..Edge.defaults, origins: ["https://app.example.com"], exempt: ["/hooks"] }

form_post : List((Str, Str)) -> Req
form_post = |headers| Req.post("/notes").with_form([("title", "x")]).with_headers(headers.map(|(name, value)| { name, value }))

expect !Edge.refuses(Edge.defaults, form_post([("Host", "app.example"), ("Sec-Fetch-Site", "same-origin")]))
expect !Edge.refuses(Edge.defaults, form_post([("Host", "app.example"), ("Sec-Fetch-Site", " None ")]))
expect !Edge.refuses(Edge.defaults, form_post([("Host", "app.example")]))
expect !Edge.refuses(Edge.defaults, Req.post("/x").with_json({ a: 1.U8 }))

expect Edge.refuses(Edge.defaults, form_post([("Host", "app.example"), ("Sec-Fetch-Site", "cross-site")]))
expect Edge.refuses(Edge.defaults, form_post([("Sec-Fetch-Site", "same-origin"), ("sec-fetch-site", "cross-site")]))
expect Edge.refuses(Edge.defaults, form_post([("Host", "app.example"), ("host", "other.example"), ("Origin", "https://app.example")]))
expect Edge.refuses(Edge.defaults, form_post([("Host", "app.example"), ("Sec-Fetch-Site", "same-site")]))
expect Edge.refuses(Edge.defaults, Req.delete("/notes/1").with_header("Sec-Fetch-Site", "cross-site"))
expect Edge.refuses(Edge.defaults, Req.post("/x").with_json({ a: 1.U8 }).with_header("Sec-Fetch-Site", "cross-site"))

expect !Edge.refuses(Edge.defaults, form_post([("Host", "app.example"), ("Origin", "https://app.example")]))
expect !Edge.refuses(Edge.defaults, form_post([("Host", "127.0.0.1:8000"), ("Origin", "http://127.0.0.1:8000")]))
expect !Edge.refuses(Edge.defaults, form_post([("Host", "App.Example:443"), ("Origin", "https://app.example")]))
expect Edge.refuses(Edge.defaults, form_post([("Host", "app.example"), ("Origin", "https://evil.example")]))
expect Edge.refuses(Edge.defaults, form_post([("Host", "127.0.0.1:8000"), ("Origin", "http://127.0.0.1:8001")]))
expect Edge.refuses(Edge.defaults, form_post([("Origin", "https://app.example")]))
expect Edge.refuses(Edge.defaults, form_post([("Host", "app.example"), ("Origin", "null")]))
expect Edge.refuses(Edge.defaults, form_post([("Host", "app.example"), ("Origin", "https://app.example"), ("Origin", "https://app.example")]))

expect Edge.refuses(Edge.defaults, form_post([("Host", "app.example"), ("Sec-Fetch-Site", "same-origin"), ("Origin", "https://evil.example")]))

expect !Edge.refuses(site, form_post([("Host", "internal:8080"), ("Origin", "https://app.example.com")]))
expect Edge.refuses(site, form_post([("Host", "internal:8080"), ("Origin", "http://internal:8080")]))

expect !Edge.refuses(site, Req.get("/notes").with_header("Sec-Fetch-Site", "cross-site"))
expect !Edge.refuses(site, Req.post("/hooks/stripe").with_header("Origin", "https://stripe.example"))
expect Edge.refuses(site, Req.post("/hookshot").with_header("Origin", "https://stripe.example"))

expect {
	req = prepare({ ..Edge.defaults, proxy: XRealIp }, Req.get("/").with_header("X-Request-Id", "abc-1").with_header("X-Real-IP", "203.0.113.7"))
	req.request_id() == Ok("abc-1") and req.client_address().map_ok(|a| a.to_str()) == Ok("203.0.113.7")
}

expect {
	req = prepare(Edge.defaults, Req.get("/").with_header("X-Request-Id", "bad id with spaces").with_header("X-Real-IP", "203.0.113.7"))
	req.request_id() != Ok("bad id with spaces") and (req.request_id() ?? "").count_utf8_bytes() == 32 and req.client_address() == Err(Missing)
}

expect {
	req = prepare(Edge.defaults, Req.get("/").with_header("X-Request-Id", "abc-1"))
	res = finish(Edge.defaults, req, Res.text("hi"))
	res.header("X-Request-Id") == Ok("abc-1")
		and res.header("Content-Security-Policy") == Ok(Csp.same_origin.to_str())
		and res.header("X-Content-Type-Options") == Ok("nosniff")
		and res.header("X-Frame-Options") == Ok("DENY")
		and res.header("Cache-Control") == Err(Missing)
		and res.header("Vary") == Err(Missing)
		and res.header("Strict-Transport-Security") == Err(Missing)
}

expect finish(Edge.defaults, Req.get("/"), Res.not_found()).header("Cache-Control") == Ok("no-store")
expect finish(Edge.defaults, Req.get("/"), Res.forbidden()).header("Cache-Control") == Ok("no-store")
expect finish(Edge.defaults, Req.get("/"), Res.server_error()).header("Cache-Control") == Ok("no-store")
expect finish(Edge.defaults, Req.get("/"), Res.not_found().set_header("Cache-Control", "public, max-age=60")).header_all("Cache-Control") == ["public, max-age=60"]
expect finish(Edge.defaults, Req.get("/"), Res.new(304)).header("Cache-Control") == Err(Missing)

expect finish(Edge.defaults, Req.get("/").with_cookie("sid", "x"), Res.text("hi")).header("Vary") == Ok("Cookie")
expect finish(Edge.defaults, Req.get("/").with_cookie("sid", "x"), Res.text("hi").add_header("Vary", "Accept")).header_all("Vary") == ["Accept, Cookie"]
expect finish(Edge.defaults, Req.get("/").with_cookie("sid", "x"), Res.text("hi").add_header("Vary", "Cookie, Accept")).header_all("Vary") == ["Cookie, Accept"]
expect finish(Edge.defaults, Req.get("/").with_cookie("sid", "x"), Res.text("hi").no_store()).header("Vary") == Err(Missing)
expect finish(Edge.defaults, Req.get("/").with_cookie("sid", "x"), Res.text("hi").set_header("Cache-Control", "private, max-age=60")).header("Vary") == Err(Missing)
expect finish(Edge.defaults, Req.get("/").with_cookie("sid", "x"), Res.not_found()).header("Vary") == Err(Missing)
expect finish(Edge.defaults, Req.get("/"), Res.text("hi").set_header("Cache-Control", "public, max-age=60")).header("Vary") == Err(Missing)

expect {
	config = { ..Edge.defaults, security: { ..Middleware.security_defaults, content_security_policy: Csp.empty, strict_transport_security: On({ max_age: Duration.days(365), include_subdomains: Bool.False }) } }
	res = finish(config, Req.get("/"), Res.text("hi").set_header("X-Frame-Options", "SAMEORIGIN"))
	res.header_all("X-Frame-Options") == ["SAMEORIGIN"] and res.header("Content-Security-Policy") == Err(Missing) and res.header("Strict-Transport-Security") == Ok("max-age=31536000")
}

expect {
	requests = [
		form_post([("Host", "app.example"), ("Origin", "https://evil.example")]),
		form_post([("Host", "app.example:443"), ("Origin", "https://app.example")]),
		form_post([("Host", "app.example"), ("Sec-Fetch-Site", "same-site")]),
		form_post([("Host", "internal:8080"), ("Origin", "https://app.example.com")]),
		form_post([]),
	]
	requests.all(|req| Edge.refuses(Edge.defaults, req) == Middleware.is_cross_site([], req))
		and requests.all(|req| Edge.refuses(site, req) == Middleware.is_cross_site(site.origins, req))
		and !Edge.refuses(site, Req.post("/hooks").with_header("Sec-Fetch-Site", "cross-site"))
}
