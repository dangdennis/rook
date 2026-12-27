import pf.Sqlite
import rook.App
import rook.Attr
import rook.Body
import rook.Csp
import rook.Csrf
import rook.Duration
import rook.Html
import rook.KeyRing
import rook.Layer
import rook.LocalUrl
import rook.Origin
import rook.Password
import rook.Req
import rook.Res
import rook.Route
import rook.Schema
import rook.Scope
import rook.Session
import rook.Status
import rook.Uri
import auth.Auth
import auth.Logins
import auth.OAuth
import auth.PasswordHash
import auth.SignIn
import authdb.SqliteAuth
import mcp.Mcp
import serve.Deployment
import sql.Migrate
import sql.SQLite
import Books

## A reading list with a web page, a JSON API and tools for agents. The tools are three
## of the API's routes, so all of them share one implementation.
Web :: [].{

	Context : {
		db : Sqlite.Db,
		site : Deployment,
		csrf : Csrf.Config,
		accounts : List(Auth),
		agents : OAuth,
	}

	## What the reading list's handlers get, from a login or an agent's token.
	Reader : { db : Sqlite.Db, owner : Str }

	Settings : { file : Str, origin : Origin, keys : KeyRing, users : List({ name : Str, password : Password }) }

	init! : Settings => Try(Context, [Exit(I64), Fail(Str)])
	init! = |{ file, origin, keys, users }| {
		db = SQLite.open!(file, Wal) ? |_| Fail("cannot open ${file}")
		Migrate.apply!(
			db,
			[
				{ version: 1, statements: Books.schema },
				{ version: 2, statements: SqliteAuth.schema },
				{ version: 3, statements: SqliteAuth.oauth_schema },
				{ version: 4, statements: SqliteAuth.oauth_index },
			],
		) ? |_| Fail("cannot migrate ${file}")
		site = Deployment.local({ keys, csp: Csp.same_origin })
		window = Duration.minutes(15)
		rules = { global: { max_failures: 50, window }, per_client: On({ max_failures: 10, window }) }
		var $accounts = []
		for { name, password } in users {
			stored = PasswordHash.hash!(password) ? |_| Fail("cannot hash the password of ${name}")
			account = SignIn.Account.new({ username: name, password: stored })
			local = Auth.local({ storage: SqliteAuth.storage(db), owner: name, account, session: site.session(), rules }) ? |_| Fail("an account has no name")
			$accounts = $accounts.append(local)
		}
		agents = OAuth.new({
			origin,
			endpoint: "/mcp",
			scopes: [
				{ scope: "books:read", description: "See your books" },
				{ scope: "books:write", description: "Add books and mark them as finished" },
			],
			storage: SqliteAuth.oauth(db),
			throttle: SqliteAuth.throttle(db),
		}) ? |_| Fail("agents need an HTTPS origin")
		csrf = { ..Csrf.config(site.session()), exempt: OAuth.csrf_exempt.append("/mcp") }
		Ok({ db, site, csrf, accounts: $accounts, agents })
	}

	routes = Route.registry(
		Layer.public(pages)
			.concat(Layer.public(OAuth.routes(|ctx| ctx.agents)))
			.concat(signed_in.routes([list_books, add_book, finish_book, remove_book]))
			.concat(OAuth.require(|ctx| ctx.agents, |ctx, access| Ok({ scopes: access.scopes(), reader: { db: ctx.db, owner: access.owner() } })).routes([agent_endpoint])),
	)

	web = App.bind(routes)
		|> App.with_layer(Deployment.layer(|ctx| ctx.site, Off).then(Csrf.middleware(|ctx| ctx.csrf)))
}

list_books : Route.Action(Web.Reader, Res, Route.Errors([]))
list_books = Route.get("/api/books").handle(|i| Ok(Res.json(Books.list!(i.context.db, i.context.owner)?)))

new_book : Body.Schema({ title : Str }, Str)
new_book = Body.from_field(
	Schema.object(
		{ required: ["title"], properties: { title: { type: "string", description: "The book's title and author.", minLength: 1.I64, maxLength: 200.I64 } } },
		|raw| {
			title = raw.title.trim()
			if (title.is_empty() or title.count_utf8_bytes() > 800) Err([("title", "must have 1 to 200 characters")]) else Ok(title)
		},
	),
)

add_book : Route.Action(Web.Reader, Res, Route.Errors([]))
add_book = Route.post("/api/books").body(Body.json(new_book)).handle(
	|i| {
		title = i.body.read()?
		Ok(Res.json(Books.add!(i.context.db, i.context.owner, title)?).with_status(201))
	},
)

