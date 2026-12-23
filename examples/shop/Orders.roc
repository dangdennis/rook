import rook.Layer
import rook.Output
import pf.Sqlite
import sql.Postgres
import sql.Read
import rook.Body
import rook.JsonSchema
import rook.Schema
import rook.Route
import rook.Slug
import rook.Attr
import rook.Html
import rook.Req
import rook.Res
import rook.Status
import sql.Database
import "migrations/0001_resource_orders.sql" as ddl : Str

Orders :: [].{
	Id :: { value : Slug }.{
		parse : Str -> Try(Id, [BadRequest(Str)])
		parse = |s| Slug.parse(s).map_ok(|value| Id.{ value }).map_err(|InvalidSlug| BadRequest("Use 1–64 lowercase letters, digits or hyphens for the id."))
		codec : Route.PathCodec(Id)
		codec = Route.slug.map({ wrap: |value| Id.{ value }, unwrap: |id| id.value })
		parser_for = codec.parser()
		encoder_for = codec.encoder()
		text : Id -> Str
		text = |id| id.value.to_str()
	}

	RawInput : { id : Str, title : Str }
	ValidatedInput : { id : Id, title : Str }
	Result : [Created(Id), Invalid(RawInput, List((Str, Str))), Duplicate(RawInput), Failed]
	Page : { limit : U64, offset : U64 }
	Row : { id : Str, title : Str }
	Detail : [Found(Row), Missing, ReadFailed]
	Listing : [Listed(List(Row)), ReadFailed]

	id_schema = Slug.json_schema
	title_field = Schema.text({ trim: True, min_bytes: 1, max_bytes: 160 })

	html = [Route.content("text/html", JsonSchema.string)]
	plain = [Route.content("text/plain", JsonSchema.string)]
	create_body : Body.Schema(RawInput, ValidatedInput)
	create_body = Schema.record({ id: Id.codec, title: title_field })

	pagination = {
		limit: Schema.count({ min: 1, max: 100 }).default(50),
		offset: Schema.count({ min: 0, max: 100000 }).default(0),
	}
	rows_json = [Route.content("application/json", create_body.schema.array())]
	created_json = [Route.content("application/json", JsonSchema.of({ type: "object", required: ["id"], properties: { id: id_schema } }))]
	migration = { version: 1.I64, statements: [ddl] }
	index = Route.get("/orders")
	create = Route.post("/orders")
	show = Route.get("/orders").capture_with("id", Id.codec)
	api_index = Route.get("/api/orders")
	api_create = Route.post("/api/orders")
	api_show = Route.get("/api/orders").capture_with("id", Id.codec)

	api_index_route = api_index.query(pagination).document({
		name: "orders.api.index",
		body: [],
		responses: [
			Route.response(200, rows_json),
			Route.response(400, Route.bad_request_content),
			Route.response(500, plain),
		],
	})
	api_create_route = api_create.body(Body.json(create_body)).document({ name: "orders.api.create", responses: [Route.located(201, created_json), Route.response(400, Route.bad_request_content), Route.response(403, plain), Route.response(409, Route.field_error_content), Route.response(415, plain), Route.response(422, Route.field_error_content), Route.response(500, plain)] })
	api_index_handler! = |input| Ok(listing(list!(input.context.db, input.query), Api))
	api_create_handler! = |input| submit!(input.request, input.body, input.context.db, Api)
	api_detail = Output.resource(
		api_show,
		"orders.api.show",
		create_body.schema,
		|input|
			match find!(input.context.db, input.params) {
				Found(row) => Ok(row)
				Missing => Err(Missing)
				ReadFailed => Err(ReadFailed)
			},
	)

	index_route = index.query(pagination).document({
		name: "orders.index",
		body: [],
		responses: [
			Route.response(200, html),
			Route.response(400, Route.bad_request_content),
			Route.response(500, plain),
		],
	})
	show_route = show.document({ name: "orders.show", body: [], responses: [Route.response(200, html), Route.response(400, Route.bad_request_content), Route.response(404, plain), Route.response(500, plain)] })
	create_route = create.body(Body.form(create_body)).document({ name: "orders.create", responses: [Route.located(303, []), Route.response(400, Route.bad_request_content), Route.response(403, plain), Route.response(409, html), Route.response(415, plain), Route.response(422, html), Route.response(500, plain)] })
	index_handler! = |input| Ok(listing(list!(input.context.db, input.query), HtmlPage))
	show_handler! = |input| Ok(detail(find!(input.context.db, input.params), HtmlPage))
	create_handler! = |input| submit!(input.request, input.body, input.context.db, HtmlPage)

	actions = Layer.public([
		index_route.handle(index_handler!),
		show_route.handle(show_handler!),
		create_route.handle(create_handler!),
		api_index_route.handle(api_index_handler!),
		api_detail,
		api_create_route.handle(api_create_handler!),
	])

	validate : RawInput -> Try(ValidatedInput, List((Str, Str)))
	validate = create_body.validate

	allow_write : Req -> Bool
	allow_write = |_req| True

	submit! = |req, reader, db, mode| {
		if !allow_write(req) {
			return Ok(Res.forbidden())
		}
		raw = reader.input()?
		result = match reader.validate(raw) {
			Ok(input) => save!(db, input)
			Err(errors) => Invalid(raw, errors)
		}
		Ok(render(result, mode))
	}

	insert! = |db, id, title| match db {
		SQLite(pool) => {
			rows : List({ id : Str })
			rows = Sqlite.query_many!({ db: pool, query: "INSERT INTO resource_orders(id,title) VALUES(:id,:title) ON CONFLICT(id) DO NOTHING RETURNING id", params: { id, title }, limits: Sqlite.default_query_limits }) ? |_| WriteFailed
			Ok(!rows.is_empty())
		}
		PostgreSQL(cfg) => {
			rows : List({ id : Str })
			rows = Postgres.query!(cfg, "INSERT INTO resource_orders(id,title) VALUES(${id},${title}) ON CONFLICT(id) DO NOTHING RETURNING id") ? |_| WriteFailed
			Ok(!rows.is_empty())
		}
	}

	by_id! : Database.Connection, Str => Try(List({ id : Str, title : Str }), Read.Error)
	by_id! = |db, key| Read.query!(
		db,
		{
			sqlite: { query: "SELECT id,title FROM resource_orders WHERE id=:key", params: { key } },
			pg: "SELECT id,title FROM resource_orders WHERE id=${key}",
		},
	)
	page! : Database.Connection, { limit : U64, offset : U64 } => Try(List({ id : Str, title : Str }), Read.Error)
	page! = |db, page| Read.query!(
		db,
		{
			sqlite: { query: "SELECT id,title FROM resource_orders ORDER BY id LIMIT :lim OFFSET :off", params: { lim: page.limit.to_i64_wrap(), off: page.offset.to_i64_wrap() } },
			pg: "SELECT id,title FROM resource_orders ORDER BY id LIMIT ${page.limit.to_str()}::int OFFSET ${page.offset.to_str()}::int",
		},
	)

	save! : Database.Connection, ValidatedInput => Result
	save! = |db, input| {
		id = Id.text(input.id)
		title = input.title
		inserted = insert!(db, id, title) ?? (return Failed)
		if inserted {
			Created(input.id)
		} else {
			Duplicate({ id, title })
		}
	}

	render : Result, [HtmlPage, Api] -> Res
	render = |result, mode| match result {
		Created(id) => match mode {
			HtmlPage => Res.redirect(show.url(id))
			Api => Res.json({ id: Id.text(id) }).with_status(201).set_header("Location", api_location(id))
		}
		Invalid(raw, errors) => problem(raw, errors, 422, mode)
		Duplicate(raw) => problem(raw, [("id", "That id is already taken.")], 409, mode)
		Failed => Res.server_error()
	}

	api_location = |id| api_show.href(id)

	problem : RawInput, List((Str, Str)), Status, [HtmlPage, Api] -> Res
	problem = |raw, errors, status, mode| match mode {
		Api => Res.field_errors(status, errors, Json)
		HtmlPage => Html.response(form(raw, errors)).with_status(status)
	}

	form : RawInput, List((Str, Str)) -> Html
	form = |raw, errors| Html.fragment([
		Html.h1([], [Html.text("Orders")]),
		Html.ul([], errors.map(|(field, msg)| Html.li([], [Html.text("${field}: ${msg}")]))),
		Html.form(
			[Attr.action(create.href({})), Attr.method("post")],
			[
				Html.label([], [Html.text("ID "), Html.input([Attr.name("id"), Attr.value(raw.id)])]),
				Html.label([], [Html.text("Title "), Html.input([Attr.name("title"), Attr.value(raw.title)])]),
				Html.button([], [Html.text("Create")]),
			],
		),
	])

	find! : Database.Connection, Id => Detail
	find! = |db, id| {
		key = Id.text(id)
		rows : List(Row)
		rows = by_id!(db, key) ?? (return ReadFailed)
		match rows {
			[row, ..] => Found(row)
			[] => Missing
		}
	}

	detail : Detail, [HtmlPage, Api] -> Res
	detail = |result, mode| match result {
		Found(row) => match mode {
			Api => Res.json(row)
			HtmlPage => Html.response(Html.h1([], [Html.text(row.title)]))
		}
		Missing => Res.not_found()
		ReadFailed => Res.server_error()
	}

	list! : Database.Connection, Page => Listing
	list! = |db, opts| {
		rows : List(Row)
		rows = page!(db, opts) ?? (return ReadFailed)
		Listed(rows)
	}

	listing : Listing, [HtmlPage, Api] -> Res
	listing = |result, mode| match result {
		ReadFailed => Res.server_error()
		Listed(rows) => match mode {
			Api => Res.json(rows)
			HtmlPage => {
				links = rows.map(
					|row| match Id.parse(row.id) {
						Ok(id) => Html.li([], [Html.a([Attr.href(show.href(id))], [Html.text(row.title)])])
						Err(_) => Html.li([], [Html.text(row.title)])
					},
				)
				Html.response(Html.fragment([form({ id: "", title: "" }, []), Html.ul([], links)]))
			}
		}
	}
}
expect match Orders.Id.parse("") {
	Err(_) => True
	Ok(_) => False
}

expect match Orders.Id.parse("first") {
	Ok(id) => Orders.show.href(id) == "/orders/first"
	Err(_) => False
}
expect match Orders.validate({ id: "!", title: "  " }) {
	Err(errors) => errors.len() == 2
	Ok(_) => False
}
expect match Orders.validate({ id: "one", title: "  First  " }) {
	Ok(input) => input.title == "First" and Orders.Id.text(input.id) == "one"
	Err(_) => False
}
