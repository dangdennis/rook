app [Context, program] {
	host: "../../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-8f3ba9a/2QhQNqXrK8wxEEnxsGZ4aeu8xvYHjy7nh3hKm6K61z5P.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
}

import rook.App
import rook.Codec
import rook.Layer
import rook.Middleware
import rook.Req
import rook.Res
import rook.Route
import rook.Testing
import host.Serve

Context : Serve.Running({})

Identified : { id : Str }

Reader : { reader : Str }

identify : Layer({}, Identified)
identify = Layer.new(|next!| |req, _|
	next!(req, { id: "reader" }).add_header("X-Order", "global"))

session : Layer(Identified, { session : Str })
session = Layer.new(|next!| |req, ctx|
	next!(req, { session: ctx.id }).add_header("X-Order", "session"))

forbidden : Layer.Denial
forbidden = Layer.denial(Res.forbidden())

authorize : Layer({ session : Str }, Reader)
authorize = Layer.guard(
	[forbidden],
	|req, ctx| if req.header("X-Test") == Ok("allowed") {
		Ok({ reader: ctx.session })
	} else {
		Err(forbidden)
	},
).then(Middleware.after(|_, res| res.add_header("X-Order", "authorized")))

reader = session.then(authorize)

basic : Layer(Identified, Reader)
basic = Middleware.basic_auth(
	"admin",
	|{ user, password }| password.matches(Codec.sha256("s3cret:with colon".to_utf8())) and user == "admin",
	|ctx, user| { reader: "${ctx.id}/${user}" },
)

bearer : Layer(Identified, { account : U64 })
bearer = Middleware.bearer_auth(
	|token| if (token == "t0k3n") Ok(7.U64) else Err(Rejected),
	|_, id| { account: id },
)

entries = Layer.public([Route.get("/public").handle(|i| Ok(Res.text(i.context.id)))])
	.concat(
		reader.routes([
			Route.get("/reader").handle(|i| Ok(Res.text(i.context.reader))),
			Route.get("/failure").handle(|_| Err(NotFound)),
		]),
	)
	.concat(basic.routes([Route.get("/admin").handle(|i| Ok(Res.text(i.context.reader)))]))
	.concat(bearer.routes([Route.get("/api").handle(|i| Ok(Res.text(i.context.account.to_str())))]))

registry = Route.registry(entries)

catalog = registry.entries()

program = Serve.test_program({
	web: || App.bind(registry).with_layer(identify)
		.with_not_found(|_| Res.new(410))
		.with_error_handler(|_, _| Res.new(503)),
	init!: || Ok({}),
	tests: [
		Testing.test(
			"typed credentials and private challenges",
			|client| {
				protected = catalog.keep_if(|entry| entry.guarded and entry.responses.any(|r| r.status == 401)).map(|entry| entry.path)
				Testing.that(protected == ["/admin", "/api"], "undocumented authentication guard")?
				admin = Req.get("/admin")
				api = Req.get("/api")
				valid = "Basic YWRtaW46czNjcmV0OndpdGggY29sb24="
				authorized = admin.with_header("Authorization", valid)
				for request in [authorized, admin.with_header("authorization", "basic YWRtaW46czNjcmV0OndpdGggY29sb24=")] {
					res = client.send!(request)
					Testing.body_contains(res, "reader/admin")?
					Testing.header(res, "Cache-Control", "private, no-store")?
				}
				token = api.with_header("Authorization", "Bearer t0k3n")
				Testing.body_contains(client.send!(token), "7")?
				challenge = Middleware.basic_challenge("admin")
				for (request, expected) in [
					(admin, challenge),
					(admin.with_header("Authorization", "Bearer abc"), challenge),
					(admin.with_header("Authorization", "Basic YWRtaW46czNjcmV0"), challenge),
					(admin.with_header("Authorization", "Basic ${Codec.base64_encode("root:s3cret:with colon".to_utf8())}"), challenge),
					(authorized.with_header("authorization", valid), challenge),
					(api, "Bearer"),
					(token.with_header("authorization", "Bearer t0k3n"), "Bearer"),
					(api.with_header("Authorization", "Bearer nope"), "Bearer error=\"invalid_token\""),
				] {
					res = client.send!(request)
					Testing.status(res, 401)?
					Testing.header(res, "WWW-Authenticate", expected)?
					Testing.header(res, "Cache-Control", "private, no-store")?
				}
				Ok({})
			},
		),
		Testing.test(
			"scope, order, early response, and error unwinding",
			|client| {
				documented = catalog.keep_if(|entry| entry.responses.any(|r| r.status == 403)).map(|entry| entry.path)
				if documented != ["/reader", "/failure"] {
					return Err("incorrect scope for documented denial")
				}
				allowed = client.send!(Req.get("/reader").with_header("X-Test", "allowed"))
				Testing.body_contains(allowed, "reader")?
				if allowed.header_all("X-Order") != ["authorized", "session", "global"] {
					return Err("wrong response order")
				}
				denied = client.send!(Req.get("/reader"))
				Testing.status(denied, 403)?
				if denied.header_all("X-Order") != ["session", "global"] {
					return Err("wrong denial order")
				}
				failure = client.send!(Req.get("/failure").with_header("X-Test", "allowed"))
				Testing.status(failure, 503)?
				for response in [allowed, denied, failure] {
					Testing.header(response, "Cache-Control", "private, no-store")?
				}
				if failure.header_all("X-Order") != allowed.header_all("X-Order") or failure.route() != Ok("/failure") {
					return Err("missing error wrapper or route")
				}
				for (request, status) in [(Req.get("/public"), 200), (Req.get("/missing"), 410), (Req.post("/reader"), 405), (Req.options("/reader"), 204)] {
					response = client.send!(request)
					Testing.status(response, status)?
					if response.header_all("X-Order") != ["global"] {
						return Err("incorrect scope")
					}
				}
				Ok({})
			},
		),
	],
})
