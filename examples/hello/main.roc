app [Context, program] {
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-8f3ba9a/2QhQNqXrK8wxEEnxsGZ4aeu8xvYHjy7nh3hKm6K61z5P.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
	serve: "../../libraries/rook-server/main.roc",
}

import pf.Server
import rook.Body
import rook.Schema
import rook.App
import rook.Attr
import rook.Csp
import rook.Edge
import rook.Html
import rook.Htmx
import rook.Middleware
import rook.Req
import rook.Res
import rook.Route
import serve.Serve

State : { greeting : Str }

Context : Serve.Running(State)

program = Serve.program({
	app_name: "rook-hello",
	web: || web,
	init!: || Ok({ greeting: "Hello" }),
	config!: || Ok(Server.default_config),
})

times = { times: Schema.count({ min: 0, max: 100 }).default(1) }

Echo : { message : Str, count : U64 }

echo_field = Schema.object(
	{
		required: ["message", "count"],
		properties: { message: { type: "string" }, count: { type: "integer", minimum: 0.U64, maximum: 9223372036854775807.U64 } },
	},
	|value| Ok(value),
)

echo_body : Body.Schema(Echo, Echo)
echo_body = Body.from_field(echo_field)

hello : Route.Endpoint({ name : Str })
hello = Route.get("/hello/:name").params({ name: Schema.text({ trim: False, min_bytes: 1, max_bytes: 80 }) })

web =
	[
		Route.get("/").handle(|_| Ok(Res.text("home"))),
		hello.query(times).handle(hello!),
		Route.get("/greet").handle(|input| greet!(input.request, input.context)),
		Route.post("/echo").body(Body.json(echo_body)).handle(echo!),
		Route.get("/fail").handle(|_| Err(DatabaseDown)),
		Route.get("/teapot").handle(|_| Err(Conflict("already brewing"))),
	]
		|> App.new
		|> App.with_layer(
			Serve.edge({ ..Edge.defaults, security: { ..Middleware.security_defaults, content_security_policy: policy } })
				.then(Middleware.etag())
				.then(Middleware.after(|_req, res| res.set_header("X-Powered-By", "Rook"))),
		)

policy : Csp
policy = Csp.same_origin.script_src(["'self'", Htmx.script_source])

hello! = |input| {
	params : { name : Str }
	params = input.params
	name = params.name
	Ok(Res.text(Str.repeat("${input.context.greeting}, ${name}! ", input.query.times).trim()))
}

echo! = |request| {
	input = request.body.read()?
	doubled = input.count.times_try(2) ? |_| BadRequest("count is too large to double")
	Ok(Res.json({ message: input.message, doubled }).with_status(201))
}

greet! : Req, State => Try(Res, err)
greet! = |req, ctx| {
	name = req.query("name") ?? "world"
	greeting = Html.p([Attr.id("greeting"), Attr.title(name)], [Html.text("${ctx.greeting}, ${name}!")])
	if req.is_htmx() {
		Ok(Html.response(greeting) |> Htmx.vary)
	} else {
		page = Html.page({
			title: "Greeting",
			head: [Htmx.script],
			body: [
				Html.h1([], [Html.text("Rook")]),
				greeting,
				Html.form(
					[Htmx.get("/greet"), Htmx.target("#greeting"), Htmx.swap(OuterHTML)],
					[
						Html.input([Attr.name("name"), Attr.value(name), Attr.aria("label", "Name")]),
						Html.button([], [Html.text("Greet")]),
					],
				),
				Html.a([Attr.href(req.query("back") ?? "/")], [Html.text("Back")]),
			],
		})
		Ok(Html.document_response(page) |> Htmx.vary)
	}
}
