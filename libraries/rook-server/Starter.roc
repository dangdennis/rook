import pf.Env
import pf.Stdout
import rook.App
import rook.Edge
import rook.Middleware
import rook.Route
import Local
import Serve

Starter :: [].{

	## A program with the default edge that accepts only this machine's names as `Host`,
	## using the settings of `Local.config!`.
	program = |registry, init!| Serve.program({
		app_name: "app",
		web: || App.bind(registry)
			|> App.with_layer(Serve.edge(Edge.defaults).then(Middleware.allowed_hosts(Middleware.local_hosts))),
		config!: || {
			inspect!(registry)?
			Local.config!()
		},
		init!,
	})

	## If `ROOK_INSPECT=routes`, print the route catalog as JSON and exit. `roc run rook routes`
	## and the OpenAPI tools read it. Call it first in `config!`, before the app opens
	## resources.
	inspect! : Route.Registry(action) => Try({}, [Exit(I64)])
	inspect! = |registry| {
		if (Env.var_str!("ROOK_INSPECT") ?? "") == "routes" {
			Stdout.line!(Json.to_str(registry.entries())) ? |_| Exit(1.I64)
			return Err(Exit(0.I64))
		}
		Ok({})
	}

	## Run the app's production settings parser without opening resources.
	doctor! = |settings!| {
		if (Env.var_str!("ROOK_INSPECT") ?? "") == "doctor" {
			_ = settings!() ? |problem| Fail(problem)
			Stdout.line!("[]") ? |_| Exit(1.I64)
			return Err(Exit(0.I64))
		}
		Ok({})
	}
}
