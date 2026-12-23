import pf.Http
import http.Request
import http.Response
import Store
import rook.Inertia
import rook.Html
import rook.Res

Views :: [].{

	orders : Inertia.App
	orders = Inertia.App.new({ version: "1", title: "Order", asset: "/assets/app.js" })

	show : Str, p -> Inertia.Page(p)
	show = |id, props| Inertia.page({ component: "Orders/Show", url: "/orders/${id}", props })

	summary : Str -> Res
	summary = |id| Inertia.visit(orders, show(id, { id, errors: {} }))

	shell! = |pg, ssr| {
		if !ssr {
			return Inertia.shell(orders, pg)
		}
		req = Request.from_method(POST).with_uri("http://127.0.0.1:13714/render").add_header("Content-Type", "application/json").with_body(Inertia.page_json(orders, pg).to_utf8())
		markup = match Http.send_with!(req, Http.default_config.with_timeout_millis(750).with_max_response_bytes(262144)) {
			Ok(res) if Response.status(res) == 200 => Str.from_utf8(Response.body(res)) ?? ""
			_ => ""
		}
		Inertia.rendered_shell(orders, pg, Html.unsafe_raw(markup))
	}

	deferred! : Str, Inertia.Mode, Bool => Res
	deferred! = |id, mode, ssr| {
		pg = show(id, { id, errors: {} }).with_deferred("history", ["events"])
		if mode == Shell {
			shell!(pg, ssr)
		} else {
			Inertia.visit(orders, pg)
		}
	}

	page! : Str, List(Store.Event), Inertia.Mode, Bool => Res
	page! = |id, events, mode, ssr| {
		pg = show(id, { id, events, errors: {} })
		match mode {
			Template => Inertia.private_page(Html.document_response(Html.page({ title: "Order", head: [], body: [Html.h1([], [Html.text(id)]), Html.ul([], events.map(|e| Html.li([], [Html.text(e.stage)])))] })))
			Visit => Inertia.visit(orders, pg)
			Reload => Inertia.reload(pg)
			Shell => shell!(pg, ssr)
		}
	}
}
