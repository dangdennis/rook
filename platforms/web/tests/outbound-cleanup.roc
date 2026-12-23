app [Context, program] {
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "./platform/main.roc",
	roc: "nightly-2026-11-15-f25da45",
}

import pf.Http
import pf.Server
import http.Request
import http.Response

Context : {}

program = { init!, respond!, shutdown! }

init! : () => Try({ config : Server.Config, context : Context }, [Exit(I64)])
init! = || {
	request = Request.from_method(GET).with_uri("http://127.0.0.1:FIXTURE_PORT/").with_timeout(TimeoutMilliseconds(60000))
	var $round = 0
	while $round < 20 {
		$round = $round + 1
		if Http.send_stream!(request, |_| Ok(Stop), |_| Err(UnexpectedChunk)) != Ok({}) {
			return Err(Exit(11))
		}
		if Http.send_stream!(request, |_| Err(HeadFailed), |_| Err(UnexpectedChunk)) != Err(Callback(HeadFailed)) {
			return Err(Exit(12))
		}
		if Http.send_stream!(
			request,
			|_| Ok(Continue),
			|chunk| if chunk.is_empty() {
				Err(EmptyChunk)
			} else {
				Ok(Stop)
			},
		) != Ok({}) {
			return Err(Exit(13))
		}
		if Http.send_stream!(
			request,
			|_| Ok(Continue),
			|chunk| if chunk.is_empty() {
				Err(EmptyChunk)
			} else {
				Err(ChunkFailed)
			},
		) != Err(Callback(ChunkFailed)) {
			return Err(Exit(14))
		}
	}
	Err(Exit(0))
}

respond! : Server.Request, Context => Try(Server.Outcome, [ServerErr(Str)])
respond! = |_, _| Ok(Server.respond(Response.from_status(404)))

shutdown! : Server.ShutdownReason, Context => Try({}, [Exit(I64)])
shutdown! = |_, _| Ok({})
