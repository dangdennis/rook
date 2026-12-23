import plan.MigrationPlan
import pf.Env
import SQLite
import pf.Sqlite
import Migrate
import Postgres
import rook.Duration

Database :: [].{

	## An open SQLite pool or a handle to the configured PostgreSQL pool.
	Connection : [SQLite(Sqlite.Db), PostgreSQL(Postgres)]

	Migration : MigrationPlan.Migration

	MigrationError : [SQLite(Migrate.Error), PostgreSQL(Postgres.Error)]

	migrate! : Connection, List(Migration) => Try({}, MigrationError)
	migrate! = |connection, migrations| match connection {
		SQLite(pool) => Migrate.apply!(pool, migrations).map_err(|err| SQLite(err))
		PostgreSQL(cfg) => Postgres.migrate!(cfg, migrations).map_err(|err| PostgreSQL(err))
	}

	Config : [SQLite(Str), PostgreSQL]

	## Check a backend name: `sqlite` with its file, or `postgres`.
	config : { backend : Str, file : Str } -> Try(Config, [UnknownBackend])
	config = |{ backend, file }| match backend {
		"sqlite" => Ok(SQLite(file))
		"postgres" => Ok(PostgreSQL)
		_ => Err(UnknownBackend)
	}

	## Open the backend. SQLite opens in WAL mode.
	connect! : Config => Try(Connection, [OpenFailed])
	connect! = |selected| match selected {
		SQLite(file) => {
			db = SQLite.open!(file, Wal) ? |_| OpenFailed
			Ok(SQLite(db))
		}
		PostgreSQL => {
			cfg = Postgres.open(Duration.seconds(6)) ? |_| OpenFailed
			Ok(PostgreSQL(cfg))
		}
	}

	## Open the backend that `ROOK_BACKEND` names (`sqlite` by default, or `postgres`),
	## with `ROOK_DB` or `default_file` as the SQLite file.
	open! : Str => Try(Connection, [UnknownBackend, OpenFailed])
	open! = |default_file| {
		backend = Env.var_str!("ROOK_BACKEND") ?? "sqlite"
		file = Env.var_str!("ROOK_DB") ?? default_file
		selected = config({ backend, file })?
		Ok(connect!(selected)?)
	}
}

expect Database.config({ backend: "sqlite", file: "app.sqlite" }) == Ok(SQLite("app.sqlite"))
expect Database.config({ backend: "postgres", file: "app.sqlite" }) == Ok(PostgreSQL)
expect Database.config({ backend: "mysql", file: "app.sqlite" }) == Err(UnknownBackend)
