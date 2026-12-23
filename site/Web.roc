import auth.Throttle
import rook.Instant
import rook.ClientAddress
import rook.App
import rook.Body
import rook.Codec
import rook.Csp
import rook.Csrf
import rook.Duration
import host.Deployment
import rook.Html
import rook.Middleware
import rook.Req
import rook.Res
import rook.Route
import rook.Session
import rook.Status
import rook.Testing
import rook.Validate
import host.Serve
import sql.Database
import Export
import Store
import Views
import "assets/site.css" as css : List(U8)
import "assets/mark.svg" as mark : List(U8)

Web :: [].{
	Context : {
		db : Database.Connection,
		session : Session.Config,
		csrf : Csrf.Config,
		site : Deployment,
		admin : Try(Codec.Digest, [Disabled]),
	}

	assets = Route.mount("/assets")

	routes =
		[
			Route.get("/").handle(|input| home!(input.request, input.context)),
			Route.post("/waitlist").body(Body.form(signup)).handle(join!),
			Route.get("/healthz").handle(|_| Ok(Res.text("ok").no_store())),
			Route.get("/admin/waitlist.csv").handle(|input| export!(input.request, input.context)),
			assets.get("/site.css").handle(|_| Ok(Res.bytes("text/css; charset=utf-8", css).cache_for(Duration.hours(1)))),
			assets.get("/mark.svg").handle(|_| Ok(Res.bytes("image/svg+xml", mark).cache_for(Duration.days(1)))),
		]

	web =
		App.new(routes)
			|> App.with_layer(
				Deployment.layer(|ctx| ctx.site, On("/healthz"))
					.then(Csrf.middleware(|ctx| ctx.csrf))
					.then(Middleware.etag()),
			)

	csp : Csp
	csp =
		Csp.empty
			.default_src(["'none'"])
			.style_src(["'self'"])
			.img_src(["'self'", "data:"])
			.form_action(["'self'"])
			.base_uri(["'none'"])
			.frame_ancestors(["'none'"])

	init! : { db : Database.Connection, site : Deployment, admin_token : Try(Str, [Disabled]) } => Try(Context, [Exit(I64)])
	init! = |{ db, site, admin_token }| {
		match Store.migrate!(db) {
			Ok(_) => {}
			Err(MigrationFailed(message)) => {
				Serve.log!("waitlist migration failed: ${message}")
				return Err(Exit(2))
			}
		}
		session = site.session()
		admin =
			match admin_token {
				Ok(token) if token.count_utf8_bytes() >= 32 => Ok(digest(token))
				Ok(_) => {
					Serve.log!("SITE_ADMIN_TOKEN must be at least 32 bytes; the export stays off")
					Err(Disabled)
				}

				Err(_) => Err(Disabled)
			}
		Ok({ db, session, csrf: Csrf.config(session), site, admin })
	}

	tests : List(Testing.Test(Context, _))
	tests = [
		Testing.test(
			"the page renders with the form, a CSRF field and strict headers",
			|client| {
				res = client.get!("/")
				Testing.status(res, 200)?
				Testing.body_contains(res, "Server-rendered web apps")?
				Testing.body_contains(res, "name=\"_csrf\"")?
				Testing.header(res, "Content-Security-Policy", "default-src 'none'; style-src 'self'; img-src 'self' data:; form-action 'self'; base-uri 'none'; frame-ancestors 'none'")?
				Testing.header(res, "X-Content-Type-Options", "nosniff")?
				Testing.body_lacks(res, "<script")?
				Testing.set_cookie(res, "session").map_ok(|_| {})
			},
		),
		Testing.test(
			"the stylesheet and mark are served",
			|client| {
				Testing.header(client.get!("/assets/site.css"), "Content-Type", "text/css; charset=utf-8")?
				Testing.status(client.get!("/assets/mark.svg"), 200)
			},
		),
		Testing.test(
			"joining stores the address once, lowercased, and thanks you",
			|client| {
				form = Testing.form_session!(client, "/")?
				res = client.send!(form.post_form("/waitlist", [("email", "  Ann@Example.COM "), ("note", "A billing API")]))
				Testing.redirects_to(res, "/#join")?
				after = Testing.set_cookie(res, "session")?
				page = client.send!(Req.get("/").with_cookie("session", after))
				Testing.body_contains(page, "You’re on the list.")?
				Testing.body_lacks(page, "action=\"/waitlist\"")?
				second = Testing.form_session!(client, "/")?
				again = client.send!(second.post_form("/waitlist", [("email", "ann@example.com")]))
				Testing.redirects_to(again, "/#join")?
				count = Store.count!(client.context().db) ? |_| "could not count"
				Testing.equal(count, 1)?
				rows = Store.page_after!(client.context().db, 0) ? |_| "could not read"
				Testing.equal(rows.map(|row| (row.email, row.note)), [("ann@example.com", "A billing API")])
			},
		),
		Testing.test(
			"a bad address re-renders the form with the error, keeping the input escaped",
			|client| {
				form = Testing.form_session!(client, "/")?
				res = client.send!(form.post_form("/waitlist", [("email", "<b>nope"), ("note", "x")]))
				Testing.status(res, 422)?
				Testing.body_contains(res, "Email must be an email address.")?
				Testing.body_contains(res, "value=\"&lt;b&gt;nope\"")?
				Testing.body_contains(res, "value=\"x\"")
			},
		),
		Testing.test(
			"a note over 280 characters is refused",
			|client| {
				form = Testing.form_session!(client, "/")?
				res = client.send!(form.post_form("/waitlist", [("email", "long@example.com"), ("note", Str.repeat("x", 281))]))
				Testing.status(res, 422)?
				Testing.body_contains(res, "That answer must be at most 280 characters.")
			},
		),
		Testing.test(
			"a filled-in trap field looks like success and stores nothing",
			|client| {
				form = Testing.form_session!(client, "/")?
				before = Store.count!(client.context().db) ? |_| "could not count"
				res = client.send!(form.post_form("/waitlist", [("email", "bot@example.com"), ("website", "http://spam.example")]))
				Testing.redirects_to(res, "/#join")?
				after = Store.count!(client.context().db) ? |_| "could not count"
				Testing.equal(after, before)
			},
		),
		Testing.test(
			"a POST without the CSRF token, or from another site, is refused",
			|client| {
				Testing.status(client.post_form!("/waitlist", [("email", "x@example.com")]), 403)?
				form = Testing.form_session!(client, "/")?
				forged = form.post_form("/waitlist", [("email", "x@example.com")]).with_header("Sec-Fetch-Site", "cross-site").with_header("Origin", "https://evil.example")
				Testing.status(client.send!(forged), 403)?
				foreign = form.post_form("/waitlist", [("email", "x@example.com")]).with_header("Host", "localhost").with_header("Origin", "https://evil.example")
				Testing.status(client.send!(foreign), 403)
			},
		),
		Testing.test(
			"each response has a request id, and an error is not stored",
			|client| {
				Testing.header(client.send!(Req.get("/").with_header("X-Request-Id", "req-7")), "X-Request-Id", "req-7")?
				Testing.header(client.get!("/no-such-page"), "Cache-Control", "no-store")
			},
		),
		Testing.test(
			"only the site's own host names are answered",
			|client| {
				Testing.status(client.send!(Req.get("/").with_header("Host", "evil.example")), 400)?
				Testing.status(client.send!(Req.get("/").with_header("Host", "localhost")), 200)?
				Testing.status(client.send!(Req.get("/healthz").with_header("Host", "localhost:8000")), 200)?
				Testing.status(client.send!(Req.get("/healthz").with_header("Host", "172.19.0.2:8080")), 200)
			},
		),
		Testing.test(
			"the export needs the token, and quotes cells a spreadsheet would run",
			|client| {
				Testing.status(client.get!("/admin/waitlist.csv"), 401)?
				Testing.status(client.send!(Req.get("/admin/waitlist.csv").with_header("Authorization", "Bearer wrong")), 401)?
				_ = Store.join!(client.context().db, { email: "csv@example.com", note: "=HYPERLINK(\"x\")" }) ? |_| "could not join"
				res = client.send!(Req.get("/admin/waitlist.csv").with_header("Authorization", "Bearer ${test_admin_token}"))
				Testing.status(res, 200)?
				Testing.header(res, "Content-Type", "text/csv; charset=utf-8")?
				Testing.body_contains(res, "id,email,note,created_at\r\n")?
				Testing.body_contains(res, "csv@example.com,\"'=HYPERLINK(\"\"x\"\")\"")
			},
		),
		Testing.test(
			"the export authenticates before parsing a cursor and returns bounded pages",
			|client| {
				request = |path| Req.get(path).with_header("Authorization", "Bearer ${test_admin_token}")
				bad = "/admin/waitlist.csv?after=-1"
				Testing.status(client.get!(bad), 401)?
				Testing.status(client.send!(request(bad)), 400)?
				var $n = 0.U64
				for _ in List.repeat(0, Store.page_size + 1) {
					$n = $n + 1
					_ = Store.join!(client.context().db, { email: "page-${$n.to_str()}@example.com", note: "" }) ? |_| "could not join"
				}
				first = client.send!(request("/admin/waitlist.csv"))
				Testing.status(first, 200)?
				Testing.body_lacks(first, "page-101@example.com")?
				next = first.header("X-Next-After") ? |_| "missing cursor"
				last = client.send!(request("/admin/waitlist.csv?after=${next}"))
				Testing.lacks_header(last, "X-Next-After")?
				Testing.body_lacks(last, "page-1@example.com")?
				Testing.body_contains(last, "page-101@example.com")
			},
		),
		Testing.test(
			"valid submissions share a five per minute client budget",
			|client| {
				store = Store.throttle(client.context().db)
				addr = ClientAddress.parse("203.0.113.9") ? |_| "invalid test address"
				req = Req.get("/").with_client_address(addr).with_time(Instant.from_unix_seconds(1800000000))
				for _ in List.repeat(0, 5) {
					match admit!(req, store) ? |_| "storage failed" {
						Allowed => {}
						Limited(_) => return Err("limited too soon")
					}
				}
				match admit!(req, store) ? |_| "storage failed" {
					Allowed => Err("sixth admission succeeded")
					Limited(wait) => Testing.equal(wait.to_seconds_rounded_up(), 60)
				}
			},
		),
		Testing.test(
			"without a token the export does not exist",
			|client| {
				context = client.context()
				closed = Testing.client(web, { ..context, admin: Err(Disabled) })
				Testing.status(closed.send!(Req.get("/admin/waitlist.csv").with_header("Authorization", "Bearer ${test_admin_token}")), 404)
			},
		),
		Testing.test(
			"HSTS is sent only behind HTTPS",
			|client| {
				Testing.lacks_header(client.get!("/"), "Strict-Transport-Security")?
				context = client.context()
				production = Deployment.production({ keys: context.session.keys, csp, origins: ["https://rook.test"], proxy: NoProxy })?
				session = production.session()
				secure = Testing.client(web, { ..context, site: production, session, csrf: Csrf.config(session) })
				Testing.status(secure.get!("/"), 400)?
				Testing.status(secure.send!(Req.get("/").with_header("Host", "localhost")), 400)?
				page = secure.send!(Req.get("/").with_header("Host", "rook.test"))
				Testing.status(page, 200)?
				Testing.that(page.header_all("Set-Cookie").any(|cookie| cookie.contains("Secure")), "missing secure session cookie")?
				Testing.header(secure.get!("/healthz"), "Strict-Transport-Security", "max-age=31536000")
			},
		),
	]

	test_admin_token : Str
	test_admin_token = "a-test-admin-token-that-is-at-least-32-bytes"
}

