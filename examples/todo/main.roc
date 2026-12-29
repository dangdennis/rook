app [Context, program] {
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-6969628/8ebn7wDj6rXGL2K5JKSVKrzzy1h5VNMAj94YECNjKfHu.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
	serve: "../../libraries/rook-server/main.roc",
}

import pf.Env
import pf.Server
import rook.Secret
import serve.Serve
import serve.Settings
import Web

Context : Serve.Running(Web.Context)

program = Serve.program({
	app_name: "rook-todo",
	web: || Web.web,
	init!: || {
		db_path = Env.var_str!("TODO_DB") ?? "todo.db"
		secure_cookies = (Env.var_str!("TODO_SECURE_COOKIES") ?? "") == "1"
		keys = if secure_cookies {
			Settings.keys!("TODO_SECRET", Hex)
		} else {
			Settings.dev_keys!("TODO_SECRET", Hex, dev_secret)
		}
		Web.init!({ db_path, keys: keys ? |InvalidSetting(message)| Fail(message), secure_cookies })
	},
	config!: || Ok(Server.default_config |> Serve.static_files([{ at: "/assets", dir: "todo/public" }])),
})

dev_secret : Secret
dev_secret = "rook-todo development secret, never use in production"
