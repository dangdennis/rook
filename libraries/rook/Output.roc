import JsonSchema
import Route
import Res

## Map a resource lookup to JSON, error responses and OpenAPI metadata.
Output :: [].{

	## Serve one resource: `load!` gives a value (200), `Missing` (404) or `ReadFailed`
	## (500), and the route's OpenAPI entry lists all three.
	resource = |endpoint, name, schema, load!| {
		plain = [Route.content("text/plain", JsonSchema.string)]
		endpoint.document({
			name,
			body: [],
			responses: [
				Route.response(200, [Route.content("application/json", schema)]),
				Route.response(400, Route.bad_request_content),
				Route.response(404, plain),
				Route.response(500, plain),
			],
		}).handle(
			|input| {
				result = load!(input)
				Ok(
					match result {
						Ok(value) => Res.json(value)
						Err(Missing) => Res.not_found()
						Err(ReadFailed) => Res.server_error()
					},
				)
			},
		)
	}
}
