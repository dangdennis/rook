app [Context, program] {
	host: "../../../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-6969628/8ebn7wDj6rXGL2K5JKSVKrzzy1h5VNMAj94YECNjKfHu.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../../libraries/rook/main.roc",
	sql: "../../../libraries/rook-sql/main.roc",
}

import rook.Layer
import rook.Identity
import host.Credentials
import host.Serve
import rook.Route
import host.Starter
import sql.Database
import CatalogWeb
import MemberApi
import "migrations/0001_tools.sql" as tools_ddl : Str
import "migrations/0002_loans.sql" as loans_ddl : Str
import "migrations/0003_stock.sql" as stock : Str

Context : Serve.Running({ db : Database.Connection, users : [Members(Identity.Registry), ReadOnly] })

migrations = [
	{ version: 1.I64, statements: [tools_ddl] },
	{ version: 2.I64, statements: [loans_ddl] },
	{ version: 3.I64, statements: [stock] },
]

init! = || {
	users = match Credentials.load!() {
		Ok(registry) => Members(registry)
		Err(Missing) => ReadOnly
		Err(InvalidSetting(message)) => {
			Serve.log!("toolcrib: cannot start: ${message}")
			return Err(Exit(3.I64))
		}
	}
	db = Database.open!("toolcrib.sqlite") ? |_| Fail("cannot open database (check ROOK_BACKEND and ROOK_DB)")
	Database.migrate!(db, migrations) ? |_| Fail("cannot apply database migrations")
	Ok({ db, users })
}

actions = Layer.public(CatalogWeb.actions).concat(MemberApi.actions)

routes = Route.registry(actions)

catalog = routes.entries()

program = Starter.program(routes, init!)
