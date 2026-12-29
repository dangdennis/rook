app [Context, program] {
	host: "../../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-6969628/8ebn7wDj6rXGL2K5JKSVKrzzy1h5VNMAj94YECNjKfHu.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
	sql: "../../libraries/rook-sql/main.roc",
}
import rook.Layer
import rook.Route
import rook.Res
import host.Starter
import host.Serve
import sql.Database
import Orders

Context : Serve.Running({ db : Database.Connection })

hello = Route.get("/hello").capture_with("name", Route.text)

greet! = |input| Ok(Res.text("Hello, ${input.params.to_str()}!"))

actions = Layer.public([hello.handle(greet!)])
	.concat(Orders.actions)

migrations : List(Database.Migration)
migrations = []
	.append(Orders.migration)

init! = || {
	db = Database.open!("shop.sqlite") ? |_| Fail("cannot open database (check ROOK_BACKEND and ROOK_DB)")
	Database.migrate!(db, migrations) ? |_| Fail("cannot apply database migrations")
	Ok({ db: db })
}

routes = Route.registry(actions)

catalog = routes.entries()

program = Starter.program(routes, init!)

expect hello.href("roc") == "/hello/roc"
