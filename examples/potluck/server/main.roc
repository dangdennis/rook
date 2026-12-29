app [Context, program] {
	files: "../generated/main.roc",
	html: "https://github.com/niclas-ahden/joy-html/releases/download/0.18.0/6XAQypURmG12GNMHHZmjcXVGtctYy52mmPZoaUMWejRK.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-8f3ba9a/2QhQNqXrK8wxEEnxsGZ4aeu8xvYHjy7nh3hKm6K61z5P.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../../libraries/rook/main.roc",
	serve: "../../../libraries/rook-server/main.roc",
	shared: "../shared/main.roc",
	sql: "../../../libraries/rook-sql/main.roc",
}

import files.Asset
import files.Bundle
import files.Names
import html.Attribute
import html.Html
import pf.Env
import pf.Path
import pf.Server
import pf.Sqlite
import rook.App
import rook.Body
import rook.Csp
import rook.Edge
import rook.Middleware
import rook.Res
import rook.Schema
import serve.Serve
import serve.Settings
import shared.Api
import shared.Board
import shared.Dish
import Store

State : { db : Sqlite.Db, names : Names, edge : Edge.Config }

Context : Serve.Running(State)

program = Serve.program({
	app_name: "potluck",
	web: || web,
	config!: || {
		# `joy dev` picks the port and gives it to the server in PORT.
		port = Settings.port!("PORT", 8000) ? |InvalidSetting(message)| Fail(message)
		config =
			Server.default_config
				.with_listen({ host: "127.0.0.1", port })
				.with_request_body_limit(16 * 1024)
		Ok(
			match mode(assets_file!()) {
				Built => Serve.static_files(config, [{ at: "/client", dir: "dist/client" }])
				HotReload => config
			},
		)
	},
	init!: || {
		db = Store.open!(Env.var_str!("POTLUCK_DB") ?? "potluck.db") ? |_| Fail("cannot open the database")
		file = assets_file!()
		names = read_names!(file)?
		Ok({ db, names, edge: edge(mode(file)) })
	},
})

## `joy build` writes the browser's files to dist/. `joy dev` names a list of its
## own in JOY_ASSETS_JSON, and serves the files itself.
assets_file! : () => Str
assets_file! = || Env.var_str!("JOY_ASSETS_JSON") ?? "dist/assets.json"

mode : Str -> [Built, HotReload]
mode = |file| if (file.contains("/.joy/dev/")) HotReload else Built

web =
	App.new([Api.board.handle(board!), Api.add.body(Body.json(new_dish)).handle(add!), Api.remove.handle(remove!)])
		|> App.with_layer(
			Serve.edge_from(|state| state.edge)
				.then(Middleware.allowed_hosts(Middleware.local_hosts)),
		)

## Joy's runtime compiles WebAssembly, which a policy has to allow by name. Under
## `joy dev` the page also listens for new builds on a port of Joy's own.
edge : [Built, HotReload] -> Edge.Config
edge = |serving| {
	csp = Csp.same_origin.script_src(["'self'", "'wasm-unsafe-eval'"])
	content_security_policy =
		match serving {
			Built => csp
			HotReload => csp.connect_src(["'self'", "http://localhost:*"])
		}
	{ ..Edge.defaults, security: { ..Middleware.security_defaults, content_security_policy } }
}

new_dish : Body.Schema(Dish.New, Dish.New)
new_dish = Body.from_field(
	Schema.object(
		{
			required: ["cook", "name", "serves"],
			properties: { cook: { type: "string" }, name: { type: "string" }, serves: { type: "integer", minimum: 1.I64, maximum: Dish.max_serves } },
		},
		Dish.check,
	),
)

board! = |input| {
	dishes = Store.all!(input.context.db)?
	Ok(Res.html(page(input.context.names, dishes)).no_store())
}

add! = |input| {
	dish = input.body.read()?
	match Store.add!(input.context.db, dish)? {
		Added(saved) => Ok(Res.json(saved).with_status(201))
		Full => Err(Invalid([("name", "can't be added, because the board is full")]))
	}
}

remove! = |input| {
	removed = Store.remove!(input.context.db, input.params)?
	Ok(if (removed) Res.no_content() else Res.not_found())
}

page : Names, List(Dish.Saved) -> Str
page = |names, dishes|
	Html.document(
		Names.joy_files(names),
		Html.html(
			[Attribute.lang("en")],
			[
				Html.head(
					[],
					[
						Html.meta([Attribute.attribute("charset", "utf-8")]),
						Html.meta([Attribute.name("viewport"), Attribute.content("width=device-width, initial-scale=1")]),
						Html.title([], [Html.text("Potluck")]),
						Html.link([Attribute.rel("stylesheet"), Attribute.href(Asset.url("style.css"))]),
					],
				),
				Html.body(
					[],
					[
						Html.div(
							[Attribute.data("joy-bundle", Bundle.path(App)), Attribute.data("joy-flags", Json.to_str(dishes))],
							[Board.view(Board.start(dishes))],
						),
					],
				),
			],
		),
	)

read_names! : Str => Try(Names, [Exit(I64), Fail(Str)])
read_names! = |file| {
	text = Path.unix(file).read_utf8!() ? |_| Fail("cannot read ${file}; run `joy build` first")
	folder =
		match file.split_last("/") {
			Ok({ before, .. }) => before
			Err(_) => "."
		}
	Names.parse(text, folder).map_err(|problem| Fail("${file}: ${Str.inspect(problem)}"))
}
