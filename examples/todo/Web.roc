import pf.Sqlite
import rook.Body
import rook.Schema
import rook.App
import rook.Csp
import rook.Csrf
import rook.Duration
import rook.Edge
import rook.Html
import rook.Htmx
import rook.Instant
import rook.JsonSchema
import rook.Middleware
import rook.Req
import rook.Res
import rook.Route
import rook.Session
import rook.KeyRing
import rook.Status
import rook.Testing
import rook.Validate
import serve.Serve
import Store
import Views

Web :: [].{
	Context : { db : Sqlite.Db, session : Session.Config, csrf : Csrf.Config, edge : Edge.Config }

	routes =
		[
			Route.get("/").handle(|input| index!(input.request, input.context)),
			Route.post("/todos").body(Body.form(create_body)).handle(create_page!),
			Route.post("/todos").capture_with("id", Route.i64).path("/toggle").handle(|input| toggle!(input.params, input.request, input.context)),
			Route.delete("/todos").capture_with("id", Route.i64).handle(|input| delete_page!(input.params, input.request, input.context)),
			Route.get("/api/todos").handle(|input| list!(input.request, input.context)),
			Route.post("/api/todos").body(Body.json(create_body)).handle(create!),
			Route.get("/api/todos").capture_with("id", Route.i64).document({ name: "todo", body: [], responses: [] }).handle(|input| show!(input.params, input.request, input.context)),
			Route.patch("/api/todos").capture_with("id", Route.i64).body(Body.json(update_body)).handle(update!),
			Route.delete("/api/todos").capture_with("id", Route.i64).handle(|input| delete!(input.params, input.request, input.context)),
		]

	web =
		App.new(routes)
			|> App.with_layer(
				Serve.edge_from(|ctx| ctx.edge)
					.then(Middleware.allowed_hosts(Middleware.local_hosts))
					.then(Middleware.method_override())
					.then(Csrf.middleware(|ctx| ctx.csrf))
					.then(Middleware.etag()),
			)

	csp : Csp
	csp =
		Csp.empty
			.default_src(["'self'"])
			.script_src(["'self'", Htmx.script_source])
			.img_src(["'self'", "data:"])
			.object_src(["'none'"])
			.base_uri(["'none'"])
			.form_action(["'self'"])
			.frame_ancestors(["'none'"])

	edge_for : Bool -> Edge.Config
	edge_for = |secure| {
		hsts = if (secure) On({ max_age: Duration.days(365), include_subdomains: Bool.False }) else Off
		{ ..Edge.defaults, security: { ..Middleware.security_defaults, content_security_policy: csp, strict_transport_security: hsts } }
	}

	init! : { db_path : Str, keys : KeyRing, secure_cookies : Bool } => Try(Context, [Exit(I64)])
	init! = |{ db_path, keys, secure_cookies }|
		match Store.open!(db_path) {
			Ok(db) => {
				session = { ..Session.config(keys), secure: secure_cookies }
				csrf = { ..Csrf.config(session), exempt: ["/api"] }
				Ok({ db: db, session: session, csrf: csrf, edge: edge_for(secure_cookies) })
			}

			Err(SqliteErr(message)) => {
				crash "could not open ${db_path}: ${message}"
			}
		}

	tests : List(Testing.Test(Context, _))
	tests = [
		Testing.test(
			"an empty list to start",
			|client| {
				res = client.get!("/api/todos")
				Testing.status(res, 200)?
				Testing.body(res, "[]")
			},
		),
		Testing.test(
			"creating a todo answers 201 with a Location",
			|client| {
				res = client.post_json!("/api/todos", { title: "Write the docs" })
				Testing.status(res, 201)?
				Testing.header(res, "Location", "/api/todos/1")?
				Testing.json(res, { id: 1.I64, title: "Write the docs", done: Bool.False })
			},
		),
		Testing.test(
			"a blank title is refused with 422",
			|client| {
				res = client.post_json!("/api/todos", { title: "   " })
				Testing.status(res, 422)?
				Testing.body_contains(res, "title")
			},
		),
		Testing.test(
			"a body without a title is a 400",
			|client| Testing.status(client.post_json!("/api/todos", { name: "x" }), 400),
		),
		Testing.test(
			"patching marks it done",
			|client| {
				res = client.send!(Req.patch("/api/todos/1").with_json({ done: Bool.True }).with_headers([{ name: "Content-Type", value: "application/merge-patch+json" }]))
				Testing.status(res, 200)?
				Testing.json(res, { id: 1.I64, title: "Write the docs", done: Bool.True })
			},
		),
		Testing.test(
			"a missing todo is a 404 in JSON",
			|client| {
				res = client.send!(Req.get("/api/todos/99").with_header("Accept", "application/json"))
				Testing.status(res, 404)?
				Testing.json(res, { error: "not found" })
			},
		),
		Testing.test(
			"a non-numeric id is a 400",
			|client| Testing.status(client.get!("/api/todos/abc"), 400),
		),
		Testing.test(
			"an id in another spelling is a 400",
			|client| {
				for raw in ["0x1", "01", "+1", "1_0", "1e0", "-0"] {
					Testing.status(client.get!("/api/todos/${raw}"), 400)?
				}
				Ok({})
			},
		),
		Testing.test(
			"deleting answers 204, then 404",
			|client| {
				Testing.status(client.delete!("/api/todos/1"), 204)?
				Testing.status(client.delete!("/api/todos/1"), 404)
			},
		),
		Testing.test(
			"the page renders with a CSRF field and the security headers",
			|client| {
				res = client.get!("/")
				Testing.status(res, 200)?
				Testing.body_contains(res, "<h1>Todos</h1>")?
				Testing.body_contains(res, "name=\"_csrf\"")?
				Testing.header(res, "X-Content-Type-Options", "nosniff")?
				Testing.has_header(res, "X-Request-Id")?
				Testing.set_cookie(res, "session").map_ok(|_| {})
			},
		),
		Testing.test(
			"a form POST without the CSRF token is refused",
			|client| Testing.status(client.post_form!("/todos", [("title", "Sneaky")]), 403),
		),
		Testing.test(
			"adding through the form: redirect, flash, then the list shows it once",
			|client| {
				form = Testing.form_session!(client, "/")?
				res = client.send!(form.post_form("/todos", [("title", "<Buy> milk")]))
				Testing.redirects_to(res, "/")?
				after = Testing.set_cookie(res, "session")?
				page = client.send!(Req.get("/").with_cookie("session", after))
				Testing.body_contains(page, "&lt;Buy&gt; milk")?
				Testing.body_contains(page, "Added “&lt;Buy&gt; milk”.")?
				again = client.send!(Req.get("/").with_cookie("session", Testing.set_cookie(page, "session")?))
				Testing.body_lacks(again, "Added “")
			},
		),
		Testing.test(
			"a blank title re-renders the form with an error and 422",
			|client| {
				form = Testing.form_session!(client, "/")?
				res = client.send!(form.post_form("/todos", [("title", "  ")]))
				Testing.status(res, 422)?
				Testing.body_contains(res, "Title is required")
			},
		),
		Testing.test(
			"htmx toggles a row in place",
			|client| {
				form = Testing.form_session!(client, "/")?
				todo = Store.add!(client.context().db, "Toggle me") ? |_| "could not add a todo"
				res = client.send!(form.sign(Req.post("/todos/${todo.id.to_str()}/toggle").with_header("HX-Request", "true")))
				Testing.status(res, 200)?
				Testing.body_contains(res, "<li id=\"todo-${todo.id.to_str()}\" class=\"done\">")?
				Testing.body_lacks(res, "<html")
			},
		),
		Testing.test(
			"a form with _method=DELETE deletes and redirects",
			|client| {
				form = Testing.form_session!(client, "/")?
				todo = Store.add!(client.context().db, "Delete me") ? |_| "could not add a todo"
				res = client.send!(form.post_form("/todos/${todo.id.to_str()}", [("_method", "DELETE")]))
				Testing.redirects_to(res, "/")?
				Testing.status(client.get!("/api/todos/${todo.id.to_str()}"), 404)
			},
		),
		Testing.test(
			"the API holds titles to the form's rules",
			|client| {
				created = client.post_json!("/api/todos", { title: "Short" })
				Testing.status(created, 201)?
				location = created.header("Location") ? |_| "no Location"
				Testing.status(client.post_json!("/api/todos", { title: Str.repeat("x", 201) }), 422)?
				Testing.status(client.send!(Req.patch(location).with_json({ title: "  " })), 422)?
				Testing.status(client.send!(Req.patch(location).with_json({ title: Str.repeat("x", 5000) })), 422)?
				res = client.send!(Req.patch(location).with_json({ title: " Renamed " }))
				Testing.status(res, 200)?
				Testing.body_contains(res, "\"title\":\"Renamed\"")?
				Testing.status(client.send!(Req.patch(location).with_json({ title: Str.repeat("😀", 200) })), 200)?
				form = Testing.form_session!(client, "/")?
				Testing.redirects_to(client.send!(form.post_form("${location.drop_prefix("/api")}/toggle", [])), "/")
			},
		),
		Testing.test(
			"the API refuses JSON sent as text/plain or without a type, as a cross-site form would send it, with 415",
			|client| {
				body = "{\"title\":\"Forged\"}".to_utf8()
				cross_site = Req.post("/api/todos").with_body(body).with_header("Origin", "https://evil.example").with_header("Sec-Fetch-Site", "cross-site")
				Testing.status(client.send!(cross_site.with_header("Content-Type", "text/plain")), 403)?
				Testing.status(client.send!(cross_site), 403)?
				Testing.status(client.send!(cross_site.with_header("Content-Type", "application/x-www-form-urlencoded")), 403)?
				plain = Req.post("/api/todos").with_body(body)
				Testing.status(client.send!(plain.with_header("Content-Type", "text/plain")), 415)?
				Testing.status(client.send!(plain), 415)?
				Testing.status(client.send!(plain.with_header("Content-Type", "application/x-www-form-urlencoded")), 415)?
				Testing.body_lacks(client.get!("/api/todos"), "Forged")
			},
		),
		Testing.test(
			"a cross-site form cannot delete through the API with _method",
			|client| {
				todo = Store.add!(client.context().db, "Keep me") ? |_| "could not add a todo"
				target = "/api/todos/${todo.id.to_str()}"
				forged = Req.post(target).with_form([("_method", "DELETE")])
				Testing.status(client.send!(forged.with_header("Sec-Fetch-Site", "cross-site").with_header("Origin", "https://evil.example")), 403)?
				Testing.status(client.send!(forged.with_header("Origin", "https://evil.example")), 403)?
				Testing.status(client.get!(target), 200)?
				bare = Testing.client(App.new(routes) |> App.with_layer(Middleware.method_override()), client.context())
				Testing.status(bare.send!(forged.with_header("Sec-Fetch-Site", "cross-site").with_header("Origin", "https://evil.example")), 405)?
				Testing.status(bare.send!(forged.with_header("Origin", "https://evil.example")), 405)?
				Testing.status(client.get!(target), 200)?
				Testing.status(client.send!(forged), 204)
			},
		),
		Testing.test(
			"a lowercase method does not reach a route, or slip past middleware, for its uppercase name",
			|client| {
				Testing.status(client.send!(Req.new(Unknown("delete"), "/api/todos/1")), 405)?
				Testing.status(client.send!(Req.new(Unknown("get"), "/api/todos")), 405)?
				guarded =
					[
						Route.delete("/x").handle(|_| Ok(Res.text("deleted"))),
					]
						|> App.new
						|> App.with_layer(Middleware.before(|_req| Halt(Res.forbidden())).when(|req| req.method() == DELETE))
				other = Testing.client(guarded, client.context())
				Testing.status(other.send!(Req.delete("/x")), 403)?
				Testing.status(other.send!(Req.new(Unknown("delete"), "/x")), 405)?
				Testing.status(other.send!(Req.new(Unknown("Delete"), "/x")), 405)
			},
		),
		Testing.test(
			"only requests for the app's own host names are answered (no DNS rebinding)",
			|client| {
				Testing.status(client.send!(Req.get("/api/todos").with_header("Host", "evil.example:8000")), 400)?
				Testing.status(client.send!(Req.get("/").with_header("Host", "rebind.evil.example")), 400)?
				Testing.status(client.send!(Req.get("/api/todos").with_header("Host", "127.0.0.1:8000")), 200)?
				Testing.status(client.send!(Req.get("/api/todos").with_header("Host", "localhost:8000")), 200)
			},
		),
		Testing.test(
			"a session cookie stops working on the server when it expires",
			|client| {
				day = Duration.days(1)
				start = Instant.from_unix_seconds(1_800_000_000)
				form = Testing.form_session!(client, "/")?
				post! = |time| client.send!(form.post_form("/todos", [("title", "Later")]).with_time(time))
				Testing.redirects_to(post!(start.plus(day)), "/")?
				Testing.status(post!(start.plus(day.times(15))), 403)
			},
		),
		Testing.test(
			"pages get a strict content security policy, and HSTS behind HTTPS",
			|client| {
				page = client.get!("/")
				Testing.header(page, "Content-Security-Policy", csp.to_str())?
				Testing.body_contains(page, "<meta name=\"htmx-config\" content=\"{&quot;includeIndicatorStyles&quot;:false}\">")?
				Testing.body_lacks(page, "<style")?
				Testing.lacks_header(page, "Strict-Transport-Security")?
				context = client.context()
				secure = Testing.client(web, { ..context, edge: edge_for(Bool.True) })
				Testing.header(secure.get!("/api/todos"), "Strict-Transport-Security", "max-age=31536000")
			},
		),
		Testing.test(
			"PUT on a todo is 405 with Allow",
			|client| {
				res = client.send!(Req.put("/api/todos/1"))
				Testing.status(res, 405)?
				Testing.header(res, "Allow", "GET, PATCH, DELETE, HEAD, OPTIONS")
			},
		),
		Testing.test(
			"more todos than SQLite returns at once still list: the newest 1,000",
			|client| {
				db = client.context().db
				bulk = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 10001) INSERT INTO todos (title) SELECT 'bulk ' || i FROM n"
				Sqlite.execute!({ db, query: bulk, params: {} }) ? |_| "could not add 10,001 todos"
				newest = Store.add!(db, "The newest") ? |_| "could not add a todo"
				page = client.get!("/")
				list = client.get!("/api/todos")
				Sqlite.execute!({ db, query: "DELETE FROM todos WHERE title LIKE 'bulk %'", params: {} }) ? |_| "could not clean up"
				Testing.status(page, 200)?
				Testing.body_contains(page, "The newest")?
				Testing.status(list, 200)?
				listed : List(Store.Todo)
				listed = list.body_json() ? |_| "the list is not JSON"
				if (listed.len() == 1_000 and listed.last() == Ok(newest)) Ok({}) else Err("expected the newest 1,000 todos, got ${listed.len().to_str()}")
			},
		),
	]
}

