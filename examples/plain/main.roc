app [Context, program] {
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-cfa387f/AUKfpQLC1CmpNwnQKjJtKHzD6igpXhAKKEhWNC6K1R2y.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
}

import pf.Server
import http.Response

Context : {}

program = { init!, respond!, shutdown! }

init! : () => Try({ config : Server.Config, context : Context }, [Exit(I64)])
init! = || Ok({ config: Server.default_config, context: {} })

respond! : Server.Request, Context => Try(Server.Outcome, [ServerErr(Str)])
respond! = |request, _context|
	match request.target() {
		Resource({ raw_path: "/", .. }) => Ok(text_response(200, "Hello, Roc web!"))
		Resource({ raw_path: "/health", .. }) => Ok(text_response(200, "ok"))
		_ => Ok(text_response(404, "not found"))
	}

shutdown! : Server.ShutdownReason, Context => Try({}, [Exit(I64)])
shutdown! = |_reason, _context| Ok({})

text_response = |status, body|
	Server.respond(
		Response.from_status(status)
			.with_headers([{ name: "Content-Type", value: "text/plain; charset=utf-8" }])
			.with_body(Str.to_utf8(body)),
	)
