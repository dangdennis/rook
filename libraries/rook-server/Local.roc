import pf.Server
import Serve
import Settings

Local :: [].{

	## The server settings of the examples: loopback, the port in `ROOK_PORT` or 8000,
	## bodies of up to 16 KiB and metrics at `/metrics`:
	##
	## ```roc
	## program = Serve.program({ app_name: "app", web: || web, init!, config!: Local.config! })
	## ```
	config! : () => Try(Server.Config, [Exit(I64), Fail(Str)])
	config! = || {
		port = Settings.port!("ROOK_PORT", 8000) ? |InvalidSetting(message)| Fail(message)
		Ok(
			Server.default_config
				.with_listen({ host: "127.0.0.1", port })
				.with_request_body_limit(16 * 1024)
				.with_metrics(Server.open_metrics({ at: "/metrics" })),
		)
	}
}
