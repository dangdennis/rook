import pf.Cmd
import pf.Env
import pf.OsStr
import pf.Stdout
import Check
import Client
import Server

## The potluck example's built server: the page it renders for Joy to take over,
## the files that page loads, and the JSON calls the browser makes.
Potluck :: [].{
	run! = || {
		Server.require_free!(8000)?
		passed = Env.with_temp_dir!(
			|dir| {
				command = Cmd.new("./dist/server/main")
					.cwd("potluck")
					.env("POTLUCK_DB", OsStr.utf8(dir.join("potluck.db").display()))
					.stdout(Capture)
					.stderr(MergeWithStdout)
				server = Server.start!(command, "http://127.0.0.1:8000/")?
				result = checks!()
				log = Server.stop!(server)
				result.map_err(|message| "${log}\n${message}")
			},
		)
		match passed {
			Ok({}) => Stdout.line!("All potluck checks passed.") ? |_| "Cannot write to stdout"
			Err(CallbackErr(message)) => return Err(message)
			Err(_) => return Err("Cannot create or remove the scratch directory")
		}
		Ok({})
	}
}

checks! = || {
	added = Client.call!(POST, "/api/dishes", "{\"cook\":\" Ada \",\"name\":\"<Dal>\",\"serves\":6}", [])?
	dish : Try({ id : I64, cook : Str, name : Str, serves : I64 }, _)
	dish = Json.parse(added.body)
	Check.that!("adding a dish answers with the saved one", added.status == 201 and dish == Ok({ id: 1, cook: "Ada", name: "<Dal>", serves: 6 }), added.body)?

	refused = Client.call!(POST, "/api/dishes", "{\"cook\":\"Ada\",\"name\":\"Soup\",\"serves\":900}", [("Accept", "application/json")])?
	problem : Try({ errors : List({ field : Str, message : Str }) }, _)
	problem = Json.parse(refused.body)
	Check.that!("the server holds a dish to the browser's rules", refused.status == 422 and problem == Ok({ errors: [{ field: "serves", message: "must be from 1 to 50" }] }), refused.body)?

	page = Client.call!(GET, "/", "", [])?
	Check.that!("the page arrives with the dishes in it", page.status == 200 and page.body.contains("<strong>&lt;Dal&gt;</strong>") and page.body.contains("1 dish, enough for 6."), page.body)?
	Check.that!("and in the flags Joy starts from", page.body.contains("data-joy-flags=\"[{"), page.body)?
	Check.that!("the policy allows WebAssembly and no other server", (Client.header(page, "Content-Security-Policy") ?? "").contains("'wasm-unsafe-eval'") and !(Client.header(page, "Content-Security-Policy") ?? "").contains("localhost"), Str.inspect(page.headers))?

	loader = Client.between(page.body, "<script type=\"module\" src=\"", "\"") ? |_| "No Joy loader on the page"
	script = Client.call!(GET, loader, "", [])?
	Check.that!("Joy's loader is served", script.status == 200 and (Client.header(script, "Content-Type") ?? "").contains("javascript"), Str.inspect(script.headers))?
	bundle = Client.between(page.body, "data-joy-wasm=\"", "\"") ? |_| "No bundle on the page"
	wasm = Client.call!(HEAD, bundle, "", [])?
	Check.that!("and the bundle, as WebAssembly", wasm.status == 200 and Client.header(wasm, "Content-Type") == Ok("application/wasm"), Str.inspect(wasm.headers))?

	gone = Client.call!(DELETE, "/api/dishes/1", "", [])?
	Check.that!("removing a dish answers 204", gone.status == 204, gone.body)?
	again = Client.call!(DELETE, "/api/dishes/1", "", [])?
	Check.that!("and 404 the second time", again.status == 404, again.body)?

	for _ in List.repeat({}, 500) {
		filled = Client.call!(POST, "/api/dishes", "{\"cook\":\"Bo\",\"name\":\"Pie\",\"serves\":1}", [])?
		if filled.status != 201 {
			return Err("The board refused a dish before it was full: ${filled.body}")
		}
	}
	full = Client.call!(POST, "/api/dishes", "{\"cook\":\"Bo\",\"name\":\"Pie\",\"serves\":1}", [])?
	Check.that!("a full board refuses a dish it could not show", full.status == 422 and full.body.contains("the board is full"), full.body)
}
