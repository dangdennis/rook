import Attr
import Html
import Req
import Res

## Serve [Inertia](https://inertiajs.com) pages: the HTML shell for the first load, JSON
## for visits, partial reloads, and a reload when the client's assets are old.
##
## ```roc
## orders : Inertia.App
## orders = Inertia.App.new({ version: "1", title: "Orders", asset: "/assets/app.js" })
##
## show : Str, p -> Inertia.Page(p)
## show = |id, props| Inertia.page({ component: "Orders/Show", url: "/orders/${id}", props })
##
## show_order! = |req, id| {
##     summary = show(id, { id })
##     if Inertia.wants(req, summary, "events") {
##         respond(req, show(id, { id, events: Db.events!(id) }))
##     } else {
##         respond(req, summary)
##     }
## }
##
## respond = |req, pg|
##     match Inertia.mode(orders, req) {
##         Visit => Inertia.visit(orders, pg)
##         Reload => Inertia.reload(pg)
##         Shell | Template => Inertia.shell(orders, pg)
##     }
## ```
##
## Call these functions only after authorization.
Inertia :: [].{

	App :: { version : Str, title : Str, asset : Str }.{

		## The asset is a script URL that you trust.
		new : { version : Str, title : Str, asset : Str } -> App
		new = |{ version, title, asset }| App.{ version, title, asset: Attr.safe_url(asset) }
	}

	## A page: the client component that shows it, its URL and its props.
	Page(p) :: { component : Str, url : Str, props : p, deferred : List((Str, List(Str))) }.{

		## Tell the client to load these props in a later partial reload, as the named
		## group: `pg.with_deferred("history", ["events"])`.
		with_deferred : Page(p), Str, List(Str) -> Page(p)
		with_deferred = |pg, group, names| {
			Page.{ component, url, props, deferred } = pg
			Page.{ component, url, props, deferred: deferred.append((group, names)) }
		}
	}

	## The response a request wants: the page as JSON (`Visit`), a reload for old assets
	## (`Reload`) or the HTML shell for a first load (`Shell`). `mode` never gives
	## `Template`, which is for an app's own HTML.
	Mode : [Template, Visit, Reload, Shell]

	page : { component : Str, url : Str, props : p } -> Page(p)
	page = |{ component, url, props }| Page.{ component, url, props, deferred: [] }

	## The response that the request wants. Only a GET with an old `X-Inertia-Version`
	## gets `Reload`.
	mode : App, Req -> Mode
	mode = |application, req|
		if req.header("X-Inertia") != Ok("true") {
			Shell
		} else {
			match req.header("X-Inertia-Version") {
				Ok(sent) if sent != application.version and req.method_str() == "GET" => Reload
				_ => Visit
			}
		}

	## Whether the request names this component and has a partial-data header.
	## Use `wants` to select props: it requires exactly one such header.
	partial : Req, Page(_) -> Bool
	partial = |req, pg|
		req.header("X-Inertia-Partial-Component") == Ok(pg.component)
			and req.header("X-Inertia-Partial-Data").is_ok()

	## Whether the response must include `prop`: always, except in a partial reload of
	## this component that does not ask for it. With repeated partial-data headers, keep
	## all props.
	wants : Req, Page(_), Str -> Bool
	wants = |req, pg, prop|
		if req.header("X-Inertia-Partial-Component") != Ok(pg.component) {
			Bool.True
		} else {
			match req.header_all("X-Inertia-Partial-Data") {
				[names] => names.split_on(",").any(|name| name.trim() == prop)
				_ => Bool.True
			}
		}

	## Add the `Vary: X-Inertia` and `Cache-Control: private, no-store` that every
	## Inertia response needs, replacing any `Cache-Control`.
	private_page : Res -> Res
	private_page = |res| res.add_vary("X-Inertia").set_header("Cache-Control", "private, no-store")

	## A 409 that makes the client load the page again with new assets.
	reload : Page(_) -> Res
	reload = |pg| private_page(Res.new(409).add_header("X-Inertia-Location", Attr.safe_url(pg.url)))

	visit : App, Page(_) -> Res
	visit = |application, pg| {
		res = Res.bytes("application/json", page_json(application, pg).to_utf8())
		private_page(res.add_header("X-Inertia", "true"))
	}

	## The HTML shell for a first load, without server-side rendering.
	shell : App, Page(_) -> Res
	shell = |application, pg| rendered_shell(application, pg, Html.none)

	## The HTML shell with markup from a server-side renderer. Wrap markup from a
	## trusted renderer in `Html.unsafe_raw`.
	rendered_shell : App, Page(_), Html -> Res
	rendered_shell = |application, pg, markup| {
		json = Html.script_json(page_json(application, pg))
		title = Html.escape(application.title)
		asset = Html.escape(application.asset)
		shell_html = Str.join_with(
			[
				"<!doctype html><meta charset=utf-8><title>${title}</title>",
				"<script type=application/json data-page=app>${json}</script>",
				"<div id=app>${markup.render()}</div>",
				"<script type=module src=\"${asset}\"></script>",
			],
			"",
		)
		private_page(Res.html(shell_html))
	}

	page_json : App, Page(_) -> Str
	page_json = |application, pg| {
		deferred =
			if pg.deferred.is_empty() {
				""
			} else {
				groups = pg.deferred.map(|(group, names)| "${Json.to_str(group)}:${Json.to_str(names)}")
				",\"deferredProps\":{${Str.join_with(groups, ",")}}"
			}
		fields = [
			"\"component\":${Json.to_str(pg.component)}",
			"\"props\":${Json.to_str(pg.props)}",
			"\"url\":${Json.to_str(pg.url)}",
			"\"version\":${Json.to_str(application.version)}",
		]
		"{${Str.join_with(fields, ",")}${deferred}}"
	}
}

