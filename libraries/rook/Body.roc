import JsonSchema
import MediaType
import Req
import Schema

## Share a domain validator and its input schema across JSON and form submissions.
##
## ```roc
## post_field = Schema.object({ required: ["title"], properties: { title: title_field.json_schema() } }, validate)
##
## post_schema : Body.Schema(Post, Post)
## post_schema = Body.from_field(post_field)
##
## create = Route.post("/posts").body(Body.form(post_schema))
## api = Route.post("/api/posts").body(Body.json(post_schema))
## ```
##
## `input.body.read()?` gives the checked value. Another media type is a 415, a body
## that does not decode a 400, and one that `validate` refuses a 422 with the problems
## by field. To show a form again, give `input.body.input()?` to `input.body.validate`.
Body :: [].{

	## A body's JSON Schema for OpenAPI and its validator.
	Schema(raw, value) : {
		schema : JsonSchema,
		validate : raw -> Try(value, List((Str, Str))),
	}

	## Derive a flat form's schema from the record used for validation. Missing inputs
	## decode as empty strings; the validator decides which may be empty.
	fields : raw, (raw -> Try(value, List((Str, Str)))) -> Schema(raw, value)
		where [raw.encoder_for : Names -> (raw, Names.State -> Try(Names.State, []))]
	fields = |example, validate| {
		Raw : raw
		encode = Raw.encoder_for(Names)
		match encode(example, { names: [], nested: False }) {
			Ok(state) => {
				properties = state.names.map(|name| (name, JsonSchema.string))
				{ schema: JsonSchema.record(properties), validate }
			}
		}
	}

	Format : [Form, JsonBody]

	## A schema from a field of the `Schema` module, such as `Schema.object(...)`.
	from_field = |field|
		{ schema: JsonSchema.of(field.json_schema()), validate: |raw| field.parse(raw) }

	media : Format -> MediaType
	media = |format| match format {
		Form => "application/x-www-form-urlencoded"
		JsonBody => "application/json"
	}

	content = |body_schema, format| { media: media(format), schema: body_schema.schema }

	## Read a flat record of strings. Missing fields become empty, the last of repeated
	## fields wins and unknown fields are ignored. A field that is not a `Str` does not
	## compile (the error names a missing `parse_` method); a nested record gives
	## `BadRequest`.
	form = |body_schema| bind(body_schema, Form, FormFields.read)

	text_form = |example| form(fields(example, |raw| Ok(raw)))

	## A flat form's field names as a record of its input type. The validator only links
	## the types.
	field_names : (raw -> Try(value, List((Str, Str)))) -> raw
		where [raw.parser_for : FormFields -> FormFields.Parser(raw)]
	field_names = |_| {
		Raw : raw
		parse = Raw.parser_for(Fields)
		start = { names: True, values: Dict.empty(), next: 0, current: "", depth: 0 }
		# `raw` is fixed when the app compiles, so a nested record fails on
		# the first render of every page that uses it, never on user input.
		result = parse(start) ?? (crash "A form requires a flat record of text fields")
		result.value
	}

	## Like `form`, with your own mapping for missing or repeated fields.
	form_with = |body_schema, from_form|
		bind(body_schema, Form, |req| req.form_list().map_ok(from_form))

	## Read a JSON body (`application/json` or `+json`) with `Req.json`, which limits
	## nesting.
	json = |body_schema| bind(body_schema, JsonBody, |req| req.json())
}

Names :: [Names].{
	State : { names : List(Str), nested : Bool }

	rename_field = |_, name| name

	encode_record = |state, _, fields| {
		# Runs when a route is defined, so a nested record stops the app at startup.
		if state.nested {
			crash "A form must be a flat record of strings"
		}
		fields(
			state,
			|cursor, name, write| {
				next = write({ names: cursor.names.append(name), nested: True })?
				Ok({ ..next, nested: False })
			},
		)
	}

	encode_str : Str, State -> Try(State, [])
	encode_str = |_, state|
		if (state.nested) Ok(state) else crash "A form must be a record"
}

