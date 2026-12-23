import pf.Sqlite
import jobs.Ledger
import sql.Database
import sql.Migrate
import PgCounter

Store :: [].{
	Result : [Applied(Str), Replayed(Str), InputConflict, InvalidKey]

	migrate! : Database.Connection => Try({}, [MigrationFailed])
	migrate! = |connection| match connection {
		SQLite(db) => Migrate.apply!(
			db,
			[
				{ version: 1, statements: Ledger.schema },
				{ version: 2, statements: ["CREATE TABLE counters (name TEXT PRIMARY KEY, value INTEGER NOT NULL CHECK(typeof(value) = 'integer'))"] },
			],
		).map_err(|_| MigrationFailed)
		PostgreSQL(cfg) => PgCounter.migrate!(cfg).map_err(|_| MigrationFailed)
	}

	read! : Database.Connection, Str => Try(List({ value : I64 }), [ReadFailed])
	read! = |connection, name| match connection {
		SQLite(db) => Sqlite.query_many!({ db, query: "SELECT value FROM counters WHERE name = :name", params: { name }, limits: { ..Sqlite.default_query_limits, max_rows: 1 } }).map_err(|_| ReadFailed)
		PostgreSQL(cfg) => PgCounter.read!(cfg, name).map_err(|_| ReadFailed)
	}

	increment! : Database.Connection, Str, Str, I64 => Try(Result, [WriteFailed])
	increment! = |connection, name, key, amount| match connection {
		PostgreSQL(cfg) => PgCounter.increment!(cfg, name, key, amount).map_err(|_| WriteFailed)
		SQLite(db) => {
			outcome = Ledger.run!(
				db,
				{ run: name, step: key },
				amount.to_str(),
				|tx| {
					tx.execute!({ query: "INSERT INTO counters(name, value) VALUES (:name, :amount) ON CONFLICT(name) DO UPDATE SET value = value + excluded.value", params: { name, amount } })?
					row : { value : I64 }
					row = tx.query!({ query: "SELECT value FROM counters WHERE name = :name", params: { name }, limits: Sqlite.default_query_limits })?
					Ok(row.value.to_str())
				},
			)
			match outcome {
				Ok(Applied(v)) => Ok(Applied(v))
				Ok(Replayed(v)) => Ok(Replayed(v))
				Err(InputConflict) => Ok(InputConflict)
				Err(InvalidKey) => Ok(InvalidKey)
				Err(Database(_)) => Err(WriteFailed)
			}
		}
	}
}
