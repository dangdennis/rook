app [Context, program] {
	host: "../../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-f469251/7rhu4DkuMb9V6ToFvQfHM9cpXhQQuXz9EKGkdC8qZGKo.tar.zst",
	rook: "../../libraries/rook/main.roc",
}

import rook.App
import rook.Edge
import rook.Layer
import rook.Route
import host.Local
import host.Serve

Context : Serve.Running({})

entries = Layer.public([
	Route.get("/busy").handle(|_| Err(Unavailable)),
	Route.get("/user").capture_with("id", Route.text).handle(|input| Err(Private(input.params.to_str()))),
])

program = Serve.program({
	app_name: "logging",
	web: || App.bind(Route.registry(entries))
		|> App.with_error_event(
			|entry, err| match err {
				Private(_) => entry.field("error_code", Text("user_lookup_failed"))
				_ => entry
			},
		)
		|> App.with_layer(Serve.edge(Edge.defaults)),
	init!: || Ok({}),
	config!: Local.config!,
})