max_title : U64
max_title = 200

render_page! : Req, Web.Context, { status : Status, title : Str, errors : List(Str) } => Try(Res, _)
render_page! = |req, ctx, { status, title, errors }| {
	session = Session.load(req, ctx.session)
	(flashes, without_flashes) = session.take_flash()
	(token, with_token) = Csrf.token(req, without_flashes, ctx.csrf)?
	todos = Store.all!(ctx.db)?
	res = Html.document_response(Views.page({ todos, flashes, token, title, errors })).with_status(status).no_store()
	Session.save(res, with_token, ctx.session)
}

index! : Req, Web.Context => Try(Res, _)
index! = |req, ctx| render_page!(req, ctx, { status: 200, title: "", errors: [] })

back_home : Req, Web.Context, Str -> Try(Res, _)
back_home = |req, ctx, message| {
	session = Session.load(req, ctx.session).flash({ kind: "notice", message })
	Session.save(Res.redirect("/"), session, ctx.session)
}

create_page! = |input| {
	raw = input.body.input()?
	match input.body.validate(raw) {
		Ok(title) => {
			todo = Store.add!(input.context.db, title)?
			back_home(input.request, input.context, "Added “${todo.title}”.")
		}

		Err(problems) =>
			render_page!(input.request, input.context, { status: 422, title: raw.title, errors: Validate.errors_for(problems, "title") })
	}
}

