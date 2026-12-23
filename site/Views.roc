import rook.Attr
import rook.Csrf
import rook.Html
import rook.Testing

Views :: [].{

	Form : { token : Csrf.Token, joined : Bool, email : Str, note : Str, errors : List((Str, Str)) }

	blank : Csrf.Token -> Form
	blank = |token| { token, joined: Bool.False, email: "", note: "", errors: [] }

	page : Form -> Html.Document
	page = |form|
		Html.document({
			html_attrs: [Attr.lang("en")],
			title: "Rook · A server-rendered web framework for Roc",
			head: [
				Html.meta([Attr.name("description"), Attr.content(description)]),
				Html.meta([Attr.attr("property", "og:title"), Attr.content("Rook")]),
				Html.meta([Attr.attr("property", "og:description"), Attr.content(description)]),
				Html.meta([Attr.name("theme-color"), Attr.content("#faf9f6")]),
				Html.link([Attr.rel("icon"), Attr.href("/assets/mark.svg"), Attr.type_("image/svg+xml")]),
				Html.link([Attr.rel("stylesheet"), Attr.href("/assets/site.css")]),
			],
			body_attrs: [],
			body: [
				Html.a([Attr.class("skip-link"), Attr.href("#join")], [Html.text("Skip to the waitlist")]),
				masthead,
				Html.main(
					[],
					[
						hero(form),
						code_section,
						features_section,
						numbers_section,
						packages_section,
						closing,
					],
				),
				footer,
			],
		})

	signup : Form -> Html
	signup = |form|
		if form.joined {
			Html.div(
				[Attr.class("joined"), Attr.role("status"), Attr.id("join")],
				[
					Html.p([Attr.class("joined-title")], [Html.text("You’re on the list.")]),
					Html.p([], [Html.text("We’ll write when the first release is ready to try. One email, no newsletter.")]),
				],
			)
		} else {
			email_error = first_error(form.errors, "email")
			note_error = first_error(form.errors, "note")
			Html.form(
				[Attr.method("post"), Attr.action("/waitlist"), Attr.class("signup"), Attr.id("join"), Attr.novalidate],
				[
					Csrf.hidden_input(form.token),
					Html.label([Attr.for_("email")], [Html.text("Email")]),
					Html.div(
						[Attr.class("signup-row")],
						[
							Html.input([
								Attr.id("email"),
								Attr.name("email"),
								Attr.type_("email"),
								Attr.value(form.email),
								Attr.placeholder("you@example.com"),
								Attr.autocomplete("email"),
								Attr.maxlength(254),
								Attr.required,
								Attr.when(email_error.is_ok(), Attr.aria("invalid", "true")),
								Attr.when(email_error.is_ok(), Attr.aria("describedby", "email-error")),
							]),
							Html.button([Attr.type_("submit")], [Html.text("Join the waitlist")]),
						],
					),
					Html.maybe(email_error, |message| Html.p([Attr.class("error"), Attr.id("email-error")], [Html.text("Email ${message}.")])),
					Html.label([Attr.for_("note"), Attr.class("optional")], [Html.text("What would you build with it? "), Html.span([], [Html.text("Optional")])]),
					Html.input([
						Attr.id("note"),
						Attr.name("note"),
						Attr.value(form.note),
						Attr.placeholder("An internal tool, a side project, an API…"),
						Attr.maxlength(max_note),
						Attr.autocomplete("off"),
						Attr.when(note_error.is_ok(), Attr.aria("invalid", "true")),
					]),
					Html.maybe(note_error, |message| Html.p([Attr.class("error")], [Html.text("That answer ${message}.")])),
					Html.div(
						[Attr.class("trap"), Attr.aria("hidden", "true")],
						[
							Html.label([Attr.for_("website")], [Html.text("Leave this empty")]),
							Html.input([Attr.id("website"), Attr.name("website"), Attr.tabindex(-1), Attr.autocomplete("off")]),
						],
					),
					Html.p([Attr.class("fineprint")], [Html.text("One email when there’s something to try. Your address isn’t shared.")]),
				],
			)
		}

	max_note : U64
	max_note = 280
}

description : Str
description = "Rook is a server-rendered web framework for Roc: typed routes, escaped HTML, forms with CSRF, SQLite and PostgreSQL, and durable steps. Join the waitlist for early access."