test_app : Inertia.App
test_app = Inertia.App.new({ version: "7", title: "Orders & more", asset: "/assets/app.js" })

test_page : Inertia.Page({ id : Str })
test_page = Inertia.page({ component: "Orders/Show", url: "/orders/1", props: { id: "1" } })

expect Inertia.mode(test_app, Req.get("/orders/1")) == Shell
expect Inertia.mode(test_app, Req.get("/orders/1").with_header("X-Inertia", "true")) == Visit
expect Inertia.mode(test_app, Req.get("/orders/1").with_header("x-inertia", "true")) == Visit
expect Inertia.mode(test_app, Req.get("/orders/1").with_header("X-Inertia", "true").with_header("X-Inertia-Version", "7")) == Visit
expect Inertia.mode(test_app, Req.get("/orders/1").with_header("X-Inertia", "true").with_header("x-inertia-version", "6")) == Reload
expect Inertia.mode(test_app, Req.post("/orders/1").with_header("X-Inertia", "true").with_header("X-Inertia-Version", "6")) == Visit

expect {
	partial = Req.get("/orders/1").with_header("X-Inertia", "true").with_header("X-Inertia-Partial-Component", "Orders/Show").with_header("x-inertia-partial-data", "id, events")
	other = Req.get("/orders/1").with_header("X-Inertia-Partial-Component", "Orders/List").with_header("X-Inertia-Partial-Data", "id")
	Inertia.partial(partial, test_page)
		and Inertia.wants(partial, test_page, "events")
		and !Inertia.wants(partial, test_page, "history")
		and !Inertia.partial(other, test_page)
		and Inertia.wants(other, test_page, "history")
		and Inertia.wants(Req.get("/orders/1"), test_page, "history")
}

expect {
	res = Inertia.visit(test_app, test_page)
	res.header("X-Inertia") == Ok("true")
		and res.header("Vary") == Ok("X-Inertia")
		and res.header("Cache-Control") == Ok("private, no-store")
		and res.header("Content-Type") == Ok("application/json")
		and res.body_text() == "{\"component\":\"Orders/Show\",\"props\":{\"id\":\"1\"},\"url\":\"/orders/1\",\"version\":\"7\"}"
}

expect Inertia.page_json(test_app, test_page) == Inertia.visit(test_app, test_page).body_text()
expect Inertia.visit(test_app, test_page.with_deferred("history", ["events"])).body_text().ends_with(",\"version\":\"7\",\"deferredProps\":{\"history\":[\"events\"]}}")

expect {
	res = Inertia.reload(test_page)
	res.status() == 409 and res.header("X-Inertia-Location") == Ok("/orders/1")
}

expect Inertia.reload(Inertia.page({ component: "X", url: "javascript:alert(1)", props: {} })).header("X-Inertia-Location") == Ok("about:invalid#blocked")

expect {
	body = Inertia.shell(test_app, Inertia.page({ component: "Orders/Show", url: "/orders/1", props: { note: "</script><b>" } })).body_text()
	body.contains("<title>Orders &amp; more</title>")
		and body.contains("data-page=app>{\"component\":\"Orders/Show\",\"props\":{\"note\":\"\\u003c/script\\u003e\\u003cb\\u003e\"}")
		and body.contains("<div id=app></div>")
		and body.contains("<script type=module src=\"/assets/app.js\">")
}

expect Inertia.rendered_shell(test_app, test_page, Html.text("<b>")).body_text().contains("<div id=app>&lt;b&gt;</div>")
expect Inertia.rendered_shell(test_app, test_page, Html.unsafe_raw("<main>ssr</main>")).body_text().contains("<div id=app><main>ssr</main></div>")
expect Inertia.App.new({ version: "1", title: "T", asset: "javascript:alert(1)" }) |> Inertia.shell(test_page) |> Res.body_text |> Str.contains("src=\"about:invalid#blocked\"")
expect Inertia.private_page(Res.text("x").add_header("Vary", "Accept")).header_all("Vary") == ["Accept, X-Inertia"]
expect Inertia.private_page(Res.text("x").add_header("Vary", "x-inertia")).header_all("Vary") == ["x-inertia"]
expect Inertia.private_page(Res.text("x").no_store()).header_all("Cache-Control") == ["private, no-store"]
expect Inertia.private_page(Res.text("x").set_header("Cache-Control", "public, max-age=60")).header_all("Cache-Control") == ["private, no-store"]
