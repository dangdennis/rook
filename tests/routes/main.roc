app [Context, program] {
	host: "../../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-6969628/8ebn7wDj6rXGL2K5JKSVKrzzy1h5VNMAj94YECNjKfHu.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
}

import rook.Body
import rook.Edge
import rook.JsonSchema
import rook.Layer
import rook.Multipart
import rook.PathSegment
import rook.Schema
import rook.Route
import rook.Res
import host.Serve
import host.Starter

Context : Serve.Running({})

Revision :: { value : U64 }.{
	codec : Route.PathCodec(Revision)
	codec = Route.u64.map({ wrap: |value| Revision.{ value }, unwrap: |rev| rev.value })

	parser_for = codec.parser()

	encoder_for = codec.encoder()

	text : Revision -> Str
	text = |rev| rev.value.to_str()
}

Address : { owner : PathSegment, rev : Revision, file : PathSegment }

route : Route.Endpoint(Address)
route = Route.post("/versions/:owner/:rev/files/:file/view").params({ owner: Route.text, rev: Revision.codec, file: Route.text })

show! = |input| {
	addr = input.params
	Ok(Res.json({ owner: addr.owner.to_str(), revision: addr.rev.text(), file: addr.file.to_str(), href: route.href(addr) ? |BadRequest(reason)| BadRequest(reason) }))
}

Shift : { shelf : U64, offset : I64 }

shift : Route.Endpoint(Shift)
shift = Route.get("/shelves/:shelf/offsets/:offset").params({ shelf: Route.u64, offset: Route.i64 })

tally = Route.get("/tallies").capture_with("n", Route.u64)

api = Route.mount("/api").mount("/v1")

files = api.get("/files").wildcard("tail")

private_files = api.get("/users").capture_with("user", Route.text).path("/files").wildcard("tail")

page = { page: Schema.count({ min: 1, max: 100 }).default(1) }

payload : Route.Body(Str, Str)
payload = { content: Route.content("text/plain", JsonSchema.string), input: |req| req.text(), validate: |text| Ok(text) }

Note : { title : Str }

note : Body.Schema(Note, Str)
note = {
	schema: JsonSchema.of({ type: "object", required: ["title"], properties: { title: { type: "string" } } }),
	validate: |sent| if (sent.title.is_empty()) Err([("title", "is required")]) else Ok(sent.title),
}

slug = Schema.text({ trim: False, min_bytes: 1, max_bytes: 40 })

chapter = Schema.count({ min: 1, max: 100 })

ReaderAddress : { slug : Str, chapter : U64 }

reader : Route.Endpoint(ReaderAddress)
reader = Route.get("/read/:slug/chapter/:chapter").params({ slug, chapter })

reader_filters = {
	limit: chapter.default(10),
	search: slug.default("all"),
	newest: Schema.boolean.default(True),
}

reader_page = reader.query(reader_filters)

read_chapter! = |input| {
	address : ReaderAddress
	address = input.params
	filters : { limit : U64, search : Str, newest : Bool }
	filters = input.query
	href = reader_page.href(address, filters) ? |BadRequest(reason)| BadRequest(reason)
	Ok(Res.json({ address, filters, href }))
}

actions = [
	reader_page.handle(read_chapter!),
	Route.post("/query-first").query(page).body(payload).handle(|i| Ok(Res.json({ page: page_number(i.query), text: i.body.read()? }))),
	Route.post("/body-first").body(payload).query(page).handle(|i| Ok(Res.json({ page: page_number(i.query), text: i.body.read()? }))),
	route.handle(show!),
	shift.handle(|i| Ok(Res.json({ shelf: i.params.shelf, offset: i.params.offset, href: shift.href(i.params) ? |BadRequest(reason)| BadRequest(reason) }))),
	tally.handle(|i| Ok(Res.json({ n: i.params, href: tally.href(i.params) }))),
	files.handle(|i| Ok(Res.json({ tail: i.params.to_str(), href: files.href(i.params) }))),
	private_files.handle(
		|i| {
			(user, tail) = i.params
			Ok(Res.json({ user: user.to_str(), tail: tail.to_str(), href: private_files.href(i.params) }))
		},
	),
	api.get("/files/index").handle(|_| Ok(Res.text("exact"))),
	api.any("/ping").handle(|_| Ok(Res.text("pong"))),
	Route.post("/notes").body(Body.json(note)).handle(|i| Ok(Res.text(i.body.read()?))),
	Route.post("/notes/draft").body(Body.form(note)).handle(
		|i| {
			sent = i.body.input()?
			match i.body.validate(sent) {
				Ok(title) => Ok(Res.text(title))
				Err(_) => Ok(Res.text("again: ${sent.title}").with_status(422))
			}
		},
	),
	Route.get("/clock").handle(
		|i| {
			at = i.request.time()?
			Ok(Res.text(if (at.to_unix_seconds() > 0) "set" else "unset"))
		},
	),
	Route.post("/upload").handle(
		|i| {
			parts = Multipart.parse_req(i.request) ? |_| BadRequest("expected a multipart form")
			first = parts.first() ? |_| BadRequest("expected a part")
			name = first.filename()?
			Ok(Res.text(name.safe()))
		},
	),
]

client_actions = Serve.edge({ ..Edge.defaults, proxy: XRealIp }).routes([
	Route.get("/client").handle(
		|i| {
			address = i.request.client_address()?
			Ok(Res.text(address.to_str()))
		},
	),
])

entries = Layer.public(actions).concat(client_actions)

routes = Route.registry(entries)

catalog = routes.entries()

program = Starter.program(routes, || Ok({}))

page_number : { page : U64 } -> U64
page_number = |input| input.page