first_error : List((Str, Str)), Str -> Try(Str, [Missing])
first_error = |errors, field|
	match errors.find_first(|(name, _)| name == field) {
		Ok((_, message)) => Ok(message)
		Err(_) => Err(Missing)
	}

masthead : Html
masthead =
	Html.header(
		[Attr.class("masthead")],
		[
			Html.div(
				[Attr.class("wrap mast")],
				[
					Html.a([Attr.class("brand"), Attr.href("/")], [Html.i([Attr.class("mark"), Attr.aria("hidden", "true")], []), Html.text("Rook")]),
					Html.span([Attr.class("pill")], [Html.text("Early access")]),
					Html.a([Attr.class("mast-cta"), Attr.href("#join")], [Html.text("Join the waitlist")]),
				],
			),
		],
	)

hero : Views.Form -> Html
hero = |form|
	Html.section(
		[Attr.class("hero wrap")],
		[
			Html.div(
				[Attr.class("hero-copy")],
				[
					Html.p([Attr.class("eyebrow")], [Html.text("A web framework for Roc")]),
					Html.h1([], [Html.text("Server-rendered web apps, typed from route to row.")]),
					Html.p(
						[Attr.class("lede")],
						[Html.text("Rook gives Roc a router, HTML that escapes by default, forms with validation and CSRF, and SQLite or PostgreSQL. Each piece is a small package you import when an app needs it.")],
					),
					Views.signup(form),
				],
			),
			Html.div([Attr.class("hero-art"), Attr.aria("hidden", "true")], [Html.i([Attr.class("slab")], [])]),
		],
	)

code_section : Html
code_section =
	Html.section(
		[Attr.class("band")],
		[
			Html.div(
				[Attr.class("wrap split")],
				[
					Html.div(
						[],
						[
							Html.p([Attr.class("eyebrow")], [Html.text("This page runs on Rook")]),
							Html.h2([], [Html.text("Forms decode into types, not dictionaries.")]),
							Html.p(
								[],
								[Html.text("The waitlist form above is a Rook form. One schema trims and checks the fields, and reports every bad one at once. A cross-site post never reaches it: the CSRF middleware refuses it first.")],
							),
						],
					),
					Html.pre([Attr.class("code"), Attr.aria("label", "Roc code")], [Html.code([], [Html.text(snippet)])]),
				],
			),
		],
	)

snippet : Str
snippet =
	\\signup : Body.Schema({ email : Str, note : Str }, { email : Str, note : Str })
	\\signup = Schema.record({
	\\    email: Schema.email,
	\\    note: Schema.text({ trim: True, min_bytes: 0, max_bytes: 280 }),
	\\})
	\\
	\\routes = [
	\\    Route.get("/").handle(home!),
	\\    Route.post("/waitlist").body(Body.form(signup)).handle(join!),
	\\]

features_section : Html
features_section =
	Html.section(
		[Attr.class("wrap features"), Attr.aria("labelledby", "features-title")],
		[
			Html.p([Attr.class("eyebrow")], [Html.text("What’s in the box")]),
			Html.h2([Attr.id("features-title")], [Html.text("The parts a web app needs, and nothing it has to carry.")]),
			Html.ul(
				[Attr.class("grid")],
				features.map(
					|(title, body)|
						Html.li([], [Html.h3([], [Html.text(title)]), Html.p([], [Html.text(body)])]),
				),
			),
		],
	)

features : List((Str, Str))
features = [
	("Routes are values", "Named routes, captures, mounting and reverse routing. A detail route decodes its ID into the feature’s own type, so an invoice ID can’t reach an order link."),
	("HTML that escapes", "Build pages from Roc values. Text and attributes are escaped by default, and htmx helpers return fragments for partial requests."),
	("Forms, sessions, CSRF", "Typed form schemas with field-level errors, signed cookie sessions with flash messages, and CSRF checks on every unsafe browser request."),
	("SQLite and PostgreSQL", "Named parameters decoded into records, bounded reads, and ordered migrations that refuse to start when the applied history drifts."),
	("Durable steps and workflows", "An idempotency ledger for writes you can safely retry, plus optional Temporal and DBOS clients when a job outgrows one transaction."),
	("Generators and tests", "Scaffold a resource with its form, list and detail pages, print every route or an OpenAPI 3.1 document, and test the app in process."),
]