FormFields :: [Fields].{

	## `names` is true while `Body.field_names` reads only the field names.
	State : { names : Bool, values : Dict(Str, Str), next : U64, current : Str, depth : U64 }

	Parser(record) : State -> Try({ value : record, rest : State }, [BadRequest(Str)])

	RecordStart : [Counted({ len : U64, rest : State }), Uncounted(State)]

	FieldStep(shape) : [
		Field({ field : Encoding.FieldName(shape), rest : State }),
		TryField({ name : Str, rest : State }),
		TryFieldCaseless({ name : Str, rest : State }),
		Continue(State),
		Done(State),
	]

	rename_field : FormFields, Str -> Str
	rename_field = |_, name| name

	parse_record_start : FormFields, State -> Try(RecordStart, [BadRequest(Str)])
	parse_record_start = |_, state|
		if state.depth > 0 {
			Err(BadRequest("a form field is text, so the record must not hold another record"))
		} else {
			Ok(Uncounted({ ..state, depth: 1 }))
		}

	parse_record_field :
		FormFields, Encoding.FieldName.FieldNames(shape), State -> Try(FieldStep(shape), [BadRequest(Str)])
	parse_record_field = |_, fields, state|
		match nth_field(Encoding.FieldName.FieldNames.iter(fields), state.next) {
			Ok(field) => {
				name = Encoding.FieldName.name(field)
				current = if state.names {
					name
				} else {
					state.values.get(name) ?? ""
				}
				Ok(Field({ field, rest: { ..state, next: state.next + 1, current } }))
			}

			Err(NotFound) => Ok(Done(state))
		}

	parse_record_after_field : FormFields, State -> Try([Continue(State), Done(State)], [BadRequest(Str)])
	parse_record_after_field = |_, state| Ok(Continue(state))

	skip_record_field : FormFields, State -> Try(State, [BadRequest(Str)])
	skip_record_field = |_, state| Ok(state)

	parse_str : FormFields, State -> Try({ value : Str, rest : State }, [BadRequest(Str)])
	parse_str = |_, state| Ok({ value: state.current, rest: state })

	invalid_value : FormFields, State -> [BadRequest(Str)]
	invalid_value = |_, _| BadRequest("the form does not fit the record")

	missing_field : FormFields, Str -> [BadRequest(Str)]
	missing_field = |_, name| BadRequest("the form has no field ${name}")

	decode : Dict(Str, Str) -> Try(record, [BadRequest(Str)])
		where [record.parser_for : FormFields -> Parser(record)]
	decode = |values| {
		Record : record
		parse = Record.parser_for(Fields)
		parse({ names: False, values, next: 0, current: "", depth: 0 }).map_ok(|parsed| parsed.value)
	}

	read : Req -> Try(record, [BadRequest(Str), ..others])
		where [record.parser_for : FormFields -> Parser(record)]
	read = |req| {
		values = req.form()?
		match decode(values) {
			Ok(record) => Ok(record)
			Err(BadRequest(problem)) => Err(BadRequest(problem))
		}
	}
}

nth_field : Iter(Encoding.FieldName(shape)), U64 -> Try(Encoding.FieldName(shape), [NotFound])
nth_field = |fields, index|
	match Iter.next(fields) {
		One({ item, rest }) => if (index == 0) Ok(item) else nth_field(rest, index - 1)
		Skip({ rest }) => nth_field(rest, index)
		Done => Err(NotFound)
	}

bind = |body_schema, format, decode| {
	content: Body.content(body_schema, format),
	input: |req| {
		supported = match format {
			JsonBody => req.is_json()
			Form => req.content_type() == Ok(Body.media(Form))
		}
		if (supported) Ok(decode(req)?) else Err(UnsupportedMedia)
	},
	validate: body_schema.validate,
}

submit = |body, req| {
	decode = body.input
	validate = body.validate
	raw = decode(req)?
	validate(raw).map_err(|problems| Invalid(raw, problems))
}

Login : { username : Str, password : Str }

login : Body.Schema(Login, Login)
login = {
	schema: JsonSchema.of({ type: "object", properties: { username: { type: "string" }, password: { type: "string" } } }),
	validate: |raw| Ok(raw),
}

expect submit(Body.form(login), Req.post("/login").with_form([("password", "first"), ("unknown", "x"), ("password", " last ")])) == Ok({ username: "", password: " last " })

