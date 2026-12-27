import Body
import http.Method
import CaptureName
import Decimal
import Duration
import JsonSchema
import LocalUrl
import MediaType
import PathSuffix
import PathTail
import PathSegment
import QueryField
import Req
import RoutePath
import RoutePattern
import UrlField
import UrlRecord
import Schema
import Slug
import Status
import Matcher
import Uri

## A route literal. Add captures with `params`, `capture_with` or `wildcard`, then bind
## it with `handle`.
Route :: { verb : Method, pattern : RoutePattern, base : Captured({}, Str, LocalUrl) }.{

	## A route with its captures. `params` is what the handler gets.
	Endpoint(params) : Captured(
		params,
		Try(Str, [BadRequest(Str)]),
		Try(LocalUrl, [BadRequest(Str)]),
	)

	## A route for every method.
	any : RoutePattern -> Route
	any = |literal| start(Unknown("*"), literal)

	get : RoutePattern -> Route
	get = |literal| start(GET, literal)

	post : RoutePattern -> Route
	post = |literal| start(POST, literal)

	put : RoutePattern -> Route
	put = |literal| start(PUT, literal)

	patch : RoutePattern -> Route
	patch = |literal| start(PATCH, literal)

	delete : RoutePattern -> Route
	delete = |literal| start(DELETE, literal)

	## A `GET` route also answers `HEAD` without a body.
	head : RoutePattern -> Route
	head = |literal| start(HEAD, literal)

	options : RoutePattern -> Route
	options = |literal| start(OPTIONS, literal)

	## Add literal segments: `Route.get("/books").path("/new")` is `GET /books/new`.
	path : Route, PathSuffix -> Route
	path = |r, suffix| {
		joined = r.pattern.literal().join(suffix.to_path())
		start(r.verb, RoutePattern.from_path(joined))
	}

	## Bind every placeholder by name. Annotate the endpoint with the handler's record
	## type.
	##
	## ```roc test
	## import rook.Slug
	##
	## book : Route.Endpoint({ id : Slug, page : U64 })
	## book = Route.get("/books/:id/pages/:page").params({ page: Route.u64, id: Route.slug })
	##
	## expect book.href({ id: "rook", page: 2 }) == Ok("/books/rook/pages/2")
	## ```
	params : Route, definition -> Route.Endpoint(params)
		where [
			definition.encoder_for : UrlRecord.Encoder(definition, UrlField),
			params.encoder_for : UrlRecord.Encoder(params, UrlField.Value),
			params.parser_for : UrlRecord -> UrlRecord.Parser(params),
		]
	params = |route, definition| {
		rules = Dict.from_list(UrlRecord.values(definition))
		names = route.pattern.captures()
		# Routes are top-level values, so these crashes stop the build or the app's
		# start, never a request.
		if names.is_empty() {
			crash "No route captures to bind"
		}
		rule_for = |name| rules.get(name) ?? (crash "Missing route parameter ${name} in ${route.base.pattern}")
		fields = names.map(|name| (name, rule_for(name)))
		if rules.len() != names.len() {
			crash "Extra route parameter in ${route.base.pattern}"
		}
		endpoint = named_endpoint(route.base, fields)
		_ = checked_method(endpoint)
		endpoint
	}

	## Append one capture to a literal route: `Route.get("/books").capture_with("id",
	## Route.slug)` matches `/books/:id`.
	capture_with : Route, CaptureName, PathCodec(a) -> Captured(a, Str, LocalUrl)
	capture_with = |r, name, codec| first(r.verb, r.pattern.literal(), name, codec)

	## Capture the rest of the path. A wildcard ends the route.
	wildcard : Route, CaptureName -> Tail(PathTail, Str, LocalUrl)
	wildcard = |r, name|
		Tail.{ endpoint: tail_after(bound(r), name, |_, tail| tail, |tail| ({}, tail)) }

	## Capture any one decoded path segment.
	text : PathCodec(PathSegment)
	text = PathCodec.new({
		parse: |s| Ok(s),
		format: |s| s,
		schema: JsonSchema.string,
		example: "segment",
	})

	## Capture a `Slug`. Other text is a 400.
	slug : PathCodec(Slug)
	slug = PathCodec.new({
		parse: |s| Slug.parse(s.to_str()).map_err(|InvalidSlug| BadRequest("Expected ${Slug.rule}")),
		format: PathSegment.from_slug,
		schema: JsonSchema.of(Slug.json_schema),
		example: "slug",
	})

	## Capture a whole number of 0 or more. Only its canonical form matches, so each
	## number has one URL; `016` or `0x10` is a 400.
	u64 : PathCodec(U64)
	u64 = PathCodec.{
		parse: |s|
			Decimal.canonical_u64(s.to_str())
				.map_err(|_| BadRequest("Expected a whole number of 0 or more, such as 16, with no sign and no zeros in front")),
		format: PathSegment.from_u64,
		schema: JsonSchema.of({ type: "integer", minimum: 0.U64 }),
		example: "1",
		url_value: |n, _| Count(n),
	}

	## Capture a whole number. Only its canonical form matches, so each number has one
	## URL; `016` or `+16` is a 400.
	i64 : PathCodec(I64)
	i64 = PathCodec.{
		parse: |s|
			Decimal.canonical_i64(s.to_str())
				.map_err(|_| BadRequest("Expected a whole number, such as 16 or -16, with no + and no zeros in front")),
		format: PathSegment.from_i64,
		schema: JsonSchema.of({ type: "integer" }),
		example: "1",
		url_value: |n, _| Integer(n),
	}

	form_target = |r| {
		route : Route
		route = r
		if route.base.method != "POST" {
			crash "A form requires a POST route"
		}
		{ action: route.href({}), names: {} }
	}

	href : Route, {} -> Str
	href = |r, _| r.pattern.literal().to_str()

	url : Route, {} -> LocalUrl
	url = |r, _| LocalUrl.from_path(r.pattern.literal())

	## Bind the handler, which gets `params`, `request` and `context`.
	handle : Route, Handler({ params : {}, request : Req, context : ctx }, out, err) -> Action(ctx, out, Route.Errors(err))
	handle = |r, handler!| bound(r).handle(handler!)

	## Read a body with `Body.form(schema)` or `Body.json(schema)`. The handler gets
	## `input.body`, which reads it when asked.
	body : Route, Route.Body(raw, value) -> WithBody({}, raw, value, Str, LocalUrl)
	body = |r, descriptor| WithBody.{ endpoint: bound(r), descriptor }

	## Read the query, using defaults for missing fields. Invalid values return 400.
	## `Route.get("/posts").query({ page: Schema.count({ min: 1, max: 100 }).default(1)
	## })`
	query : Route, fields -> Queried({}, q, Str, LocalUrl)
		where [
			fields.encoder_for : UrlRecord.Encoder(fields, QueryField),
			q.encoder_for : UrlRecord.Encoder(q, UrlField.Value),
			q.parser_for : UrlRecord -> UrlRecord.Parser(q),
		]
	query = |r, fields| bound(r).query(fields)

	## Read the query with your own decoder, when a record of defaults does not fit.
	query_with : Route, Route.Query(q) -> Queried({}, q, Str, LocalUrl)
	query_with = |r, descriptor| bound(r).query_with(descriptor)

	## Name the route and list its bodies and responses, for the catalog and OpenAPI:
	## `document({ name: "list_books", body: [], responses: [response(200, [])] })`.
	document : Route, Description -> Route
	document = |r, docs| { ..r, base: r.base.document(docs) }

	Handler(input, out, err) : input => Try(out, Route.Errors(err))

	## The errors that `App.error_response` gives a status of their own, and any others,
	## which it answers with 500.
	Errors(err) : [NotFound, BadRequest(Str), InvalidQuery(List((Str, Str))), Unauthorized, Forbidden, Conflict(Str), Gone, Invalid(List((Str, Str))), TooLarge, TooManyRequests(Duration), Unavailable, UnsupportedMedia, ..err]

	## How a capture reads a path segment into a value and writes it back. `example` is
	## one segment that `parse` accepts, for OpenAPI.
	##
	## To use a codec of your own in `params({ id: Id.codec })`, give the value's type
	## these two methods:
	##
	## ```roc
	## parser_for = codec.parser()
	## encoder_for = codec.encoder()
	## ```
	PathCodec(a) :: {
		parse : PathSegment -> Try(a, [BadRequest(Str)]),
		format : a -> PathSegment,
		schema : JsonSchema,
		example : PathSegment,
		url_value : a, Str -> UrlField.Value,
	}.{

		new :
			{
				parse : PathSegment -> Try(a, [BadRequest(Str)]),
				format : a -> PathSegment,
				schema : JsonSchema,
				example : PathSegment,
			} -> PathCodec(a)
		new = |fields| {
			{ parse, format, example, .. } = fields
			PathCodec.{ parse, format, schema: fields.schema, example, url_value: as_text }
		}

		## A codec for a type that wraps this codec's values:
		##
		## ```roc
		## codec = Route.slug.map({ wrap: |value| OrderId.{ value }, unwrap: |id| id.value })
		## ```
		map : PathCodec(a), { wrap : a -> b, unwrap : b -> a } -> PathCodec(b)
		map = |codec, conversions| {
			wrap = conversions.wrap
			unwrap = conversions.unwrap
			PathCodec.{
				parse: |part| codec.parse_segment(part).map_ok(wrap),
				format: |value| codec.format_value(unwrap(value)),
				schema: codec.schema,
				example: codec.example,
				url_value: as_text,
			}
		}

		parse_segment : PathCodec(a), PathSegment -> Try(a, [BadRequest(Str)])
		parse_segment = |codec, part| {
			read = codec.parse
			read(part)
		}

		format_value : PathCodec(a), a -> PathSegment
		format_value = |codec, value| {
			write = codec.format
			write(value)
		}

		schema : PathCodec(a) -> JsonSchema
		schema = |codec| codec.schema

		encoder_for : encoding -> (PathCodec(a), state -> Try(state, err))
			where [encoding.encode_rule : UrlField, state -> Try(state, err)]
		encoder_for = |_| {
			Encoding : encoding
			|codec, state| Encoding.encode_rule(codec_rule(codec), state)
		}

		## The `parser_for` method of the value's type.
		parser : PathCodec(a) -> (UrlRecord -> UrlRecord.Parser(a))
		parser = |codec| |encoding| |cursor| {
			read = encoding.parse_str(cursor)?
			Ok({ value: codec.parse_segment(PathSegment.parse(read.value)?)?, rest: read.rest })
		}

		## The `encoder_for` method of the value's type.
		encoder : PathCodec(a) -> (UrlRecord.Encoder(a, UrlField.Value))
		encoder = |codec| |_| |value, state|
			UrlRecord.encode_str(codec.format_value(value).to_str(), state)
	}

	Content : { media : MediaType, schema : JsonSchema }

	Parameter : { name : Str, schema : JsonSchema, required : Bool }

	## A response a route can send, for OpenAPI. `location` marks a `Location` header.
	Response : { status : Status, content : List(Content), location : Bool }

	Description : { name : Str, body : List(Content), responses : List(Response) }

	Docs : { name : Str, body : List(Content), query : List(Parameter), responses : List(Response) }

	## A route as the catalog and OpenAPI show it. `params` is in path order.
	Info : {
		guarded : Bool,
		method : Str,
		path : Str,
		params : List(Parameter),
		name : Str,
		body : List(Content),
		query : List(Parameter),
		responses : List(Response),
	}

	content : MediaType, JsonSchema -> Content
	content = |media, schema| { media, schema }

	response : Status, List(Content) -> Response
	response = |status, formats| { status, content: formats, location: Bool.False }

	bad_request_content = [
		content("text/plain", JsonSchema.string),
		content("application/json", error_schema(["error"])),
	]

	field_error_content = [content("application/json", error_schema(["error", "errors"]))]

	## A response with a `Location` header.
	located : Status, List(Content) -> Response
	located = |status, formats| { status, content: formats, location: Bool.True }

	## A route bound to its handler. A list of actions is an app's routing table.
	Action(ctx, out, err) : { info : Info, handle! : Req, ctx => Try(out, err) }

	## How a route reads its body. `Body.form` and `Body.json` make one.
	Body(raw, value) : {
		content : Content,
		input : Req -> Try(raw, [BadRequest(Str), UnsupportedMedia]),
		validate : raw -> Try(value, List((Str, Str))),
	}

	## How a route reads its query, with the parameters for OpenAPI.
	Query(a) : {
		parameters : List(Parameter),
		read : Req -> Try(a, List((Str, Str))),
		write : a -> Try(List((Str, Str)), [BadRequest(Str)]),
	}

	Table(h) :: { index : Matcher(U64), handlers : List(h) }.{

		find : Table(h), Method, Str -> Matcher.Found(h)
		find = |table, verb, target| match table.index.find(verb, target) {
			Matched(hit) => match table.handlers.get(hit.handler) {
				Ok(handler) => Matched({ handler, params: hit.params, pattern: hit.pattern })
				# The matcher holds indexes into `handlers`, built together.
				Err(_) => crash "Unbound route"
			}
			MethodNotAllowed(methods) => MethodNotAllowed(methods)
			NotFound => NotFound
		}

		len : Table(h) -> U64
		len = |table| table.index.len()
	}

	## The matcher, catalog and handlers, in the same order.
	Registry(action) :: { index : Matcher(U64), entries : List(Info), actions : List(action) }.{

		entries : Registry(action) -> List(Info)
		entries = |routes| routes.entries

		bind : Registry(action), (action -> h) -> Table(h)
		bind = |routes, prepare|
			Table.{ index: routes.index, handlers: routes.actions.map(prepare) }
	}

	## Declare the registry at module scope to check route conflicts during the build.
	registry = |actions| {
		entries = actions.map(|action| action.info)
		add = |matcher, info| matcher.add(info.method, info.path, matcher.len())
		index = entries.fold(Matcher.empty(), add)
		Registry.{ index, entries, actions }
	}

	router = |actions| registry(actions).bind(|action| action.handle!)

	Mount : Group

	## `Route.mount("/admin").get("/users")` is `GET /admin/users`.
	mount : RoutePath -> Mount
	mount = |prefix| Group.{ prefix }

}