finish_book : Route.Action(Web.Reader, Res, Route.Errors([]))
finish_book = Route.post("/api/books").capture_with("id", Route.i64).path("/finish").handle(
	|i| Ok(Res.json(Books.finish!(i.context.db, i.context.owner, i.params)?)),
)

# Not a tool: agents cannot remove books.
remove_book : Route.Action(Web.Reader, Res, Route.Errors([]))
remove_book = Route.delete("/api/books").capture_with("id", Route.i64).handle(
	|i| {
		Books.remove!(i.context.db, i.context.owner, i.params)?
		Ok(Res.no_content())
	},
)

agent_endpoint : Route.Action({ scopes : List(Scope), reader : Web.Reader }, Res, Route.Errors([]))
agent_endpoint = {
	tools = Mcp.toolset(
		{ name: "reading-list", version: "1.0.0", instructions: "The user's reading list. Look before you add a book, so that none is there twice." },
		[
			Mcp.expose(list_books, { name: "list_books", description: "List the user's books and whether each is finished.", scopes: ["books:read"] }),
			Mcp.expose(add_book, { name: "add_book", description: "Add a book to the reading list.", scopes: ["books:write"] }),
			Mcp.expose(finish_book, { name: "finish_book", description: "Mark a book as finished.", scopes: ["books:write"] }),
		],
	)
	Route.post("/mcp").handle(|i| tools.serve!({ request: i.request, scopes: i.context.scopes, context: i.context.reader }))
}

login! : Web.Context, Req => Try(Logins.Login, [NotLoggedIn, Unavailable])
login! = |ctx, req| {
	for account in ctx.accounts {
		match account.verify!(req) {
			Ok(login) => return Ok(login)
			Err(Unavailable) => return Err(Unavailable)
			Err(NotLoggedIn) => {}
		}
	}
	Err(NotLoggedIn)
}

signed_in : Layer(Web.Context, Web.Reader)
signed_in = Logins.require("/login", |req, ctx| login!(ctx, req), |ctx, login| { db: ctx.db, owner: login.owner() })

pages : List(Route.Action(Web.Context, Res, Route.Errors([])))
pages = [
	Route.get("/").handle(|i| with_login!(i.request, i.context, |login| home!(i.request, i.context, login))),
	Route.get("/login").handle(|i| login_page(i.request, i.context, { status: 200, problem: "" })),
	Route.post("/login").body(Body.form(SignIn.form)).handle(|i| sign_in!(i.request, i.context, i.body.read()?)),
	Route.get("/oauth/authorize").handle(|i| with_login!(i.request, i.context, |login| consent_page!(i.request, i.context, login, ""))),
	Route.post("/oauth/authorize").handle(|i| with_login!(i.request, i.context, |login| answer!(i.request, i.context, login))),
	Route.post("/agents/disconnect").handle(
		|i| with_login!(
			i.request,
			i.context,
			|login| {
				OAuth.disconnect!(i.context.agents, login, i.request.form()?.get("id") ?? "")?
				Ok(Res.redirect("/"))
			},
		),
	),
]

Answer : Try(Res, Route.Errors([]))

## Run `next!` for a signed-in visitor. Send others to sign in and back here, so that a
## link from an agent survives it.
with_login! : Req, Web.Context, (Logins.Login => Answer) => Answer
with_login! = |req, ctx, next!| match login!(ctx, req) {
	Ok(login) => next!(login)
	Err(NotLoggedIn) => {
		target = "/login?${Uri.build_query([("next", req.target())])}"
		Ok(Res.redirect(LocalUrl.parse(target) ?? "/login").no_store())
	}
	Err(Unavailable) => Err(Unavailable)
}

page : Req, Web.Context, { title : Str, status : Status }, (Html -> List(Html)) -> Answer
page = |req, ctx, { title, status }, body| {
	session = ctx.site.session()
	(token, kept) = Csrf.token(req, Session.load(req, session), ctx.csrf) ? |_| Unavailable
	document = Html.page({ title, head: [], body: [Html.main([], [Html.h1([], [Html.text(title)])].concat(body(Csrf.hidden_input(token))))] })
	Session.save(Html.document_response(document).with_status(status).no_store(), kept, session).map_err(|_| Unavailable)
}

