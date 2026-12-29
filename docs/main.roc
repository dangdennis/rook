app [Context, program] {
	host: "../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-8f3ba9a/2QhQNqXrK8wxEEnxsGZ4aeu8xvYHjy7nh3hKm6K61z5P.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../libraries/rook/main.roc",
}

import rook.App
import rook.Csp
import rook.Edge
import rook.Middleware
import rook.Req
import rook.Res
import rook.Route
import host.Serve
import host.Local
import host.Settings
import Manual
import "assets/manual.css" as css : List(U8)
import "assets/manual.js" as js : List(U8)
import "assets/icon.svg" as icon : List(U8)

State : { pages : List(Manual.Page) }

Context : Serve.Running(State)

program = Serve.program({
	app_name: "docs",
	web: web_app,
	init!: || Ok({ pages: Manual.pages() }),
	config!: config!,
})

## Local by default. A host such as Railway sets `PORT`; with
## `DOCS_BIND=0.0.0.0` the manual listens there on every address. It keeps no
## data and takes no input, so it needs no secrets or host list.
config! = || {
	if (Settings.read!("DOCS_BIND") ?? "127.0.0.1") == "0.0.0.0" {
		port = Settings.port!("PORT", 8080) ? |InvalidSetting(message)| Fail(message)
		Ok(Serve.behind_proxy({ port, max_body_bytes: 1024 }))
	} else {
		Local.config!()
	}
}

web_app = ||
	[
		Route.get("/").handle(|input| document!(input.request, input.context)),
		Route.get("/guide").capture_with("page", Route.text).handle(|input| document!(input.request, input.context)),
		Route.get("/assets/manual.css").handle(|_| Ok(Res.bytes("text/css; charset=utf-8", css))),
		Route.get("/assets/manual.js").handle(|_| Ok(Res.bytes("text/javascript; charset=utf-8", js))),
		Route.get("/assets/icon.svg").handle(|_| Ok(Res.bytes("image/svg+xml", icon))),
		Route.get("/manifest.json").handle(|input| Ok(Res.json(input.context.pages.map(|page| page.path).concat(["/assets/manual.css", "/assets/manual.js", "/assets/icon.svg"])))),
	]
		|> App.new
		|> App.with_layer(Serve.edge({ ..Edge.defaults, security: { ..Middleware.security_defaults, content_security_policy: policy, referrer_policy: NoReferrer } }))

policy : Csp
policy = Manual.policy.frame_ancestors(["'none'"])

document! : Req, State => Try(Res, [NotFound])
document! = |req, state| {
	page = state.pages.find_first(|p| p.path == req.path()) ? |_| NotFound
	Ok(Res.bytes("text/html; charset=utf-8", page.body))
}

expect Manual.policy.to_str() == "default-src 'none'; style-src 'self'; script-src 'self'; img-src 'self' data:; connect-src 'self'; base-uri 'none'; form-action 'none'"

expect policy.to_str() == "${Manual.policy.to_str()}; frame-ancestors 'none'"