default_description : Str, Str -> Route.Description
default_description = |method, pattern| { name: "${method} ${pattern}", body: [], responses: [] }

start : Method, RoutePattern -> Route
start = |verb, literal| {
	method = verb.to_str()
	text = literal.to_str()
	Route.{
		verb,
		pattern: literal,
		base: Captured.{
			method,
			pattern: text,
			params: [],
			docs: default_description(method, text),
			read: |_| Ok({}),
			write: |_| Ok(text),
			verify: || if (literal.captures().is_empty()) True else (crash "Bind route captures with .params before use"),
			finish: literal_result,
			locate: literal_result,
		},
	}
}

first : Method, RoutePath, CaptureName, Route.PathCodec(a) -> Captured(a, Str, LocalUrl)
first = |verb, literal, capture_name, codec| {
	name = capture_name.to_str()
	method = verb.to_str()
	base = literal.to_str().drop_suffix("/")
	pattern = base.concat("/:").concat(name)
	Captured.{
		method,
		pattern,
		params: [{ name, schema: codec.schema(), required: True }],
		docs: default_description(method, pattern),
		read: |req| codec.parse_segment(PathSegment.parse(req.param(name)?)?),
		write: |v| Ok(base.concat("/").concat(Uri.percent_encode(codec.format_value(v).to_str()))),
		verify: || True,
		finish: literal_result,
		locate: literal_result,
	}
}

