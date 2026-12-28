import pf.Duration
import Check
import Psql
import Server
import Tool

PostgresPackage :: [].{
	run! : Str => Try({}, Str)
	run! = |helper| {
		release : { repository : Str, tag : Str, asset : Str }
		release = Json.parse(Tool.read!("platforms/web/package.json")?) ? |_| "platforms/web/package.json names no release"
		host = "https://github.com/${release.repository}/releases/download/${release.tag}/${release.asset}"
		Tool.scratch!(
			|dir| {
				Tool.mkdir!("${dir}/vendor")?
				for library in ["rook-sql", "rook", "rook-log"] {
					Tool.copy_dir!("libraries/${library}", "${dir}/vendor/${library}")?
				}
				Tool.write!("${dir}/main.roc", source.replace_each("__PLATFORM__", host))?
				Tool.call!(helper, ["build", "${dir}/main.roc", "${dir}/reader"])?
				output =
					Server.command!("${dir}/reader", [], [("PATH", ""), ("PSQL", "")])
						.cwd(Tool.path(dir))
						.timeout(Duration.seconds(15))
						.run!() ? |err| "The reader did not run: ${Str.inspect(err)}"
				Check.that!("the reader commits without psql on PATH", output.status == Exited(0), Str.inspect(output))?
				value = Psql.query!([], "SELECT value FROM shipped")?
				Check.that!("its bound value is in the table", value == "reader's note", value)?
				Check.say!("Fresh Roc app committed a bound value using the released native host.")
			},
		)
	}
}

source =
	\\app [Context, program] {
	\\    http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	\\    pf: platform "__PLATFORM__",
	\\    rook: "vendor/rook/main.roc",
	\\    sql: "vendor/rook-sql/main.roc",
	\\    roc: "nightly-2026-12-26-fe36e5c",
	\\}
	\\
	\\import http.Response
	\\import pf.Server
	\\import rook.Duration
	\\import sql.Postgres
	\\
	\\Context : {}
	\\program = { init!, respond!, shutdown! }
	\\
	\\init! : () => Try({ config : Server.Config, context : Context }, [Exit(I64)])
	\\init! = || {
	\\    db = Postgres.open(Duration.seconds(5)) ? |_| Exit(1.I64)
	\\    note = "reader's note"
	\\    _rows : List({})
	\\    _rows = db.transaction!([
	\\        "CREATE TABLE shipped(value text)",
	\\        "INSERT INTO shipped VALUES (\${note})",
	\\    ]) ? |_| Exit(2.I64)
	\\    Err(Exit(0.I64))
	\\}
	\\
	\\respond! : Server.Request, Context => Try(Server.Outcome, [ServerErr(Str)])
	\\respond! = |_, _| Ok(Server.respond(Response.from_status(404)))
	\\
	\\shutdown! : Server.ShutdownReason, Context => Try({}, [Exit(I64)])
	\\shutdown! = |_, _| Ok({})
	\\