signup : Body.Schema({ email : Str, note : Str, website : Str }, { email : Str, note : Str })
signup = Body.fields(
	{ email: "", note: "", website: "" },
	|raw| {
		email = raw.email.trim().with_ascii_lowercased()
		note = raw.note.trim()
		errors = [
			Validate.field("email", if (email.is_empty()) Err("is required") else Validate.email(email)),
			Validate.field("note", Validate.max_length(note, Views.max_note)),
		].join()
		if (errors.is_empty()) Ok({ email, note }) else Err(errors)
	},
)

home! : Req, Web.Context => Try(Res, _)
home! = |req, ctx| render!(req, ctx, 200, |token| Views.blank(token))

render! : Req, Web.Context, Status, (Csrf.Token -> Views.Form) => Try(Res, _)
render! = |req, ctx, status, form_for| {
	(flashes, rest) = Session.load(req, ctx.session).take_flash()
	(token, with_token) = Csrf.token(req, rest, ctx.csrf)?
	form = form_for(token)
	joined = flashes.any(|(kind, _)| kind == "joined")
	res = Html.document_response(Views.page({ ..form, joined: form.joined or joined })).with_status(status).no_store()
	Session.save(res, with_token, ctx.session)
}

# Count every valid submission, including duplicates, before writing.
admit! : Req, Throttle.Storage => Try([Allowed, Limited(Duration)], [Unavailable])
admit! = |req, store| {
	minute = Duration.minutes(1)
	global = Throttle.global({ max_failures: 60, window: minute })
	daily = Throttle.global({ max_failures: 1000, window: Duration.days(1) })
	others = match req.client_address() {
		Ok(addr) => [daily, Throttle.per_client(addr, { max_failures: 5, window: minute })]
		Err(_) => [daily]
	}
	now = req.time() ? |_| Unavailable
	match Throttle.begin!(store, Throttle.Limits.new(global, others), now)? {
		Blocked(wait) => Ok(Limited(wait))
		Allowed(attempt) => {
			Throttle.finish!(store, attempt, Charged)?
			Ok(Allowed)
		}
	}
}