toggle! : I64, Req, Web.Context => Try(Res, _)
toggle! = |id, req, ctx| {
	current = Store.find!(ctx.db, id)?
	todo = Store.update!(ctx.db, id, { title: Err(Missing), done: Ok(!current.done) })?
	if req.is_htmx() {
		token = Csrf.submitted(req) ? |_| Forbidden
		Ok(Html.response(Views.row(todo, token)) |> Htmx.vary)
	} else {
		back_home(req, ctx, if (todo.done) "Done: “${todo.title}”." else "Not done: “${todo.title}”.")
	}
}

delete_page! : I64, Req, Web.Context => Try(Res, _)
delete_page! = |id, req, ctx| {
	todo = Store.find!(ctx.db, id)?
	Store.delete!(ctx.db, id)?
	if req.is_htmx() {
		Ok(Res.html("") |> Htmx.vary)
	} else {
		back_home(req, ctx, "Deleted “${todo.title}”.")
	}
}

list! : Req, Web.Context => Try(Res, _)
list! = |_req, ctx| {
	todos = Store.all!(ctx.db)?
	Ok(Res.json(todos))
}

show! : I64, Req, Web.Context => Try(Res, _)
show! = |id, _req, ctx| {
	todo = Store.find!(ctx.db, id)?
	Ok(Res.json(todo))
}

