import sql.Postgres
import PgLedger

PgCounter :: [].{
	migrate! : Postgres => Try({}, Postgres.Error)
	migrate! = |db| db.migrate!([
		{ version: 1, statements: PgLedger.schema },
		{ version: 2, statements: ["CREATE TABLE counters (name TEXT PRIMARY KEY, value BIGINT NOT NULL)"] },
	])

	read! : Postgres, Str => Try(List({ value : I64 }), Postgres.Error)
	read! = |db, name| db.query!("SELECT value FROM counters WHERE name = ${name}")

	increment! : Postgres, Str, Str, I64 => Try(PgLedger.Outcome, Postgres.Error)
	increment! = |db, name, key, amount|
		PgLedger.run!(db, { run: name, step: key }, amount.to_str(), increment_sql, Json.to_str({ name, amount }))
}

increment_sql =
	\\INSERT INTO counters(name,value) VALUES ($1->>'name', ($1->>'amount')::bigint)
	\\ON CONFLICT (name) DO UPDATE SET value = counters.value + EXCLUDED.value RETURNING value::text
