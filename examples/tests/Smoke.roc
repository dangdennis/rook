import pf.Cmd
import pf.Env
import pf.OsStr
import pf.Stdout
import Check
import Client
import Server

Smoke :: [].{
	run! = || {
		Server.require_free!(8000)?
		passed = Env.with_temp_dir!(
			|dir| {
				command = Cmd.new("./.build/todo")
					.env("TODO_DB", OsStr.utf8(dir.join("todo.db").display()))
					.env("TODO_SECRET", OsStr.utf8(Str.repeat("ab", 32)))
					.stdout(Capture)
					.stderr(MergeWithStdout)
				server = Server.start!(command, "http://127.0.0.1:8000/api/todos")?
				result = checks!()
				log = Server.stop!(server)
				result.map_err(|message| "${log}\n${message}")
			},
		)
		match passed {
			Ok({}) => Stdout.line!("All smoke checks passed.") ? |_| "Cannot write to stdout"
			Err(CallbackErr(message)) => return Err(message)
			Err(_) => return Err("Cannot create or remove the scratch directory")
		}
		Ok({})
	}
}

Todo : { id : I64, title : Str, done : Bool }

checks! = || {
	r1 = Client.call!(GET, "/api/todos", "", [])?
	todos : Try(List(Todo), _)
	todos = Json.parse(r1.body)
	Check.that!("the list starts empty", r1.status == 200 and todos == Ok([]), r1.body)?

	r2 = Client.call!(POST, "/api/todos", "{\"title\": \"  Ship Rook  \"}", [])?
	created : Try(Todo, _)
	created = Json.parse(r2.body)
	Check.that!("POST creates a todo", r2.status == 201 and created == Ok({ id: 1, title: "Ship Rook", done: False }), r2.body)?
	Check.that!("POST answers with a Location", Client.header(r2, "Location") == Ok("/api/todos/1"), Str.inspect(r2.headers))?

	r3 = Client.call!(PATCH, "/api/todos/1", "{\"done\": true}", [])?
	patched : Try({ done : Bool }, _)
	patched = Json.parse(r3.body)
	Check.that!("PATCH updates it", r3.status == 200 and patched == Ok({ done: True }), r3.body)?

	r4 = Client.call!(POST, "/api/todos", "{\"title\": \"\"}", [("Accept", "application/json")])?
	invalid : Try({ error : Str, errors : List({ field : Str, message : Str }) }, _)
	invalid = Json.parse(r4.body)
	Check.that!("a blank title is a 422 with field errors", r4.status == 422 and invalid == Ok({ error: "title is required", errors: [{ field: "title", message: "is required" }] }), r4.body)?

	r5 = Client.call!(POST, "/api/todos", "{\"nope\": 1}", [])?
	Check.that!("a body without a title is a 400", r5.status == 400 and r5.body.contains("title"), r5.body)?

	r6 = Client.call!(GET, "/api/todos/abc", "", [])?
	Check.that!("a non-numeric id is a 400", r6.status == 400, r6.body)?

	r7 = Client.call!(PUT, "/api/todos/1", "", [])?
	Check.that!("PUT is a 405 with Allow", r7.status == 405 and Client.header(r7, "Allow") == Ok("GET, PATCH, DELETE, HEAD, OPTIONS"), Str.inspect(r7.headers))?

	r8 = Client.call!(OPTIONS, "/api/todos", "", [])?
	Check.that!("OPTIONS answers 204 with Allow", r8.status == 204 and (Client.header(r8, "Allow") ?? "").contains("POST"), Str.inspect(r8.headers))?

	r9 = Client.call!(HEAD, "/api/todos/1", "", [])?
	Check.that!("HEAD uses the GET route without a body", r9.status == 200 and r9.body.is_empty(), r9.body)?

	r10 = Client.call!(DELETE, "/api/todos/1", "", [])?
	Check.that!("DELETE answers 204", r10.status == 204, r10.body)?
	r11 = Client.call!(GET, "/api/todos/1", "", [("Accept", "application/json")])?
	gone : Try({ error : Str }, _)
	gone = Json.parse(r11.body)
	Check.that!("then the todo is gone", r11.status == 404 and gone == Ok({ error: "not found" }), r11.body)?

	r12 = Client.call!(GET, "/no/such/page", "", [])?
	Check.that!("unknown paths are 404", r12.status == 404, r12.body)?

	r13 = Client.call!(GET, "/assets/app.css", "", [])?
	Check.that!("the stylesheet is served from disk by the platform", r13.status == 200 and r13.body.contains("ul#todos") and (Client.header(r13, "Content-Type") ?? "").contains("css"), Str.inspect(r13.headers))?

	(page, jar1) = Client.browse!([], GET, "/", [], [])?
	token = Client.between(page.body, "name=\"_csrf\" value=\"", "\"")
	Check.that!("the page renders with a CSRF token", page.status == 200 and token.is_ok() and page.body.contains("<h1>Todos</h1>"), page.body)?
	Check.that!("the page has security headers", Client.header(page, "X-Content-Type-Options") == Ok("nosniff") and Client.header(page, "X-Frame-Options") == Ok("DENY"), Str.inspect(page.headers))?
	Check.that!("the session cookie is HttpOnly", jar1.any(|c| c.name == "session" and c.http_only), Str.inspect(jar1))?
	csrf = token ?? ""

	(refused, jar2) = Client.browse!(jar1, POST, "/todos", [("title", "No token")], [])?
	Check.that!("a form POST without the token is refused", refused.status == 403, refused.body)?

	(added, jar3) = Client.browse!(jar2, POST, "/todos", [("title", "Ship <Rook>"), ("_csrf", csrf)], [])?
	Check.that!("adding through the form lands back on the page", added.status == 200 and added.body.contains("Ship &lt;Rook&gt;"), added.body)?
	(again, jar4) = Client.browse!(jar3, GET, "/", [], [])?
	Check.that!("with a flash message, shown once", added.body.contains("Added “Ship &lt;Rook&gt;”.") and !again.body.contains("Added “"), added.body)?

	(blank, jar5) = Client.browse!(jar4, POST, "/todos", [("title", " "), ("_csrf", csrf)], [])?
	Check.that!("a blank title is a 422 that keeps the form", blank.status == 422 and blank.body.contains("Title is required"), blank.body)?

	todo_id = Client.between(blank.body, "id=\"todo-", "\"") ? |_| "No todo row on the page"
	(row, jar6) = Client.browse!(jar5, POST, "/todos/${todo_id}/toggle", [], [("HX-Request", "true"), ("X-CSRF-Token", csrf)])?
	Check.that!("htmx toggles one row and gets only that row", row.status == 200 and row.body.contains("class=\"done\"") and !row.body.contains("<html"), row.body)?

	(deleted, _) = Client.browse!(jar6, POST, "/todos/${todo_id}", [("_method", "DELETE"), ("_csrf", csrf)], [])?
	Check.that!("a form with _method=DELETE deletes the todo", deleted.status == 200 and !deleted.body.contains("id=\"todo-${todo_id}\"") and deleted.body.contains("Deleted"), deleted.body)?

	r14 = Client.call!(GET, "/api/todos", "", [])?
	remaining : Try(List(Todo), _)
	remaining = Json.parse(r14.body)
	Check.that!("and the JSON API agrees", r14.status == 200 and remaining == Ok([]), r14.body)
}