login_page : Req, Web.Context, { status : Status, problem : Str } -> Answer
login_page = |req, ctx, { status, problem }| page(
	req,
	ctx,
	{ title: "Sign in", status },
	|csrf| [
		Html.when(!problem.is_empty(), Html.p([Attr.role("alert")], [Html.text(problem)])),
		Html.form(
			[Attr.method("post")],
			[
				csrf,
				Html.label([], [Html.text("Name "), Html.input([Attr.name("username"), Attr.autocomplete("username"), Attr.required])]),
				Html.label([], [Html.text("Password "), Html.input([Attr.name("password"), Attr.type_("password"), Attr.autocomplete("current-password"), Attr.required])]),
				Html.button([], [Html.text("Sign in")]),
			],
		),
	],
)

sign_in! : Req, Web.Context, SignIn.Submitted => Answer
sign_in! = |req, ctx, submitted| {
	next = LocalUrl.parse(req.query("next") ?? "/") ?? "/"
	for account in ctx.accounts {
		match account.sign_in!(req, submitted, Res.redirect(next))? {
			SignedIn(res) => return Ok(res)
			Mismatch => {}
			Blocked(wait) => return Ok(Res.too_many_requests(wait))
		}
	}
	login_page(req, ctx, { status: 422, problem: "That name and password do not match." })
}

home! : Req, Web.Context, Logins.Login => Answer
home! = |req, ctx, login| {
	books = Books.list!(ctx.db, login.owner())?
	connections = OAuth.connections!(ctx.agents, login, req.time() ? |_| Unavailable)?
	page(
		req,
		ctx,
		{ title: "Reading list", status: 200 },
		|csrf| [
			Html.ul([], books.map(|book| Html.li([], [Html.text(if (book.finished) "${book.title} (finished)" else book.title)]))),
			Html.h2([], [Html.text("Connected agents")]),
			Html.ul(
				[],
				connections.map(
					|connection| Html.li(
						[],
						[
							Html.form(
								[Attr.method("post"), Attr.action("/agents/disconnect")],
								[
									csrf,
									Html.input([Attr.type_("hidden"), Attr.name("id"), Attr.value(connection.id)]),
									Html.text("${connection.client}: ${connection.scope} "),
									Html.button([], [Html.text("Disconnect")]),
								],
							),
						],
					),
				),
			),
		],
	)
}

consent_page! : Req, Web.Context, Logins.Login, Str => Answer
consent_page! = |req, ctx, login, problem| match OAuth.consent!(ctx.agents, req) {
	Err(Unavailable) => Err(Unavailable)
	Err(Refused(reason)) => page(req, ctx, { title: "This agent cannot connect", status: 400 }, |_| [Html.p([], [Html.text(reason)])])
	Ok(consent) => {
		place = if (consent.is_local()) "a program on this computer" else consent.host()
		page(
			req,
			ctx,
			{ title: "Connect ${consent.client_name()}?", status: if (problem.is_empty()) 200 else 422 },
			|csrf| [
				Html.p([], [Html.text("You are signed in as ${login.owner()}. Access goes to ${place}. Anyone can choose an agent's name, so continue only if you started this.")]),
				Html.when(!problem.is_empty(), Html.p([Attr.role("alert")], [Html.text(problem)])),
				Html.form(
					[Attr.method("post")],
					[csrf]
						.concat(
							consent.scopes().map(
								|{ scope, description }| Html.label([], [Html.input([Attr.type_("checkbox"), Attr.name("scope"), Attr.value(scope.to_str()), Attr.checked]), Html.text(" ${description}")]),
							),
						)
						.concat([
							Html.button([Attr.name("answer"), Attr.value("approve")], [Html.text("Connect")]),
							Html.button([Attr.name("answer"), Attr.value("deny")], [Html.text("Cancel")]),
						]),
				),
			],
		)
	}
}

answer! : Req, Web.Context, Logins.Login => Answer
answer! = |req, ctx, login| match OAuth.consent!(ctx.agents, req) {
	Err(_) => consent_page!(req, ctx, login, "")
	Ok(consent) => {
		fields = req.form_list()?
		if !fields.contains(("answer", "approve")) {
			return Ok(OAuth.deny(ctx.agents, consent))
		}
		chosen = fields.keep_if(|(name, _)| name == "scope").keep_oks(|(_, value)| Scope.parse(value))
		match OAuth.approve!(ctx.agents, consent, login, chosen, req) {
			Ok(res) => Ok(res)
			Err(NoScopes) => consent_page!(req, ctx, login, "Choose at least one permission, or cancel.")
			Err(Unavailable) => Err(Unavailable)
		}
	}
}