codec_rule : Route.PathCodec(a) -> UrlField
codec_rule = |codec| {
	to_value = codec.url_value
	read = |raw| {
		segment = PathSegment.parse(raw) ? |BadRequest(reason)| reason
		value = codec.parse_segment(segment) ? |BadRequest(reason)| reason
		Ok(to_value(value, raw))
	}
	sample =
		match read(codec.example.to_str()) {
			Ok(value) => value
			Err(_) => crash "The example of a path codec must be a valid segment for the codec"
		}
	UrlField.new(codec.schema(), sample, read)
}

as_text : a, Str -> UrlField.Value
as_text = |_, raw| Text(raw)

bind_action :
	Captured(a, link, location), Route.Docs, (a, Req, ctx => Try(out, Route.Errors(err))) -> Route.Action(ctx, out, Route.Errors(err))
bind_action = |ep, doc, handler!| {
	info: {
		guarded: False,
		method: checked_method(ep),
		path: ep.pattern,
		params: ep.params,
		name: doc.name,
		body: doc.body,
		query: doc.query,
		responses: doc.responses,
	},
	handle!: |req, ctx| {
		read = ep.read
		value = match read(req) {
			Ok(v) => v
			Err(BadRequest(message)) => return Err(BadRequest(message))
		}
		handler!(value, req, ctx)
	},
}

error_schema : List(Str) -> JsonSchema
error_schema = |required| {
	pair = {
		type: "object",
		required: ["field", "message"],
		properties: { field: { type: "string" }, message: { type: "string" } },
	}
	properties = { error: { type: "string" }, errors: { type: "array", items: pair } }
	JsonSchema.of({ type: "object", required, properties })
}

query_responses : List(Route.Response) -> List(Route.Response)
query_responses = |responses|
	if responses.is_empty() or responses.any(|response| response.status == 400) {
		responses
	} else {
		responses.append(Route.response(400, Route.bad_request_content))
	}

