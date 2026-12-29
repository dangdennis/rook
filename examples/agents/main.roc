app [Context, program] {
	auth: "../../libraries/rook-auth/main.roc",
	authdb: "../../libraries/rook-auth-sqlite/main.roc",
	mcp: "../../libraries/rook-mcp/main.roc",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-cfa387f/AUKfpQLC1CmpNwnQKjJtKHzD6igpXhAKKEhWNC6K1R2y.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
	serve: "../../libraries/rook-server/main.roc",
	sql: "../../libraries/rook-sql/main.roc",
}

import pf.Env
import auth.Token
import rook.Origin
import rook.Password
import rook.Secret
import serve.Local
import serve.Serve
import serve.Settings
import serve.Starter
import Web

Context : Serve.Running(Web.Context)

program = Serve.program({
	app_name: "agents",
	web: || Web.web,
	config!: || {
		Starter.inspect!(Web.routes)?
		Local.config!()
	},
	init!: || {
		port = Settings.port!("ROOK_PORT", 8000) ? |InvalidSetting(message)| Fail(message)
		origin = Origin.parse("http://127.0.0.1:${port.to_str()}") ? |_| Fail("invalid origin")
		keys = Settings.dev_keys!("AGENTS_SECRET", Text, dev_secret) ? |InvalidSetting(message)| Fail(message)
		password = match Env.var_str!("AGENTS_PASSWORD") {
			Ok(text) => text
			Err(_) => {
				made = Token.new!() ? |_| Fail("no random source")
				Serve.log!("Sign in at ${origin.to_str()} as ann or ben with the password ${made.to_str()}")
				made.to_str()
			}
		}
		users = ["ann", "ben"].map(|name| { name, password: Password.new(password) })
		Web.init!({ file: Env.var_str!("AGENTS_DB") ?? "agents.sqlite", origin, keys, users })
	},
})

dev_secret : Secret
dev_secret = "agents example development secret, never use in production"
