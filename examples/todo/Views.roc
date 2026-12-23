import rook.Attr
import rook.Csrf
import rook.Html
import rook.Htmx
import rook.Testing
import Store

Views :: [].{

	page : { todos : List(Store.Todo), flashes : List((Str, Str)), token : Csrf.Token, title : Str, errors : List(Str) } -> Html.Document
	page = |{ todos, flashes, token, title, errors }|
		Html.page({
			title: "Todos",
			head: [
				Html.link([Attr.rel("stylesheet"), Attr.href("/assets/app.css")]),
				Html.meta([Attr.name("htmx-config"), Attr.content("{\"includeIndicatorStyles\":false}")]),
				Htmx.script,
			],
			body: [
				Html.main(
					[Htmx.headers([(Csrf.header_name, token.to_str())])],
					[
						Html.h1([], [Html.text("Todos")]),
						Html.fragment(flashes.map(|(kind, message)| Html.p([Attr.class("flash ${kind}"), Attr.role("status")], [Html.text(message)]))),
						new_form(token, title, errors),
						Html.ul([Attr.id("todos")], todos.map(|todo| row(todo, token))),
						Html.when(todos.is_empty(), Html.p([Attr.class("empty")], [Html.text("Nothing to do.")])),
						Html.footer([], [Html.text("${remaining(todos).to_str()} left · "), Html.a([Attr.href("/api/todos")], [Html.text("JSON API")])]),
					],
				),
			],
		})

	row : Store.Todo, Csrf.Token -> Html
	row = |todo, token| {
		id = todo.id.to_str()
		toggle_label = if (todo.done) "Mark as not done" else "Mark as done"
		box = if (todo.done) "☑" else "☐"
		Html.li(
			[Attr.id("todo-${id}"), Attr.classes([("done", todo.done)])],
			[
				Html.form(
					[Attr.method("post"), Attr.action("/todos/${id}/toggle"), Htmx.post("/todos/${id}/toggle"), Htmx.target("#todo-${id}"), Htmx.swap(OuterHTML)],
					[
						Csrf.hidden_input(token),
						Html.button([Attr.class("toggle"), Attr.aria("label", toggle_label)], [Html.text(box)]),
					],
				),
				Html.span([Attr.class("title")], [Html.text(todo.title)]),
				Html.form(
					[Attr.method("post"), Attr.action("/todos/${id}"), Htmx.delete("/todos/${id}"), Htmx.target("#todo-${id}"), Htmx.swap(OuterHTML), Htmx.confirm("Delete “${todo.title}”?")],
					[
						Csrf.hidden_input(token),
						Html.input([Attr.type_("hidden"), Attr.name("_method"), Attr.value("DELETE")]),
						Html.button([Attr.class("delete"), Attr.aria("label", "Delete")], [Html.text("✕")]),
					],
				),
			],
		)
	}

	new_form : Csrf.Token, Str, List(Str) -> Html
	new_form = |csrf_token, title, errors|
		Html.form(
			[Attr.method("post"), Attr.action("/todos"), Attr.class("new")],
			[
				Csrf.hidden_input(csrf_token),
				Html.input([
					Attr.name("title"),
					Attr.value(title),
					Attr.placeholder("What needs doing?"),
					Attr.aria("label", "New todo"),
					Attr.maxlength(200),
					Attr.autofocus,
					Attr.when(!errors.is_empty(), Attr.aria("invalid", "true")),
				]),
				Html.button([], [Html.text("Add")]),
				Html.fragment(errors.map(|e| Html.p([Attr.class("error")], [Html.text("Title ${e}")]))),
			],
		)
}

remaining : List(Store.Todo) -> U64
remaining = |todos| todos.count_if(|t| !t.done)

expect {
	html = Html.render(Views.row({ id: 7, title: "<b>milk</b>", done: Bool.True }, Testing.csrf_token))
	field = "<input type=\"hidden\" name=\"_csrf\" value=\"${Testing.csrf_token.to_str()}\">"
	html.contains("&lt;b&gt;milk&lt;/b&gt;") and html.contains("class=\"done\"") and html.contains("hx-post=\"/todos/7/toggle\"") and html.contains(field)
}

expect Html.render(Views.new_form(Testing.csrf_token, "x", ["can't be blank"])).contains("Title can&#39;t be blank")

expect {
	html = Html.render_document(Views.page({ todos: [], flashes: [("notice", "Added")], token: Testing.csrf_token, title: "", errors: [] }))
	html.contains("Nothing to do.")
		and html.contains("class=\"flash notice\"")
		and html.contains("0 left")
		and html.contains("hx-headers=\"{&quot;X-CSRF-Token&quot;:&quot;${Testing.csrf_token.to_str()}&quot;}\"")
}
