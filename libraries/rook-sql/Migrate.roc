import pf.Env
import pf.Stdout
import SQLite
import pf.Sqlite
import plan.MigrationPlan

## Apply migrations to SQLite at startup, and answer `roc run rook migrate`.
Migrate :: [].{

	Error : [Database(Sqlite.QueryError), HistoryMismatch, InvalidVersion]

	## Opt in to `roc run rook migrate` and `roc run rook sql check`. Call before normal server
	## initialization.
	inspect! : List(MigrationPlan.Migration) => Try({}, [Exit(I64), Fail(Str)])
	inspect! = |migrations| {
		if (Env.var_str!("ROOK_INSPECT") ?? "") == "migrate" {
			path = Env.var_str!("ROOK_SQL_PATH") ? |_| Fail("missing ROOK_SQL_PATH")
			db = SQLite.open!(path, Preserve) ? |_| Fail("cannot open migration database")
			apply!(db, migrations) ? |err| Fail("migration failed: ${Str.inspect(err)}")
			Stdout.line!("[]") ? |_| Exit(1.I64)
			return Err(Exit(0.I64))
		}
		Ok({})
	}

	## Apply an append-only plan. All pending versions and the history commit together.
	apply! : Sqlite.Db, List(MigrationPlan.Migration) => Try({}, Error)
	apply! = |db, migrations| {
		_ = MigrationPlan.pending(migrations, [])?
		if SQLite.snapshot!(db, |tx| is_current!(tx, migrations)) ? |e| Database(e) {
			return Ok({})
		}
		SQLite.transaction_with!(
			db,
			|e| Database(e),
			|tx| {
				tx.execute!({ query: MigrationPlan.table, params: {} }) ? |e| Database(e)
				pending = MigrationPlan.pending(migrations, history!(tx) ? |e| Database(e))?
				for migration in pending {
					for statement in migration.statements {
						tx.execute!({ query: statement, params: {} }) ? |e| Database(e)
					}
					recorded = { version: migration.version, source: MigrationPlan.source(migration) }
					tx.execute!({ query: record_migration, params: recorded }) ? |e| Database(e)
				}
				Ok({})
			},
		)
	}
}

record_migration : Str
record_migration = "INSERT INTO rook_migrations(version, source) VALUES (:version, :source)"

is_current! = |tx, migrations| {
	table : { present : I64 }
	table = tx.query!({
		query: "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE name='rook_migrations' AND type='table') AS present",
		params: {},
		limits: Sqlite.default_query_limits,
	})?
	if table.present == 0 {
		return Ok(False)
	}
	history = history!(tx)?
	Ok(MigrationPlan.pending(migrations, history) == Ok([]))
}

history! : Sqlite.Transaction => Try(List(MigrationPlan.Applied), Sqlite.QueryError)
history! = |tx|
	tx.query_many!({ query: MigrationPlan.history, params: {}, limits: Sqlite.default_query_limits })
