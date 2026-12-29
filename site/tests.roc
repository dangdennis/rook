app [Context, program] {
	auth: "../libraries/rook-auth/main.roc",
	authdb: "../libraries/rook-auth-sqlite/main.roc",
	authpg: "../libraries/rook-auth-postgres/main.roc",
	host: "../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-8f3ba9a/2QhQNqXrK8wxEEnxsGZ4aeu8xvYHjy7nh3hKm6K61z5P.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../libraries/rook/main.roc",
	sql: "../libraries/rook-sql/main.roc",
}

import pf.Env
import pf.Path
import pf.Sqlite
import pf.UnixTime
import host.Deployment
import host.Serve
import rook.KeyRing
import Web

Context : Serve.Running(Web.Context)

program = Serve.test_program({
	web: || Web.web,
	init!: || {
		now = UnixTime.now!()
		path = Path.unix("${Path.display(Env.temp_dir!())}/rook-site-test-${now.nanos_since_epoch().to_str()}.sqlite")
		sqlite = Sqlite.open!(Sqlite.default_config(path)) ? |_| Exit(1)
		Web.init!({ db: SQLite(sqlite), site: Deployment.local({ keys: KeyRing.single("a test secret that is at least thirty-two bytes"), csp: Web.csp }), admin_token: Ok(Web.test_admin_token) })
	},
	tests: Web.tests,
})
