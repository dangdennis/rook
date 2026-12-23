import rook.Attr
import rook.Html

Views :: [].{
	wall = |rows, action| {
		notes = rows.map(
			|row| Html.li(
				[],
				[
					Html.strong([], [Html.text(row.author)]),
					Html.p([], [Html.text(row.message)]),
				],
			),
		)
		form = Html.form(
			[Attr.method("post"), Attr.action(action)],
			[
				Html.p([], [Html.label([], [Html.text("Your name "), Html.input([Attr.name("author"), Attr.attr("required", "")])])]),
				Html.p([], [Html.label([], [Html.text("Your message "), Html.textarea([Attr.name("message"), Attr.attr("required", "")], [])])]),
				Html.button([Attr.type_("submit")], [Html.text("Sign the guestbook")]),
			],
		)
		Html.document_response(
			Html.page({
				title: "The guestbook",
				head: [],
				body: [
					Html.main(
						[],
						[
							Html.h1([], [Html.text("The guestbook")]),
							Html.p([], [Html.text("Leave a note for the next visitor.")]),
							form,
							Html.h2([], [Html.text("Latest entries")]),
							if rows.is_empty() {
								Html.p([], [Html.text("Be the first to sign.")])
							} else {
								Html.ol([], notes)
							},
						],
					),
				],
			}),
		)
	}
}
