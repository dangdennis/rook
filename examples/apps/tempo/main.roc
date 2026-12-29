app [Context, program] {
	host: "../../../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-8f3ba9a/2QhQNqXrK8wxEEnxsGZ4aeu8xvYHjy7nh3hKm6K61z5P.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../../libraries/rook/main.roc",
}

import rook.Layer
import rook.Schema
import rook.Route
import rook.Res
import host.Serve
import host.Starter

Context : Serve.Running({})

bpm = { bpm: Schema.count({ min: 30, max: 300 }).default(120) }

timings = |beats| {
	note = |numerator| (numerator + beats // 2) // beats
	{ bpm: beats, quarter_ms: note(60000), eighth_ms: note(30000), sixteenth_ms: note(15000) }
}

beat! = |input| {
	query : { bpm : U64 }
	query = input.query
	Ok(Res.json(timings(query.bpm)))
}

actions = [Route.get("/").query(bpm).handle(beat!)]

routes = Route.registry(Layer.public(actions))

catalog = routes.entries()

program = Starter.program(routes, || Ok({}))

expect timings(120.U64) == { bpm: 120, quarter_ms: 500, eighth_ms: 250, sixteenth_ms: 125 }