bind_query : Captured(a, link, location), Route.Query(q), Route.Description, (a, q, Req, ctx => Try(out, Route.Errors(err))) -> Route.Action(ctx, out, Route.Errors(err))
bind_query = |ep, query, doc, handler!| bind_action(
	ep,
	{
		name: doc.name,
		query: query.parameters,
		body: doc.body,
		responses: query_responses(doc.responses),
	},
	|value, req, ctx| {
		read = query.read
		decoded = read(req) ? |errors| InvalidQuery(errors)
		handler!(value, decoded, req, ctx)
	},
)

local_url : Str -> Try(LocalUrl, [BadRequest(Str)])
local_url = |text| LocalUrl.parse(text).map_err(|NotLocal| BadRequest("Not a local URL: ${text}"))

Captured(a, link, location) :: {
	method : Str,
	docs : Route.Description,
	pattern : Str,
	params : List(Route.Parameter),
	read : Req -> Try(a, [BadRequest(Str)]),
	write : a -> Try(Str, [BadRequest(Str)]),
	finish : Try(Str, [BadRequest(Str)]) -> link,
	locate : Try(LocalUrl, [BadRequest(Str)]) -> location,
	verify : () -> Bool,
}.{

	path : Captured(a, link, location), PathSuffix -> Captured(a, link, location)
	path = |ep, suffix_path| {
		suffix = suffix_path.to_str()
		pattern = ep.pattern.drop_suffix("/").concat(suffix)
		{
			..ep,
			pattern,
			docs: default_description(ep.method, pattern),
			write: |value| {
				write_parent = ep.write
				Ok(write_parent(value)?.drop_suffix("/").concat(suffix))
			},
		}
	}

	wildcard : Captured(a, link, location), CaptureName -> Tail((a, PathTail), link, location)
	wildcard = |ep, name|
		Tail.{ endpoint: tail_after(ep, name, |parent, tail| (parent, tail), |pair| pair) }

	href : Captured(a, link, location), a -> link
	href = |ep, value| {
		write = ep.write
		finish = ep.finish
		finish(write(value))
	}

	url : Captured(a, link, location), a -> location
	url = |ep, value| {
		write = ep.write
		locate = ep.locate
		locate(
			match write(value) {
				Ok(text) => local_url(text)
				Err(problem) => Err(problem)
			},
		)
	}

	document : Captured(a, link, location), Route.Description -> Captured(a, link, location)
	document = |ep, docs| { ..ep, docs }

	handle : Captured(a, link, location), Route.Handler({ params : a, request : Req, context : ctx }, out, err) -> Route.Action(ctx, out, Route.Errors(err))
	handle = |ep, handler!| {
		docs = { name: ep.docs.name, body: ep.docs.body, responses: ep.docs.responses, query: [] }
		bind_action(ep, docs, |value, request, context| handler!({ params: value, request, context }))
	}

	body : Captured(a, link, location), Route.Body(raw, value) -> WithBody(a, raw, value, link, location)
	body = |r, descriptor| WithBody.{ endpoint: r, descriptor }

	query : Captured(a, link, location), fields -> Queried(a, q, link, location)
		where [
			fields.encoder_for : UrlRecord.Encoder(fields, QueryField),
			q.encoder_for : UrlRecord.Encoder(q, UrlField.Value),
			q.parser_for : UrlRecord -> UrlRecord.Parser(q),
		]
	query = |r, fields| r.query_with(query_fields(fields))

	query_with : Captured(a, link, location), Route.Query(q) -> Queried(a, q, link, location)
	query_with = |r, descriptor| Queried.{ endpoint: r, descriptor }

}

Tail(a, link, location) :: { endpoint : Captured(a, link, location) }.{

	href : Tail(a, link, location), a -> link
	href = |t, value| t.endpoint.href(value)

	url : Tail(a, link, location), a -> location
	url = |t, value| t.endpoint.url(value)

	document : Tail(a, link, location), Route.Description -> Tail(a, link, location)
	document = |t, docs| Tail.{ endpoint: t.endpoint.document(docs) }

	handle : Tail(a, link, location), Route.Handler({ params : a, request : Req, context : ctx }, out, err) -> Route.Action(ctx, out, Route.Errors(err))
	handle = |t, handler!| t.endpoint.handle(handler!)

	body : Tail(a, link, location), Route.Body(raw, value) -> WithBody(a, raw, value, link, location)
	body = |t, descriptor| t.endpoint.body(descriptor)

	query : Tail(a, link, location), fields -> Queried(a, q, link, location)
		where [
			fields.encoder_for : UrlRecord.Encoder(fields, QueryField),
			q.encoder_for : UrlRecord.Encoder(q, UrlField.Value),
			q.parser_for : UrlRecord -> UrlRecord.Parser(q),
		]
	query = |t, fields| t.endpoint.query(fields)

	query_with : Tail(a, link, location), Route.Query(q) -> Queried(a, q, link, location)
	query_with = |t, descriptor| t.endpoint.query_with(descriptor)
}

BodyReader(raw, value) :: {
	decode : () -> Try(raw, [BadRequest(Str), UnsupportedMedia]),
	check : raw -> Try(value, List((Str, Str))),
	media : MediaType,
}.{

	## The checked value, or 415 for another media type, 400 for a body that does not
	## decode and 422 for one that `validate` refuses.

	read : BodyReader(raw, value) -> Try(value, [BadRequest(Str), UnsupportedMedia, Invalid(List((Str, Str)))])
	read = |reader| {
		raw = reader.input()?
		match reader.validate(raw) {
			Ok(checked) => Ok(checked)
			Err(problems) => Err(Invalid(problems))
		}
	}

	## The decoded input before checks, to show a form again.
	input : BodyReader(raw, value) -> Try(raw, [BadRequest(Str), UnsupportedMedia])
	input = |reader| {
		decode = reader.decode
		match decode() {
			Ok(raw) => Ok(raw)
			Err(BadRequest(message)) => Err(BadRequest(message))
			Err(UnsupportedMedia) => Err(UnsupportedMedia)
		}
	}

	validate : BodyReader(raw, value), raw -> Try(value, List((Str, Str)))
	validate = |reader, raw| {
		check = reader.check
		check(raw)
	}

	media_type : BodyReader(raw, value) -> MediaType
	media_type = |reader| reader.media
}

