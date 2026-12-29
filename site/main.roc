app [Context, program] {
	auth: "../libraries/rook-auth/main.roc",
	authdb: "../libraries/rook-auth-sqlite/main.roc",
	authpg: "../libraries/rook-auth-postgres/main.roc",
	host: "../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-6969628/8ebn7wDj6rXGL2K5JKSVKrzzy1h5VNMAj94YECNjKfHu.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../libraries/rook/main.roc",
	sql: "../libraries/rook-sql/main.roc",
}

import pf.Server
import rook.Secret
import rook.Origin
import host.Deployment
import host.Serve
import host.Settings
import sql.Database
import Web

Context : Serve.Running(Web.Context)

program = Serve.program({
	app_name: "site",
	web: || Web.web,
	init!: || {
		site = deployment!() ? |problem| Fail(problem)
		db = Database.open!("waitlist.sqlite") ? |_| Fail("cannot open the database (check ROOK_BACKEND and ROOK_DB)")
		admin_token = Settings.read!("SITE_ADMIN_TOKEN").map_err(|_| Disabled)
		Web.init!({ db, site, admin_token })
	},
	config!: || {
		name = if (Settings.read!("PORT").is_ok()) "PORT" else "ROOK_PORT"
		port = Settings.port!(name, 8000) ? |InvalidSetting(message)| Fail(message)
		if (Settings.read!("SITE_BIND") ?? "127.0.0.1") == "0.0.0.0" {
			Ok(Serve.behind_proxy({ port, max_body_bytes: 16 * 1024 }))
		} else {
			Ok(Server.default_config.with_listen({ host: "127.0.0.1", port }).with_request_body_limit(16 * 1024))
		}
	},
})

dev_secret : Secret
dev_secret = "rook site development secret, never use in production"

deployment! : () => Try(Deployment, Str)
deployment! = || {
	bind = Settings.read!("SITE_BIND") ?? "127.0.0.1"
	secure = Settings.read!("SITE_SECURE_COOKIES") ?? "0"
	match (bind, secure) {
		("127.0.0.1", "0") => {
			keys = Settings.dev_keys!("SITE_SECRET", Hex, dev_secret) ? Settings.message
			Ok(Deployment.local({ keys, csp: Web.csp }))
		}
		("0.0.0.0", "0") => Err("SITE_BIND=0.0.0.0 requires SITE_SECURE_COOKIES=1")
		("127.0.0.1", "1") | ("0.0.0.0", "1") => {
			keys = Settings.keys!("SITE_SECRET", Hex) ? Settings.message
			hosts = Settings.hosts!("SITE_HOSTS") ? Settings.message
			origins = hosts.map_try(|host| Origin.parse("https://${host.to_str()}").map_err(|_| "SITE_HOSTS requires exact host names"))?
			proxy = match Settings.read!("SITE_PROXY") {
				Err(_) => NoProxy
				Ok("last-forwarded-for") => LastForwardedFor
				Ok(_) => return Err("unknown SITE_PROXY")
			}
			Deployment.production({ origins, keys, csp: Web.csp, proxy }).map_err(|problem| "SITE_HOSTS: ${problem}")
		}
		_ => Err("expected SITE_BIND=127.0.0.1 or 0.0.0.0 and SITE_SECURE_COOKIES=0 or 1")
	}
}
