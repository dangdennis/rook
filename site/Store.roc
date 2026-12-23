import auth.Throttle
import authdb.SqliteAuth
import authpg.PostgresAuth
import pf.Sqlite
import sql.Database
import sql.Migrate
import sql.Postgres

Store :: [].{
	Signup : { id : I64, email : Str, note : Str, created_at : Str }

	migrate! : Database.Connection => Try({}, [MigrationFailed(Str)])
	migrate! = |connection|
		match connection {
			SQLite(db) => Migrate.apply!(db, sqlite_migrations).map_err(|e| MigrationFailed(Str.inspect(e)))
			PostgreSQL(cfg) => Postgres.migrate!(cfg, postgres_migrations).map_err(|e| MigrationFailed(Str.inspect(e)))
		}

	join! : Database.Connection, { email : Str, note : Str } => Try({}, [StoreFailed(Str)])
	join! = |connection, { email, note }|
		match connection {
			SQLite(db) =>
				Sqlite.execute!({
					db,
					query: "INSERT INTO waitlist (email, note) VALUES (:email, :note) ON CONFLICT DO NOTHING",
					params: { email, note },
				}).map_err(failed)

			PostgreSQL(cfg) => {
				_rows : List({})
				_rows = Postgres.query!(cfg, "INSERT INTO waitlist (email, note) VALUES (${email}, ${note}) ON CONFLICT DO NOTHING").map_err(failed)?
				Ok({})
			}
		}

	count! : Database.Connection => Try(I64, [StoreFailed(Str)])
	count! = |connection|
		match connection {
			SQLite(db) => {
				row : { n : I64 }
				row = Sqlite.query!({ db, query: "SELECT count(*) AS n FROM waitlist", params: {}, limits: Sqlite.default_query_limits }).map_err(failed)?
				Ok(row.n)
			}

			PostgreSQL(cfg) => {
				rows : List({ n : I64 })
				rows = Postgres.query!(cfg, "SELECT count(*)::bigint AS n FROM waitlist").map_err(failed)?
				Ok((rows.first() ?? { n: 0 }).n)
			}
		}

	page_after! : Database.Connection, I64 => Try(List(Signup), [StoreFailed(Str)])
	page_after! = |connection, after|
		match connection {
			SQLite(db) => {
				rows : List(Signup)
				rows = Sqlite.query_many!({
					db,
					query: "SELECT id, email, note, created_at FROM waitlist WHERE id > :after ORDER BY id LIMIT ${page_size.to_str()}",
					params: { after },
					limits: Sqlite.default_query_limits,
				}).map_err(failed)?
				Ok(rows)
			}

			PostgreSQL(cfg) => {
				start = after.to_str()
				size = page_size.to_str()
				rows : List(Signup)
				rows = Postgres.query!(cfg, "SELECT id, email, note, to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS\"Z\"') AS created_at FROM waitlist WHERE id > ${start}::bigint ORDER BY id LIMIT ${size}::bigint").map_err(failed)?
				Ok(rows)
			}
		}

	page_size : U64
	page_size = 100

	throttle : Database.Connection -> Throttle.Storage
	throttle = |db| match db {
		SQLite(pool) => SqliteAuth.throttle(pool)
		PostgreSQL(pool) => PostgresAuth.throttle(pool)
	}
}

sqlite_migrations : List(Database.Migration)
sqlite_migrations = [
	{
		version: 1,
		statements: ["CREATE TABLE waitlist (id INTEGER PRIMARY KEY AUTOINCREMENT, email TEXT NOT NULL UNIQUE COLLATE NOCASE, note TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')))"],
	},
	{ version: 2, statements: SqliteAuth.throttle_schema },
]

postgres_migrations : List(Database.Migration)
postgres_migrations = [
	{
		version: 1,
		statements: [
			"CREATE TABLE waitlist (id BIGSERIAL PRIMARY KEY, email TEXT NOT NULL, note TEXT NOT NULL DEFAULT '', created_at TIMESTAMPTZ NOT NULL DEFAULT now())",
			"CREATE UNIQUE INDEX waitlist_email ON waitlist (lower(email))",
		],
	},
	{ version: 2, statements: PostgresAuth.throttle_schema },
]

failed : _ -> [StoreFailed(Str)]
failed = |err| StoreFailed(Str.inspect(err))