body_reader : Route.Body(raw, value), Req -> BodyReader(raw, value)
body_reader = |descriptor, req| {
	decode = descriptor.input
	BodyReader.{
		decode: || decode(req),
		check: descriptor.validate,
		media: descriptor.content.media,
	}
}

WithBody(a, raw, value, link, location) :: {
	endpoint : Captured(a, link, location),
	descriptor : Route.Body(raw, value),
}.{

	query : WithBody(a, raw, value, link, location), fields -> WithQueryBody(a, q, raw, value, link, location)
		where [
			fields.encoder_for : UrlRecord.Encoder(fields, QueryField),
			q.encoder_for : UrlRecord.Encoder(q, UrlField.Value),
			q.parser_for : UrlRecord -> UrlRecord.Parser(q),
		]
	query = |r, fields| r.endpoint.query(fields).body(r.descriptor)

	document : WithBody(a, raw, value, link, location), { name : Str, responses : List(Route.Response) } -> WithBody(a, raw, value, link, location)
	document = |r, docs| {
		described = { name: docs.name, body: [r.descriptor.content], responses: docs.responses }
		{ ..r, endpoint: r.endpoint.document(described) }
	}

	## The action and field names of a literal POST with a form body. Any other endpoint
	## is an app error.
	form_target = |r| {
		route : WithBody({}, _, _, Str, LocalUrl)
		route = r
		is_form = route.descriptor.content.media == Body.media(Form)
		if route.endpoint.method != "POST" or !is_form {
			crash "A form requires a POST route with a form body"
		}
		{ action: route.href({}), names: Body.field_names(route.descriptor.validate) }
	}

	href : WithBody(a, raw, value, link, location), a -> link
	href = |r, params| r.endpoint.href(params)

	url : WithBody(a, raw, value, link, location), a -> location
	url = |r, params| r.endpoint.url(params)

	handle : WithBody(a, raw, value, link, location), Route.Handler({ params : a, request : Req, context : ctx, body : BodyReader(raw, value) }, out, err) -> Route.Action(ctx, out, Route.Errors(err))
	handle = |r, handler!| {
		ep = r.endpoint
		ep.document({ ..ep.docs, body: [r.descriptor.content] }).handle(
			|{ params, request, context }|
				handler!({ params, request, context, body: body_reader(r.descriptor, request) }),
		)
	}
}

Queried(a, q, link, location) :: {
	endpoint : Captured(a, link, location),
	descriptor : Route.Query(q),
}.{

	document : Queried(a, q, link, location), Route.Description -> Queried(a, q, link, location)
	document = |r, docs| { ..r, endpoint: r.endpoint.document(docs) }

	href : Queried(a, q, link, location), a, q -> Try(Str, [BadRequest(Str)])
	href = |r, params, value| {
		write = r.descriptor.write
		pairs = write(value)?
		encode_path = r.endpoint.write
		path = encode_path(params)?
		Ok(
			if pairs.is_empty() {
				path
			} else {
				"${path}?${Uri.build_query(pairs)}"
			},
		)
	}

	url : Queried(a, q, link, location), a, q -> Try(LocalUrl, [BadRequest(Str)])
	url = |r, params, value| local_url(r.href(params, value)?)

	body : Queried(a, q, link, location), Route.Body(raw, value) -> WithQueryBody(a, q, raw, value, link, location)
	body = |r, descriptor| WithQueryBody.{ route: r, descriptor }

	handle : Queried(a, q, link, location), Route.Handler({ params : a, query : q, request : Req, context : ctx }, out, err) -> Route.Action(ctx, out, Route.Errors(err))
	handle = |r, handler!|
		bind_query(
			r.endpoint,
			r.descriptor,
			r.endpoint.docs,
			|value, decoded, request, context| handler!({ params: value, query: decoded, request, context }),
		)
}

WithQueryBody(a, q, raw, value, link, location) :: {
	route : Queried(a, q, link, location),
	descriptor : Route.Body(raw, value),
}.{

	href : WithQueryBody(a, q, raw, value, link, location), a, q -> Try(Str, [BadRequest(Str)])
	href = |r, params, query| r.route.href(params, query)

	url : WithQueryBody(a, q, raw, value, link, location), a, q -> Try(LocalUrl, [BadRequest(Str)])
	url = |r, params, query| r.route.url(params, query)

	document : WithQueryBody(a, q, raw, value, link, location), { name : Str, responses : List(Route.Response) } -> WithQueryBody(a, q, raw, value, link, location)
	document = |r, docs| {
		described = { name: docs.name, body: [r.descriptor.content], responses: docs.responses }
		{ ..r, route: r.route.document(described) }
	}

	handle : WithQueryBody(a, q, raw, value, link, location), Route.Handler({ params : a, query : q, body : BodyReader(raw, value), request : Req, context : ctx }, out, err) -> Route.Action(ctx, out, Route.Errors(err))
	handle = |r, handler!| {
		ep = r.route.endpoint
		docs = { ..ep.docs, body: [r.descriptor.content] }
		bind_query(
			ep,
			r.route.descriptor,
			docs,
			|params, query, request, context|
				handler!({ params, query, request, context, body: body_reader(r.descriptor, request) }),
		)
	}
}

