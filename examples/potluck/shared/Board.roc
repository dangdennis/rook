import html.Attribute
import html.Event
import html.Html
import Dish

## The page's state and how it looks. The server renders `view` into the page,
## and the browser takes that markup over and keeps it up to date.
Board :: [].{
	Model : {
		dishes : List(Dish.Saved),
		cook : Str,
		name : Str,
		serves : Str,
		errors : Dish.Errors,
		status : [Ready, Busy, Failed(Str)],
	}

	Msg : [CookTyped(Str), NameTyped(Str), ServesTyped(Str), Submitted, Removed(I64)]

	start : List(Dish.Saved) -> Board.Model
	start = |dishes| { dishes, cook: "", name: "", serves: "4", errors: [], status: Ready }

	## The form as a dish, with the errors to show when it isn't one yet.
	entered : Board.Model -> Try(Dish.New, Dish.Errors)
	entered = |model| Dish.check({ cook: model.cook, name: model.name, serves: I64.from_str(model.serves.trim()) ?? 0 })

	view : Board.Model -> Html(Board.Msg)
	view = |model| {
		busy = model.status == Busy
		Html.main(
			[],
			[
				Html.h1([], [Html.text("Potluck")]),
				Html.p([Attribute.class("total"), Attribute.attribute("role", "status")], [Html.text(summary(model.dishes))]),
				Html.ul([Attribute.class("dishes")], model.dishes.map(|dish| Html.keyed(dish.id.to_str(), row(dish, busy)))),
				Html.form(
					[Attribute.on_submit(Submitted)],
					[
						field(model, { name: "cook", label: "Your name", kind: "text", value: model.cook }, |typed| CookTyped(typed)),
						field(model, { name: "name", label: "What you're bringing", kind: "text", value: model.name }, |typed| NameTyped(typed)),
						field(model, { name: "serves", label: "Serves", kind: "number", value: model.serves }, |typed| ServesTyped(typed)),
						Html.button([Attribute.type("submit"), Attribute.disabled(busy)], [Html.text(if (busy) "Saving…" else "Bring it")]),
					],
				),
				Html.p(
					[Attribute.class("problem"), Attribute.attribute("role", "alert")],
					[
						Html.text(
							match model.status {
								Failed(message) => message
								_ => ""
							},
						),
					],
				),
			],
		)
	}
}

row : Dish.Saved, Bool -> Html(Board.Msg)
row = |dish, busy|
	Html.li(
		[],
		[
			Html.strong([], [Html.text(dish.name)]),
			Html.span([], [Html.text("${dish.cook} · serves ${dish.serves.to_str()}")]),
			Html.button([Attribute.aria("label", "Remove ${dish.name}"), Attribute.disabled(busy), Event.on_click(Removed(dish.id))], [Html.text("✕")]),
		],
	)

field : Board.Model, { name : Str, label : Str, kind : Str, value : Str }, (Str -> Board.Msg) -> Html(Board.Msg)
field = |model, { name, label, kind, value }, typed| {
	problems = model.errors.keep_if(|(at, _)| at == name).map(|(_, message)| message)
	Html.label(
		[],
		[
			Html.text(label),
			Html.input([Attribute.name(name), Attribute.type(kind), Attribute.value(value), Attribute.aria("invalid", if (problems.is_empty()) "false" else "true"), Event.on_input(typed)]),
			Html.small([], [Html.text(Str.join_with(problems, ", "))]),
		],
	)
}

summary : List(Dish.Saved) -> Str
summary = |dishes|
	match dishes.len() {
		0 => "Nobody is bringing anything yet."
		1 => "1 dish, enough for ${Dish.total(dishes).to_str()}."
		count => "${count.to_str()} dishes, enough for ${Dish.total(dishes).to_str()}."
	}

expect Board.entered({ ..Board.start([]), cook: "Ada", name: "Dal" }) == Ok({ cook: "Ada", name: "Dal", serves: 4 })
expect Board.entered({ ..Board.start([]), cook: "Ada", name: "Dal", serves: "lots" }) == Err([("serves", "must be from 1 to 50")])

expect {
	html = Html.render(Board.view(Board.start([{ id: 1, cook: "Ada", name: "<Dal>", serves: 4 }])))
	html.contains("&lt;Dal&gt;") and html.contains("1 dish, enough for 4.")
}