expect {
	form = Body.form(login)
	submit(form, Req.post("/login").with_form([("username", "ann"), ("password", "pw")])) == Ok({ username: "ann", password: "pw" })
		and submit(form, Req.post("/login").with_form([])) == Ok({ username: "", password: "" })
		and submit(form, Req.post("/login").with_json({ username: "ann", password: "pw" })) == Err(UnsupportedMedia)
		and form.content.media == "application/x-www-form-urlencoded"
		and form.content.schema == login.schema
}

expect {
	json = Body.json(login)
	sent = { username: "ann", password: "pw" }
	submit(json, Req.post("/login").with_json(sent)) == Ok(sent)
		and submit(json, Req.post("/login").with_json(sent).with_header("Content-Type", "application/merge-patch+json")) == Ok(sent)
		and submit(json, Req.post("/login").with_form([("username", "ann"), ("password", "pw")])) == Err(UnsupportedMedia)
		and submit(json, Req.post("/login").with_body("{\"username\":\"ann\"}".to_utf8()).with_header("Content-Type", "application/json")).is_err()
		and json.content.media == "application/json"
}

expect {
	Counted : { username : Str, count : Str }
	counted : Body.Schema(Counted, Counted)
	counted = {
		schema: JsonSchema.of({ type: "object", properties: { username: { type: "string" }, count: { type: "integer" } } }),
		validate: |raw| Ok(raw),
	}
	submit(Body.form(counted), Req.post("/x").with_form([("username", "a")])) == Ok({ username: "a", count: "" })
}

expect {
	Named : { name : Str }
	named : Body.Schema(Named, Str)
	named = { schema: JsonSchema.of({}), validate: |raw| if (raw.name.is_empty()) Err([("name", "is required")]) else Ok(raw.name) }
	form = Body.form(named)
	submit(form, Req.post("/x").with_form([("name", "Ann")])) == Ok("Ann")
		and submit(form, Req.post("/x").with_form([("name", "")])) == Err(Invalid({ name: "" }, [("name", "is required")]))
}

expect {
	Three : { name : Str, email : Str, note : Str }
	three : Body.Schema(Three, Three)
	three = { schema: JsonSchema.of({}), validate: |raw| Ok(raw) }
	submit(Body.form(three), Req.post("/x").with_form([("note", "n"), ("name", "Ann"), ("email", "a@b.co")])) == Ok({ name: "Ann", email: "a@b.co", note: "n" })
}

expect {
	Nested : { inner : { name : Str } }
	nested : Try(Nested, _)
	nested = FormFields.decode(Dict.from_list([("inner", "x")]))
	nested == Err(BadRequest("a form field is text, so the record must not hold another record"))
}

expect {
	title_schema = Body.from_field(Schema.object({ required: ["title"], properties: { title: Schema.string.json_schema() } }, |raw| if (raw.title.is_empty()) Err([("title", "is required")]) else Ok(raw.title)))
	form = Body.form(title_schema)
	title_schema.schema.to_str() == "{\"properties\":{\"title\":{\"type\":\"string\"}},\"required\":[\"title\"],\"type\":\"object\"}"
		and submit(form, Req.post("/x").with_form([("title", "Hi")])) == Ok("Hi")
		and submit(form, Req.post("/x").with_form([])) == Err(Invalid({ title: "" }, [("title", "is required")]))
}

expect {
	price_schema = Body.from_field(Schema.object({ required: ["price"], properties: { price: Schema.number({ min: 0.5, max: 10 }).json_schema() } }, |raw| Ok(raw)))
	price_schema.schema.to_str() == "{\"properties\":{\"price\":{\"maximum\":10,\"minimum\":0.5,\"type\":\"number\"}},\"required\":[\"price\"],\"type\":\"object\"}"
}

expect {
	form = Body.text_form({ title: "private", note: "" })
	form.content.schema == JsonSchema.of({ type: "object", required: ["note", "title"], properties: { title: { type: "string" }, note: { type: "string" } } }) and submit(form, Req.post("/").with_form([("note", "old"), ("note", "last"), ("unknown", "ignored")])) == Ok({ title: "", note: "last" })
}

expect {
	form = Body.form(Body.fields({ id: "" }, |raw| if (raw.id.is_empty()) Err([("id", "required")]) else Ok(raw.id)))
	submit(form, Req.post("/").with_form([])) == Err(Invalid({ id: "" }, [("id", "required")])) and submit(form, Req.post("/").with_form([("id", "ok")])) == Ok("ok")
}
