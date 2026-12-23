import log.Log
import Duration
import HttpLog
import Layer
import Req
import Res
import Route

## Run route handlers through a stack of layers. Each handler receives a
## request, typed parameters and the application context.
##
## ```roc
## home = Route.get("/").handle(|_| Ok(Res.text("Hello")))
## app = App.new([home])
## ```
##
## Layers also run for unmatched paths (404) and unsupported methods (405). Known paths
## answer OPTIONS unless a handler overrides it.
App(ctx, err) :: {
	build : Settings(err) -> (Req, ctx => Res),
	not_found : Req -> Res,
	on_error : Req, err -> Res,
	error_event : Log, err -> Log,
	logger : [Default, Custom(Str => {})],
	composed : Req, ctx => Res,
}.{

	## Build an app from public actions. For route-specific layers, use `App.bind(routes)`.
	new : List(Route.Action(ctx, Res, Route.Errors(err))) -> App(ctx, Route.Errors(err))
	new = |actions| bind(Route.registry(Layer.public(actions)))

	## Bind a registry of scoped Layer entries and prepare their handlers once.
	bind : Route.Registry(Layer.Entry(ctx, Route.Errors(err))) -> App(ctx, Route.Errors(err))
	bind = |registry| make_app(
		|settings| {
			table = registry.bind(
				|entry| {
					prepare = entry.prepare
					prepare(|req, err| render_error!(settings, req, err))
				},
			)
			|req, ctx| dispatch!(table, settings.not_found, req, ctx)
		},
	)

	## Wrap the entire app, including unmatched requests, in a composed layer.
	with_layer : App(inner, err), Layer(outer, inner) -> App(outer, err)
	with_layer = |web, layer| compose({
		build: |settings| layer.wrap((web.build)(settings)),
		not_found: web.not_found,
		on_error: web.on_error,
		error_event: web.error_event,
		logger: web.logger,
		composed: |_, _| Res.server_error(),
	})

	## Answer requests that match no route.
	with_not_found : App(ctx, err), (Req -> Res) -> App(ctx, err)
	with_not_found = |application, not_found| compose({ ..application, not_found })

	## Map handler errors to responses. Delegate other tags to `App.error_response`.
	with_error_handler : App(ctx, err), (Req, err -> Res) -> App(ctx, err)
	with_error_handler = |application, on_error| compose({ ..application, on_error })

	## Add selected diagnostic fields to a 5xx event, for example an application error code.
	with_error_event : App(ctx, err), (Log, err -> Log) -> App(ctx, err)
	with_error_event = |web, error_event| compose({ ..web, error_event })

	## Log handler errors that produce 5xx responses. The server uses stderr.
	with_logger : App(ctx, err), (Str => {}) -> App(ctx, err)
	with_logger = |application, log!| compose({ ..application, logger: Custom(log!) })

	## Prepare the request handler with a host-provided sink for server errors.
	## An explicitly configured application logger takes precedence.
	handler : App(ctx, err), (Str => {}) -> (Req, ctx => Res)
	handler = |web, default_log!| {
		log! = match web.logger {
			Default => default_log!
			Custom(custom!) => custom!
		}
		settings = { not_found: web.not_found, on_error: web.on_error, error_event: web.error_event, log! }
		(web.build)(settings)
	}

	## Answer one request.
	handle! : App(ctx, err), Req, ctx => Res
	handle! = |application, req, ctx| (application.composed)(req, ctx)

	## The default response for an error tag, as JSON (`{"error": "..."}`)
	## when the client prefers JSON and as plain text otherwise.
	##
	## | Error | Status |
	## | --- | --- |
	## | `NotFound` | 404 |
	## | `BadRequest(message)`, `InvalidQuery(field_errors)` | 400 |
	## | `Unauthorized` | 401 |
	## | `Forbidden` | 403 |
	## | `Conflict(message)` | 409 |
	## | `Gone` | 410 |
	## | `Invalid(field_errors)` | 422, with the errors by field |
	## | `TooLarge` | 413 |
	## | `TooManyRequests(wait)` | 429, with `Retry-After` (see `Res.retry_after`) |
	## | `Unavailable` | 503 |
	## | `UnsupportedMedia` | 415 |
	## | anything else | 500, with no detail sent to the client |
	##
	## The response has `Cache-Control: no-store`, so that no cache keeps an
	## error and gives it to other requests.
	error_response : Req, Route.Errors(_) -> Res
	error_response = |req, err| {
		wants_json = req.wants_json()
		format = if (wants_json) Json else Text
		(status, message) =
			match err {
				NotFound => (404, "not found")
				BadRequest(detail) => (400, detail)
				InvalidQuery(fields) => return Res.field_errors(400, fields, format)
				Unauthorized => (401, "unauthorized")
				Forbidden => (403, "forbidden")
				Conflict(detail) => (409, detail)
				Gone => (410, "gone")
				Invalid(fields) => return Res.field_errors(422, fields, format)
				TooLarge => (413, "request body too large")
				TooManyRequests(_) => (429, "too many requests")
				Unavailable => (503, "service unavailable")
				UnsupportedMedia => (415, "unsupported media type")
				_ => (500, "internal server error")
			}
		body = if (wants_json) Res.json({ error: message }) else Res.text(message)
		res = body.with_status(status).no_store()
		match err {
			TooManyRequests(wait) => res.retry_after(wait)
			_ => res
		}
	}
}

