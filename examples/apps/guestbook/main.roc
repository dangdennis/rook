app [Context, program] {
	host: "../../../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-f469251/7rhu4DkuMb9V6ToFvQfHM9cpXhQQuXz9EKGkdC8qZGKo.tar.zst",
	roc: "0.1.0",
	rook: "../../../libraries/rook/main.roc",
	sql: "../../../libraries/rook-sql/main.roc",
}

import pf.Sqlite
import rook.Body
import rook.JsonSchema
import rook.Layer
import rook.Route
import rook.Res
import host.Serve
import host.Starter
import sql.Database
import sql.Migrate
import Messages
import Views
import "migrations/0001_messages.sql" as schema : Str

Context : Serve.Running({ db : Sqlite.Db })

home = Route.get("/")

note : Body.Schema({ author : Str, message : Str }, Messages.Entry)
note = {
	schema: JsonSchema.of({ type: "object", required: ["author", "message"], properties: { author: { type: "string" }, message: { type: "string" } } }),
	validate: |sent| Messages.entry(sent.author, sent.message).map_err(|Invalid| [("", "Enter a name (up to 60 UTF-8 bytes) and a message (up to 400).")]),
}

sign = Route.post("/messages").body(Body.form(note))

wall! = |input| {
	rows = Messages.recent!(input.context.db) ?? (return Ok(Res.server_error()))
	Ok(Views.wall(rows, sign.href({})))
}

sign! = |input| {
	entry = input.body.read()?
	_ = Messages.add!(input.context.db, entry) ?? (return Ok(Res.server_error()))
	Ok(Res.redirect(home.url({})))
}

init! = || {
	db = match Database.open!("guestbook.sqlite") ? |_| Exit(1.I64) {
		SQLite(pool) => pool
		PostgreSQL(_) => return Err(Exit(1.I64))
	}
	Migrate.apply!(db, [{ version: 1.I64, statements: [schema] }]) ? |_| Exit(2.I64)
	Ok({ db: db })
}

actions = [home.handle(wall!), sign.handle(sign!)]

routes = Route.registry(Layer.public(actions))

catalog = routes.entries()

program = Starter.program(routes, init!)