Group :: { prefix : RoutePath }.{

	get : Group, RoutePattern -> Route
	get = |g, suffix| Route.get(suffix.under(g.prefix))

	post : Group, RoutePattern -> Route
	post = |g, suffix| Route.post(suffix.under(g.prefix))

	put : Group, RoutePattern -> Route
	put = |g, suffix| Route.put(suffix.under(g.prefix))

	patch : Group, RoutePattern -> Route
	patch = |g, suffix| Route.patch(suffix.under(g.prefix))

	delete : Group, RoutePattern -> Route
	delete = |g, suffix| Route.delete(suffix.under(g.prefix))

	head : Group, RoutePattern -> Route
	head = |g, suffix| Route.head(suffix.under(g.prefix))

	options : Group, RoutePattern -> Route
	options = |g, suffix| Route.options(suffix.under(g.prefix))

	any : Group, RoutePattern -> Route
	any = |g, suffix| Route.any(suffix.under(g.prefix))

	mount : Group, RoutePath -> Group
	mount = |g, suffix| Group.{ prefix: g.prefix.join(suffix) }
}

add_parameter : Captured(a, link, location), Str, JsonSchema -> List(Route.Parameter)
add_parameter = |ep, name, schema| {
	if ep.params.any(|p| p.name == name) {
		crash "Duplicate route capture"
	}
	ep.params.append({ name, schema, required: True })
}

tail_after : Captured(a, link, location), CaptureName, (a, PathTail -> b), (b -> (a, PathTail)) -> Captured(b, link, location)
tail_after = |ep, capture_name, pack, unpack| {
	name = capture_name.to_str()
	params = add_parameter(ep, name, JsonSchema.string)
	prefix = ep.pattern.drop_suffix("/")
	pattern = "${prefix}/*${name}"
	read = ep.read
	Captured.{
		method: ep.method,
		verify: ep.verify,
		finish: ep.finish,
		locate: ep.locate,
		pattern,
		params,
		docs: default_description(ep.method, pattern),
		read: |req| Ok(pack(read(req)?, PathTail.parse(req.param(name)?)?)),
		write: |value| {
			(parent, tail) = unpack(value)
			write_parent = ep.write
			base = write_parent(parent)?
			suffix = tail.encoded()
			if suffix.is_empty() {
				Ok(base)
			} else {
				Ok(base.drop_suffix("/").concat("/").concat(suffix))
			}
		},
	}
}

query_fields = |definition| {
	fields : List((Str, QueryField))
	fields = UrlRecord.values(definition)
	defaults = fields.map(|(name, field)| (name, field.fallback()))
	decode = UrlRecord.decoder(defaults)
	{
		parameters: if Dict.from_list(UrlRecord.values(decode.sample)) == Dict.from_list(defaults) {
			fields.map(|(name, field)| { name, required: False, schema: field.schema() })
		} else {
			crash "Query fields must match the application record"
		},
		read: |req| {
			incoming = Uri.first_query_values(req.query_str())
			var $pairs = []
			var $errors = []
			for (name, field) in fields {
				result = match incoming.get(name) {
					Err(_) => Ok(field.fallback())
					Ok(Err(_)) => Err("has invalid encoding")
					Ok(Ok(raw)) => field.decode(raw)
				}
				match result {
					Ok(value) => {
						$pairs = $pairs.append((name, value))
					}
					Err(message) => {
						$errors = $errors.append((name, message))
					}
				}
			}
			if $errors.is_empty() {
				(decode.read)($pairs).map_err(|BadRequest(reason)| [("query", reason)])
			} else {
				Err($errors)
			}
		},
		write: |record| {
			values = Dict.from_list(UrlRecord.values(record))
			if values.len() != fields.len() {
				return Err(BadRequest("Query record does not match declaration"))
			}
			parts = fields.map_try(
				|(name, field)| {
					value = values.get(name) ? |_| BadRequest("Missing query field: ${name}")
					checked = field.decode(UrlField.value_to_str(value))
						? |_| BadRequest("Invalid query field: ${name}")
					if !UrlField.same_kind(value, checked) {
						return Err(BadRequest("Wrong query field type"))
					}
					if checked == field.fallback() {
						Ok([])
					} else {
						Ok([(name, UrlField.value_to_str(checked))])
					}
				},
			)
			Ok(List.join(parts?))
		},
	}
}

expect {
	filter = { limit: Schema.count({ min: 1, max: 50 }).default(10), term: Schema.text({ min_bytes: 0, max_bytes: 12, trim: True }).default("") }
	Page : { limit : U64, term : Str }

	query : Route.Query(Page)
	query = query_fields(filter)
	read = query.read
	endpoint = Route.get("/posts").query_with(query)
	value = { limit: 20.U64, term: "café" }
	url = endpoint.href({}, value)?
	read(Req.get(url)) == Ok(value)
		and read(Req.get("/posts?term=ok")) == Ok({ limit: 10, term: "ok" })
		and read(Req.get("/posts?limit=bad&term=%FF")).map_err(|errors| errors.map(|(name, _)| name)) == Err(["limit", "term"])
		and endpoint.href({}, { ..value, limit: 51 }).is_err()
}

literal_result : Try(a, [BadRequest(Str)]) -> a
literal_result = |result| result ?? (crash "Invalid literal route")

bound : Route -> Captured({}, Str, LocalUrl)
bound = |r| {
	_ = checked_method(r.base)
	r.base
}

named_endpoint : Captured({}, Str, LocalUrl), List((Str, UrlField)) -> Captured(params, Try(Str, [BadRequest(Str)]), Try(LocalUrl, [BadRequest(Str)]))
	where [params.encoder_for : UrlRecord.Encoder(params, UrlField.Value), params.parser_for : UrlRecord -> UrlRecord.Parser(params)]