numbers_section : Html
numbers_section =
	Html.section(
		[Attr.class("band dark")],
		[
			Html.div(
				[Attr.class("wrap")],
				[
					Html.p([Attr.class("eyebrow")], [Html.text("Measured, not promised")]),
					Html.h2([], [Html.text("A native binary that answers in a fraction of a millisecond.")]),
					Html.dl(
						[Attr.class("stats")],
						[
							stat("0.19 ms", "Median response for a rendered manual page"),
							stat("0.38 ms", "Median SQLite write with a durable checkpoint"),
							stat("2,880 / s", "Manual pages served over one warm connection"),
						],
					),
					Html.p(
						[Attr.class("caveat")],
						[Html.text("500 sequential requests per operation over loopback HTTP on Linux x86-64. The benchmark script ships with Rook so you can run it on your own machine.")],
					),
				],
			),
		],
	)

stat : Str, Str -> Html
stat = |figure, label| Html.div([], [Html.dt([], [Html.text(figure)]), Html.dd([], [Html.text(label)])])

packages_section : Html
packages_section =
	Html.section(
		[Attr.class("wrap packages"), Attr.aria("labelledby", "packages-title")],
		[
			Html.p([Attr.class("eyebrow")], [Html.text("Import what you use")]),
			Html.h2([Attr.id("packages-title")], [Html.text("A SQLite app never loads a workflow client.")]),
			Html.table(
				[],
				[
					Html.thead([], [Html.tr([], [Html.th([], [Html.text("Package")]), Html.th([], [Html.text("What it adds")])])]),
					Html.tbody(
						[],
						libraries.map(|(name, what)| Html.tr([], [Html.td([], [Html.code([], [Html.text(name)])]), Html.td([], [Html.text(what)])])),
					),
				],
			),
		],
	)

libraries : List((Str, Str))
libraries = [
	("rook", "Router, requests and responses, HTML, forms, sessions, CSRF, middleware, testing"),
	("rook-server", "The native HTTP server, on Roc’s basic-webserver"),
	("rook-sql", "SQLite and PostgreSQL with migrations"),
	("rook-jobs", "Durable background jobs on SQLite, worked inside the server"),
	("rook-auth", "Password hashes and logins the server can end"),
	("rook-auth-sqlite", "rook-auth's logins and sign-in limits in SQLite"),
	("rook-auth-postgres", "rook-auth's logins and sign-in limits in PostgreSQL"),
	("rook-temporal", "A Temporal client and worker"),
	("rook-dbos", "Enqueue and signal DBOS workflows"),
]

closing : Html
closing =
	Html.section(
		[Attr.class("wrap closing")],
		[
			Html.h2([], [Html.text("Be first to build with Rook.")]),
			Html.p([], [Html.text("The first public release is on its way. Leave your email and we’ll send one note when it’s ready.")]),
			Html.a([Attr.class("button"), Attr.href("#join")], [Html.text("Join the waitlist")]),
		],
	)

footer : Html
footer =
	Html.footer(
		[Attr.class("footer")],
		[
			Html.div(
				[Attr.class("wrap")],
				[
					Html.p([], [Html.text("This page is a Rook app, and its waitlist is one SQLite table.")]),
				],
			),
		],
	)

expect {
	html = Html.render_document(Views.page(Views.blank(Testing.csrf_token)))
	html.contains("<html lang=\"en\">")
		and html.contains("<input type=\"hidden\" name=\"_csrf\" value=\"${Testing.csrf_token.to_str()}\">")
		and html.contains("action=\"/waitlist\"")
		and !html.contains("You’re on the list")
}

expect {
	html = Html.render(Views.signup({ ..Views.blank(Testing.csrf_token), email: "<b>@x", errors: [("email", "must be an email address")] }))
	html.contains("value=\"&lt;b&gt;@x\"")
		and html.contains("Email must be an email address.")
		and html.contains("aria-invalid=\"true\"")
}

expect {
	html = Html.render(Views.signup({ ..Views.blank(Testing.csrf_token), joined: Bool.True }))
	html.contains("You’re on the list.") and !html.contains("<form")
}