Settings(err) : {
	not_found : Req -> Res,
	on_error : Req, err -> Res,
	error_event : Log, err -> Log,
	log! : Str => {},
}

make_app = |build| compose({
	build,
	not_found: |req| App.error_response(req, NotFound),
	on_error: App.error_response,
	error_event: |event, _| event,
	logger: Default,
	composed: |_, _| Res.server_error(),
})

compose : App(ctx, err) -> App(ctx, err)
compose = |web| { ..web, composed: web.handler(|_| {}) }

render_error! = |settings, req, err| {
	res = (settings.on_error)(req, err)
	if res.status().to_u16() >= 500 {
		id = HttpLog.request_id(req, res)
		response = if (id.is_empty()) res else res.set_header("X-Request-Id", id)
		code = match res.status().to_u16() {
			500 => "internal_server_error"
			503 => "service_unavailable"
			status => "http_${status.to_str()}"
		}
		base_event = HttpLog.event("http.error", req, response).field("error_code", Text(code))
		event = (settings.error_event)(base_event, err)
		(settings.log!)(event.line(Json))
		response
	} else {
		res
	}
}

dispatch! = |table, not_found, req, ctx| match table.find(req.method(), req.path()) {
	Matched({ handler, params, pattern }) => {
		run! = handler
		run!(req.with_params(params).with_pattern(pattern), ctx).with_route(pattern)
	}

	MethodNotAllowed(allowed) => method_not_allowed(req, allowed)
	NotFound => not_found(req)
}

method_not_allowed : Req, List(Str) -> Res
method_not_allowed = |req, allowed| {
	methods = if (allowed.contains("OPTIONS")) allowed else allowed.append("OPTIONS")
	if req.method_str() == "OPTIONS" {
		Res.no_content().add_header("Allow", Str.join_with(methods, ", "))
	} else {
		Res.method_not_allowed(methods)
	}
}

expect App.error_response(Req.get("/"), Invalid([("", "the body is not valid UTF-8"), ("age", "must be at least 13")])).body_text() == "the body is not valid UTF-8; age must be at least 13"
expect App.error_response(Req.get("/"), Invalid([("age", "must be at least 13")])).status() == 422
expect App.error_response(Req.get("/").with_header("Accept", "application/json"), NotFound).body_text() == "{\"error\":\"not found\"}"
expect App.error_response(Req.get("/"), BadRequest("nope")).status() == 400
expect App.error_response(Req.get("/"), UnsupportedMedia).status() == 415
expect App.error_response(Req.get("/").with_header("Accept", "application/json"), UnsupportedMedia).body_text() == "{\"error\":\"unsupported media type\"}"
expect App.error_response(Req.get("/"), SomethingElse).status() == 500
expect App.error_response(Req.get("/"), SomethingElse).body_text() == "internal server error"
expect App.error_response(Req.get("/"), NotFound).header_all("Cache-Control") == ["no-store"]
expect App.error_response(Req.get("/").with_header("Accept", "application/json"), Invalid([("age", "must be at least 13")])).header_all("Cache-Control") == ["no-store"]

expect {
	res = App.error_response(Req.get("/"), TooManyRequests(Duration.millis(1_500)))
	expected = Res.too_many_requests(Duration.millis(1_500))
	res.status() == 429 and res.header("Retry-After") == Ok("2") and res.header_all("Cache-Control") == ["no-store"] and res.body_text() == expected.body_text() and res.header("Content-Type") == expected.header("Content-Type")
}

expect {
	res = App.error_response(Req.get("/").with_header("Accept", "application/json"), TooManyRequests(Duration.minutes(15)))
	res.status() == 429 and res.header("Retry-After") == Ok("900") and res.header_all("Cache-Control") == ["no-store"] and res.body_text() == "{\"error\":\"too many requests\"}"
}

expect method_not_allowed(Req.delete("/x"), ["GET", "OPTIONS", "HEAD"]).header_all("Allow") == ["GET, OPTIONS, HEAD"]
expect method_not_allowed(Req.delete("/x"), ["GET", "HEAD"]).header_all("Allow") == ["GET, HEAD, OPTIONS"]
expect method_not_allowed(Req.delete("/x"), ["GET", "HEAD"]).status() == 405

expect {
	res = method_not_allowed(Req.options("/x"), ["POST"])
	res.status() == 204 and res.header_all("Allow") == ["POST, OPTIONS"]
}

expect {
	req = Req.get("/").with_header("Accept", "application/json")
	fields = [("limit", "must be positive"), ("term", "is too long")]
	query = App.error_response(req, InvalidQuery(fields))
	body = App.error_response(req, Invalid(fields))
	query.status() == 400 and body.status() == 422 and query.body_text() == body.body_text()
		and query.header_all("Cache-Control") == ["no-store"]
}