named_endpoint = |ep, fields| {
	if fields.is_empty() {
		crash "No route captures to bind"
	}
	samples = fields.map(|(key, f)| (key, f.sample()))
	segments = Uri.segments(ep.pattern)
	decode = UrlRecord.decoder(samples)
	Captured.{
		method: ep.method,
		pattern: ep.pattern,
		verify: || {
			decoded = Dict.from_list(UrlRecord.values(decode.sample))
			decoded.len() == samples.len() and samples.all(
				|(key, sample)| match decoded.get(key) {
					Ok(value) => UrlField.same_kind(sample, value)
					Err(_) => False
				},
			)
		},
		finish: |result| result,
		locate: |result| result,
		params: fields.map(|(name, field)| { name, schema: field.schema(), required: True }),
		docs: ep.docs,
		read: |req| {
			pairs = fields.map_try(
				|(label, f)| {
					segment = PathSegment.parse(req.param(label)?)?
					v = f.decode(segment.to_str()) ? |reason| BadRequest(reason)
					_ = PathSegment.parse(UrlField.value_to_str(v))?
					Ok((label, v))
				},
			)?
			(decode.read)(pairs)
		},
		write: |record| {
			values = Dict.from_list(UrlRecord.values(record))
			require_count(values.len(), fields.len())?
			links = fields.map_try(
				|(label, f)| {
					v = values.get(label) ? |_| BadRequest("Missing path field: ${label}")
					checked = f.decode(UrlField.value_to_str(v)) ? |reason| BadRequest(reason)
					if !UrlField.same_kind(v, checked) {
						return Err(BadRequest("Wrong path field type"))
					}
					segment = PathSegment.parse(UrlField.value_to_str(checked))?
					Ok((label, Uri.percent_encode(segment.to_str())))
				},
			)?
			parts = Dict.from_list(links)
			Ok(
				Uri.join_segments(
					segments.map(
						|seg| if seg.starts_with(":") {
							parts.get(seg.drop_prefix(":")) ?? (crash "Missing capture")
						} else {
							seg
						},
					),
				),
			)
		},
	}
}

require_count : U64, U64 -> Try({}, [BadRequest(Str)])
require_count = |actual, expected| if (actual == expected) Ok({}) else Err(BadRequest("Wrong path fields"))

checked_method : Captured(a, link, location) -> Str
checked_method = |ep| {
	verify = ep.verify
	if !verify() {
		crash "URL declaration and application record must have the same field names and types"
	}
	ep.method
}

expect {
	tags : Route.Query(List(Str))
	tags = { parameters: [{ name: "tag", required: False, schema: JsonSchema.string }], read: |req| Ok(req.query_all("tag")), write: |items| Ok(items.map(|v| ("tag", v))) }
	endpoint = Route.get("/search").query_with(tags)
	value = ["a&b", "café", "a&b"]
	url = endpoint.href({}, value)?
	reader = tags.read
	reader(Req.get(url)) == Ok(value)
}

expect {
	address : Route.Endpoint({ slug : Str, chapter : U64 })
	address = Route.get("/read/:slug/:chapter").params({ slug: Schema.text({ trim: True, min_bytes: 1, max_bytes: 8 }), chapter: Schema.count({ min: 1, max: 10 }) })
	address.href({ slug: " .. ", chapter: 1.U64 }).is_err() and
		address.href({ slug: "demo", chapter: 11.U64 }).is_err() and
			address.href({ slug: " a/b ", chapter: 2.U64 }) == Ok("/read/a%2Fb/2")
}

expect Route.get("/users").url({}).to_str() == "/users"
expect Route.mount("/api").get("/users").href({}) == "/api/users"

expect {
	file = Route.get("/files").capture_with("name", Route.text).path("/raw")
	good = PathSegment.parse("a b/c")?
	file.href(good) == "/files/a%20b%2Fc/raw" and file.url(good).to_str() == "/files/a%20b%2Fc/raw" and PathSegment.parse("..").is_err()
}

expect {
	tree = Route.get("/users").capture_with("user", Route.text).wildcard("path")
	user = PathSegment.parse("sam")?
	tail = PathTail.parse("a/b c")?
	empty = PathTail.parse("")?
	tree.href((user, tail)) == "/users/sam/a/b%20c" and tree.url((user, empty)).to_str() == "/users/sam" and PathTail.parse("a/../b").is_err()
}

expect {
	Page : { book : PathSegment, page : U64 }
	page : Route.Endpoint(Page)
	page = Route.get("/books/:book/pages/:page").params({ book: Route.text, page: Schema.count({ min: 1, max: 500 }) })
	book = PathSegment.parse("roc")?
	good = page.url({ book, page: 7 }).map_ok(LocalUrl.to_str) == Ok("/books/roc/pages/7")
	good and page.href({ book, page: 0 }).is_err() and page.url({ book, page: 501 }).is_err()
}

expect {
	order = Route.get("/orders").capture_with("id", Route.slug).path("/events")
	id = Slug.parse("order-1") ?? crash "a slug"
	good = PathSegment.parse("order-1")?
	bad = PathSegment.parse("Order 1")?
	order.href(id) == "/orders/order-1/events" and Route.slug.parse_segment(good) == Ok(id) and Route.slug.parse_segment(bad).is_err()
}

expect {
	Pair : { shop : Slug, order : Slug }
	pair : Route.Endpoint(Pair)
	pair = Route.get("/shops/:shop/orders/:order").params({ shop: Route.slug, order: Route.slug })
	shop = Slug.parse("main") ?? crash "a slug"
	order = Slug.parse("order-1") ?? crash "a slug"
	pair.href({ shop, order }) == Ok("/shops/main/orders/order-1") and Route.slug.schema().to_str() == "{\"pattern\":\"^[a-z0-9-]{1,64}$\",\"type\":\"string\"}"
}

expect {
	Pair : { shop : Slug, order : Slug }
	read : List((Str, UrlField.Value)) -> Try(Pair, UrlRecord.Error)
	read = UrlRecord.decoder([("order", Text("sample")), ("shop", Text("sample"))]).read
	found = read([("order", Text("order-1")), ("shop", Text("main"))])?
	found.shop.to_str() == "main" and found.order.to_str() == "order-1" and read([("order", Text("bad id")), ("shop", Text("main"))]).is_err()
}

