app [Context, program] {
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	jobs: "../../libraries/rook-jobs/main.roc",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-8f3ba9a/2QhQNqXrK8wxEEnxsGZ4aeu8xvYHjy7nh3hKm6K61z5P.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
	sql: "../../libraries/rook-sql/main.roc",
}

import sql.Postgres
import rook.Duration
import PgCounter
import PgLedger
import pf.Env
import pf.Server
import pf.Stdout
import http.Response

Context : {}

program = { init!, respond!, shutdown! }

init! : () => Try({ config : Server.Config, context : Context }, [Exit(I64)])
init! = || {
	db = Postgres.open(Duration.seconds(5)) ? |_| Exit(1)
	name = Env.var_str!("NAME") ? |_| Exit(1)
	key = Env.var_str!("KEY") ? |_| Exit(1)
	amount = Env.var_str!("VALUE") ? |_| Exit(1)
	mode = Env.var_str!("MODE") ? |_| Exit(1)
	result = match mode {
		"migrate" => PgCounter.migrate!(db).map_ok(|_| "migrated")
		"large" | "large-fail" => {
			ddl = "CREATE TABLE large_test (id bigint, label text DEFAULT '${Str.repeat("测试", 20000)}')"
			last = if mode == "large-fail" {
				"SELECT 1/0"
			} else {
				"SELECT 1"
			}
			db.migrate!([
				{ version: 1, statements: PgLedger.schema },
				{ version: 2, statements: ["CREATE TABLE counters (name TEXT PRIMARY KEY, value BIGINT NOT NULL)"] },
				{ version: 3, statements: [ddl] },
				{ version: 4, statements: [last] },
			]).map_ok(|_| "migrated")
		}
		"missing" => db.migrate!([{ version: 1, statements: PgLedger.schema }]).map_ok(|_| "migrated")
		"drift" => db.migrate!([{ version: 1, statements: PgLedger.schema }, { version: 2, statements: ["SELECT true"] }]).map_ok(|_| "migrated")
		"apply" => PgCounter.increment!(db, { run: name, step: key }, I64.from_str(amount) ? |_| Exit(1)).map_ok(
			|out| match out {
				Applied(v) => "applied:".concat(v)
				Replayed(v) => "replayed:".concat(v)
				InputConflict => "conflict"
				InvalidKey => "invalid"
			},
		)
		"read" => PgCounter.read!(db, name).map_ok(|rows| Json.to_str(rows))
		"typed" => {
			text = name.concat("|\n").concat(Str.repeat("界", 48))
			rows : Try(List({ n : I64, label : Str, flag : Bool, weight : F64 }), Postgres.Error)
			rows = db.query!("SELECT ${text}::text AS label, true AS flag, 3::bigint AS n, 2.5::float8 AS weight")
			if rows == Ok([{ n: 3, label: text, flag: True, weight: 2.5.F64 }]) {
				Ok("typed")
			} else {
				Err(UnexpectedOutput)
			}
		}
		"committed" => {
			rows : Try(List({ value : Str }), Postgres.Error)
			rows = db.query!("INSERT INTO counters(name,value) VALUES ('committed',9) RETURNING NULL::text AS value")
			rows.map_ok(|_| "unexpected")
		}
		"rollback-limit" => discard(
			db.transaction!([
				"INSERT INTO counters(name,value) VALUES ('limited',9)",
				"SELECT generate_series(1,1001)",
			]),
		)
		"row-limit" => {
			rows : Try(List({ value : I64 }), Postgres.Error)
			rows = db.query!("SELECT generate_series(1, 1001) AS value")
			rows.map_ok(|v| Json.to_str(v))
		}
		"deferred" => discard(
			db.transaction!([
				"CREATE TEMP TABLE unique_at_commit (id int UNIQUE DEFERRABLE INITIALLY DEFERRED)",
				"INSERT INTO unique_at_commit VALUES (1),(1)",
			]),
		)
		"custom-error" => discard(db.query!("DO $$ BEGIN RAISE SQLSTATE 'X9001'; END $$"))
		"control" => discard(db.query!("cOmMiT;"))
		"unknown-commit" => discard(db.query!("DO $$ BEGIN RAISE SQLSTATE '40003'; END $$"))
		"oversized" => {
			huge = Str.repeat("a", 65537)
			discard(db.query!("SELECT ${huge}::text"))
		}
		"interrupt" => discard(db.transaction!(["INSERT INTO counters(name,value) VALUES (${name}, ${amount}::bigint)", "SELECT pg_sleep(10)"]))
		"fail" => discard(db.transaction!(["INSERT INTO counters(name,value) VALUES (${name}, ${amount}::bigint)", "SELECT 1 / 0"]))
		_ => Err(InvalidInput)
	}
	match result {
		Ok(value) => {
			Stdout.line!(value) ? |_| Exit(1)
		}
		Err(err) => {
			Stdout.line!(Str.inspect(err)) ? |_| Exit(1)
			return Err(Exit(1))
		}
	}
	Err(Exit(0))
}

respond! : Server.Request, Context => Try(Server.Outcome, [ServerErr(Str)])
respond! = |_, _| Ok(Server.respond(Response.from_status(404)))

shutdown! : Server.ShutdownReason, Context => Try({}, [Exit(I64)])
shutdown! = |_, _| Ok({})

discard : Try(List({}), Postgres.Error) -> Try(Str, Postgres.Error)
discard = |result| result.map_ok(|_| "")
