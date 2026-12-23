import rook.Attr
import rook.Route
import rook.Html
import rook.Res
import Catalog

CatalogWeb :: [].{
	home = Route.get("/")

	tool = Route.get("/tools").capture_with("id", Catalog.ToolId.codec)

	Comparison : { left : Catalog.ToolId, right : Catalog.ToolId }

	compare : Route.Endpoint(Comparison)
	compare = Route.get("/tools/:left/compare/:right").params({ left: Catalog.ToolId.codec, right: Catalog.ToolId.codec })

	compare! = |input| {
		left = Catalog.find!(input.context.db, input.params.left) ?? (return Ok(Res.server_error()))
		first = left.first() ?? (return Ok(Res.not_found()))
		right = Catalog.find!(input.context.db, input.params.right) ?? (return Ok(Res.server_error()))
		second = right.first() ?? (return Ok(Res.not_found()))
		Ok(Res.json({ left: first, right: second }))
	}

	list! = |input| {
		rows = Catalog.all!(input.context.db) ?? (return Ok(Res.server_error()))
		links = rows.map(
			|row| {
				id = Catalog.ToolId.parse(row.slug) ?? (return Html.text(row.label))
				Html.li([], [Html.a([Attr.href(tool.href(id))], [Html.text(row.label)]), Html.text(" — ".concat(row.status))])
			},
		)
		Ok(
			Html.document_response(
				Html.page({
					title: "Tool crib",
					head: [],
					body: [
						Html.main(
							[],
							[
								Html.h1([], [Html.text("Workshop tool crib")]),
								Html.p([], [Html.text("Browse the shared tools. Members can check one out through the lending API.")]),
								Html.ul([], links),
							],
						),
					],
				}),
			),
		)
	}

	detail! = |input| {
		rows = Catalog.find!(input.context.db, input.params) ?? (return Ok(Res.server_error()))
		row = rows.first() ?? (return Ok(Res.not_found()))
		Ok(Res.json(row))
	}

	actions = [home.handle(list!), tool.handle(detail!), compare.handle(compare!)]
}

expect match (Catalog.ToolId.parse("socket-set"), Catalog.ToolId.parse("cordless-drill")) {
	(Ok(left), Ok(right)) => CatalogWeb.compare.href({ left, right }) == Ok("/tools/socket-set/compare/cordless-drill")
	_ => False
}
