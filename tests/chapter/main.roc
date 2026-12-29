app [Context, program] {
	host: "../../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-8f3ba9a/2QhQNqXrK8wxEEnxsGZ4aeu8xvYHjy7nh3hKm6K61z5P.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
	sql: "../../libraries/rook-sql/main.roc",
}

import rook.App
import rook.Layer
import rook.Duration
import rook.Res
import rook.Route
import host.Local
import host.Serve
import sql.Postgres

Context : Serve.Running(Postgres)

actions = [
	Route.get("/chapters").capture_with("number", Route.text).handle(
		|input| {
			number = input.params.to_str()
			rows : List({ s3_key : Str })
			rows = input.context.query!("SELECT s3_key FROM chapter_images WHERE manga_id='fixture' AND chapter_number=${number} ORDER BY page_number") ? |_| ReadFailed
			Ok(Res.json(rows))
		},
	),
]

routes = Route.registry(Layer.public(actions))

catalog = routes.entries()

program = Serve.program({
	app_name: "chapter",
	web: || App.bind(routes),
	init!: || Postgres.open(Duration.seconds(5)).map_err(|_| Exit(1.I64)),
	config!: Local.config!,
})