TitleInput : { title : Str }

Changes : { title : Try(Str, [Missing]), done : Try(Bool, [Missing]) }

title_schema = { type: "string", description: "After trimming, a title must contain 1–${max_title.to_str()} characters." }

create_field = Schema.object({ required: ["title"], properties: { title: title_schema } }, |raw| valid_title(raw.title))

create_body : Body.Schema(TitleInput, Str)
create_body = Body.from_field(create_field)

update_field = Schema.object(
	{ required: [], properties: { title: title_schema, done: Schema.boolean.json_schema() } },
	|raw| {
		title = match raw.title {
			Ok(value) => Ok(valid_title(value)?)
			Err(Missing) => Err(Missing)
		}
		Ok({ title, done: raw.done })
	},
)

update_body : Body.Schema(Changes, Changes)
update_body = Body.from_field(update_field)

create! = |input| {
	title = input.body.read()?
	todo = Store.add!(input.context.db, title)?
	Ok(Res.json(todo).with_status(201).add_header("Location", "/api/todos/${todo.id.to_str()}"))
}

update! = |input| {
	changes = input.body.read()?
	todo = Store.update!(input.context.db, input.params, changes)?
	Ok(Res.json(todo))
}

valid_title : Str -> Try(Str, List((Str, Str)))
valid_title = |raw| {
	title = raw.trim()
	if title.is_empty() {
		Err([("title", "is required")])
	} else {
		match Validate.max_length(title, max_title) {
			Ok(_) => Ok(title)
			Err(message) => Err([("title", message)])
		}
	}
}

expect valid_title("  milk ") == Ok("milk")
expect valid_title(" ") == Err([("title", "is required")])
expect valid_title(Str.repeat("é", 200)) == Ok(Str.repeat("é", 200))
expect valid_title(Str.repeat("x", 201)) == Err([("title", "must be at most 200 characters")])

delete! : I64, Req, Web.Context => Try(Res, _)
delete! = |id, _req, ctx| {
	Store.delete!(ctx.db, id)?
	Ok(Res.no_content())
}
