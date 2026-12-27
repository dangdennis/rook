app [Context, program] {
	host: "../../../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-f469251/7rhu4DkuMb9V6ToFvQfHM9cpXhQQuXz9EKGkdC8qZGKo.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../../libraries/rook/main.roc",
}

import rook.Layer
import rook.Attr
import rook.Route
import rook.Html
import rook.Res
import host.Serve
import host.Starter
import Phrases

Context : Serve.Running({})

home = Route.get("/")

chapter = Route.get("/chapters").capture_with("slug", Route.slug)

page = |title, nodes| Html.document_response(Html.page({ title, head: [], body: [Html.main([], nodes)] }))

index! = |_input| Ok(
	page(
		"Pocket Vietnamese",
		[
			Html.h1([], [Html.text("Pocket Vietnamese")]),
			Html.p([], [Html.text("Choose a conversation to open its phrase cards.")]),
			Html.ul([], Phrases.chapters.map(|c| Html.li([], [Html.a([Attr.href(chapter.href(c.slug))], [Html.text(c.title)])]))),
		],
	),
)

show! = |input| {
	c = Phrases.find(input.params) ?? (return Ok(Res.not_found()))
	cards = c.phrases.map(
		|phrase| Html.li(
			[],
			[
				Html.strong([Attr.attr("lang", "vi")], [Html.text(phrase.vi)]),
				Html.p([], [Html.text(phrase.en)]),
			],
		),
	)
	Ok(
		page(
			c.title,
			[
				Html.a([Attr.href(home.href({}))], [Html.text("All conversations")]),
				Html.h1([], [Html.text(c.title)]),
				Html.p([], [Html.text(c.intro)]),
				Html.ol([], cards),
			],
		),
	)
}

actions = [home.handle(index!), chapter.handle(show!)]

routes = Route.registry(Layer.public(actions))

catalog = routes.entries()

program = Starter.program(routes, || Ok({}))
