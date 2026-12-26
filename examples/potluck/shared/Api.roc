import rook.Route

## The addresses both sides use. The server binds a handler to each route, and
## the browser builds its requests from the same values. The server adds the body
## schema itself, which keeps the JSON schema code out of the browser's download.
Api :: [].{
	board = Route.get("/")

	add = Route.post("/api/dishes")

	remove = Route.delete("/api/dishes").capture_with("id", Route.i64)
}

expect Api.add.href({}) == "/api/dishes"
expect Api.remove.href(7) == "/api/dishes/7"