expect {
	json = Route.content("application/json", JsonSchema.of({ type: "object" }))
	json.media == "application/json" and json.schema.to_str() == "{\"type\":\"object\"}"
}

expect {
	note : Route.Body(Str, Str)
	note = {
		content: Route.content("text/plain", JsonSchema.string),
		input: |req| if (req.content_type() == Ok("text/plain")) req.text() else Err(UnsupportedMedia),
		validate: |text| if (text.is_empty()) Err([("", "is required")]) else Ok(text),
	}
	sent = |bytes| Req.post("/notes").with_body(bytes).with_header("Content-Type", "text/plain")
	not_text = match body_reader(note, sent([0xFF])).read() {
		Err(BadRequest(_)) => True
		_ => False
	}
	body_reader(note, sent("Hi".to_utf8())).read() == Ok("Hi")
		and body_reader(note, sent([])).read() == Err(Invalid([("", "is required")]))
		and body_reader(note, sent([])).input() == Ok("")
		and body_reader(note, sent("Hi".to_utf8())).validate("") == Err([("", "is required")])
		and body_reader(note, Req.post("/notes").with_form([("text", "Hi")])).read() == Err(UnsupportedMedia)
		and body_reader(note, Req.post("/notes").with_form([("text", "Hi")])).input() == Err(UnsupportedMedia)
		and body_reader(note, sent([])).media_type() == "text/plain"
		and not_text
}

expect {
	Page : { page : U64 }
	page : Route.Endpoint(Page)
	page = Route.get("/books/:page").params({ page: Schema.count({ min: 1, max: 500 }) })
	read = page.read
	at = |raw| read(Req.get("/books/${raw}").with_params([("page", raw)]))
	at("16") == Ok({ page: 16 }) and ["016", "+16", "0x10", "1_6", "1e1", "0b1", " 16", "-16"].all(|raw| at(raw).is_err())
}

expect {
	book = Route.get("/books").capture_with("n", Route.u64)
	read = book.read
	at = |raw| read(Req.get("/books/${raw}").with_params([("n", raw)]))
	refused = ["016", "00", "+16", "-16", "-0", "0x10", "1_6", "1e1", "18446744073709551616"]
	at("16") == Ok(16) and at("0") == Ok(0) and refused.all(|raw| at(raw).is_err()) and book.href(16) == "/books/16"
}

expect {
	offset = Route.get("/offsets").capture_with("n", Route.i64)
	read = offset.read
	at = |raw| read(Req.get("/offsets/${raw}").with_params([("n", raw)]))
	refused = ["-0", "016", "-016", "+16", "0x10", "-0x10", "1_6", "--1", "9223372036854775808"]
	at("-16") == Ok(-16) and at("16") == Ok(16) and at("0") == Ok(0) and refused.all(|raw| at(raw).is_err()) and offset.href(-16) == "/offsets/-16"
}

expect Route.u64.schema().to_str() == "{\"minimum\":0,\"type\":\"integer\"}"
expect Route.i64.schema().to_str() == "{\"type\":\"integer\"}"

expect {
	Pair : { shelf : U64, offset : I64 }
	pair : Route.Endpoint(Pair)
	pair = Route.get("/shelves/:shelf/offsets/:offset").params({ shelf: Route.u64, offset: Route.i64 })
	read = pair.read
	at = |shelf, offset| read(Req.get("/").with_params([("shelf", shelf), ("offset", offset)]))
	pair.href({ shelf: 3, offset: -2 }) == Ok("/shelves/3/offsets/-2") and at("3", "-2") == Ok({ shelf: 3, offset: -2 }) and at("03", "-2").is_err() and at("3", "-02").is_err()
}

expect {
	ticket = Route.u64.map({ wrap: |n| Ticket(n), unwrap: |Ticket(n)| n })
	good = PathSegment.parse("16")?
	bad = PathSegment.parse("016")?
	same_error = ticket.parse_segment(bad).map_ok(|Ticket(n)| n) == Route.u64.parse_segment(bad)
	ticket.parse_segment(good) == Ok(Ticket(16)) and same_error and ticket.format_value(Ticket(7)) == "7" and ticket.schema() == Route.u64.schema()
}

expect {
	order = Route.slug.map({ wrap: |value| Order(value), unwrap: |Order(value)| value })
	route = Route.get("/orders").capture_with("id", order)
	id = Slug.parse("order-1") ?? crash "a slug"
	read = route.read
	route.href(Order(id)) == "/orders/order-1" and read(Req.get("/").with_params([("id", "order-1")])) == Ok(Order(id)) and read(Req.get("/").with_params([("id", "Order 1")])).is_err()
}

expect {
	docs = Route.located(303, [])
	docs.status == 303 and docs.location and Route.response(404, []).status.to_u16() == 404
}

expect {
	series : Route.Endpoint({ id : Str })
	series = Route.get("/manga/:id").params({ id: Schema.string })
	chapter : Route.Endpoint({ id : Str, number : Str })
	chapter = Route.get("/manga/:id/chapter/:number").params({ id: Schema.string, number: Schema.string })
	series.href({ id: "a/b" }) == Ok("/manga/a%2Fb") and chapter.href({ id: "a/b", number: "01" }) == Ok("/manga/a%2Fb/chapter/01") and chapter.href({ id: ".", number: "01" }).is_err()
}

expect {
	page : Route.Endpoint({ book : PathSegment, page : U64 })
	page = Route.get("/books/:book/pages/:page").params({ book: Route.text, page: Route.u64 })
	route = page.wildcard("rest")
	info = route.handle(|_| Ok({})).info
	info.name == "GET /books/:book/pages/:page/*rest" and info.params.map(|param| param.name) == ["book", "page", "rest"]
}
