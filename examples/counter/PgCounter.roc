import jobs.Ledger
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

	increment! : Postgres, Ledger.Key, I64 => Try(PgLedger.Outcome, Postgres.Error)
	increment! = |db, key, amount|
		PgLedger.run!(db, key, amount.to_str(), increment_sql, Json.to_str({ name: key.run, amount }))
}

increment_sql =
	\\INSERT INTO counters(name,value) VALUES ($1->>'name', ($1->>'amount')::bigint)
	\\ON CONFLICT (name) DO UPDATE SET value = counters.value + EXCLUDED.value RETURNING value::text