join! = |{ request, context, body, .. }| {
	raw = body.input()?
	if !raw.website.trim().is_empty() {
		return thanks(request, context)
	}
	match body.validate(raw) {
		Ok(input) => {
			match admit!(request, Store.throttle(context.db))? {
				Limited(wait) => return Ok(Res.too_many_requests(wait))
				Allowed => Store.join!(context.db, input)?
			}
			thanks(request, context)
		}

		Err(errors) =>
			render!(request, context, 422, |token| { ..Views.blank(token), email: raw.email, note: raw.note, errors })
	}
}

thanks : Req, Web.Context -> Try(Res, _)
thanks = |req, ctx| {
	session = Session.load(req, ctx.session).flash({ kind: "joined", message: "yes" })
	Session.save(Res.redirect("/#join"), session, ctx.session)
}

export! : Req, Web.Context => Try(Res, _)
export! = |req, ctx| {
	expected =
		match ctx.admin {
			Ok(hash) => hash
			Err(Disabled) => return Err(NotFound)
		}
	given = req.bearer_token() ? |_| Unauthorized
	if digest(given) != expected {
		return Err(Unauthorized)
	}
	after = Export.cursor(req) ? |_| BadRequest("invalid waitlist cursor")
	rows = Store.page_after!(ctx.db, after)?
	lines = rows.map(|row| Str.join_with([row.id.to_str(), Export.cell(row.email), Export.cell(row.note), Export.cell(row.created_at)], ","))
	body = Str.join_with(["id,email,note,created_at"].concat(lines), "\r\n").concat("\r\n")
	res = Res.bytes("text/csv; charset=utf-8", body.to_utf8())
		.add_header("Content-Disposition", "attachment; filename=\"rook-waitlist.csv\"")
		.no_store()
	match rows.last() {
		Ok(last) if rows.len() == Store.page_size => Ok(res.add_header("X-Next-After", last.id.to_str()))
		_ => Ok(res)
	}
}

digest : Str -> Codec.Digest
digest = |text| Codec.sha256(text.to_utf8())
