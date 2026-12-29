app [Context, program] {
	host: "../../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-8f3ba9a/2QhQNqXrK8wxEEnxsGZ4aeu8xvYHjy7nh3hKm6K61z5P.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
}

import rook.App
import rook.Layer
import rook.Edge
import rook.Res
import rook.Route
import host.Serve
import host.Local

Context : Serve.Running({})

hello = Route.get("/hello").capture_with("name", Route.text)

greet! = |input| Ok(Res.text("Hello, ${input.params.to_str()}!"))

actions = [hello.handle(greet!)]

routes = Route.registry(Layer.public(actions))

catalog = routes.entries()

app_routes = || App.bind(routes)
	|> App.with_layer(Serve.edge(Edge.defaults))

program = Serve.program({
	app_name: "hello",
	web: app_routes,
	init!: || Ok({}),
	config!: Local.config!,
})
