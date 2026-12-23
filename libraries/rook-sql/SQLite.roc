import pf.Path
import pf.Sqlite

## Bounded SQLite statements and transactions. Write a statement with
## `SQLite.query(text)` and run it on `SQLite.pool(db)` or `SQLite.within(tx)`.
SQLite :: [].{

	Connection : [Pool(Sqlite.Db), Within(Sqlite.Transaction)]

	## Run each statement in its own implicit transaction.
	pool : Sqlite.Db -> Connection
	pool = |db| Pool(db)

	within : Sqlite.Transaction -> Connection
	within = |tx| Within(tx)

	## A statement with default limits. Annotate the result type where you run it.
	query : Str -> Query
	query = |text| Query.{ text, limits: Sqlite.default_query_limits }

	Query :: { text : Str, limits : Sqlite.QueryLimits }.{

		max_rows : Query, U64 -> Query
		max_rows = |q, n| { ..q, limits: { ..q.limits, max_rows: n } }

		timeout_ms : Query, U64 -> Query
		timeout_ms = |q, n| { ..q, limits: { ..q.limits, timeout_ms: n } }

		## Limit the encoded size of the result.
		max_bytes : Query, U64 -> Query
		max_bytes = |q, n| { ..q, limits: { ..q.limits, max_bytes: n } }

		prepare! : Query, Connection => Try(Sqlite.Stmt, Sqlite.QueryError)
		prepare! = |q, connection| match connection {
			Pool(db) => Sqlite.prepare!({ db, query: q.text })
			Within(tx) => tx.prepare!(q.text)
		}

		all! = |q, connection, params| {
			stmt = Query.prepare!(q, connection)?
			stmt.query_many!(params, q.limits)
		}

		## Exactly one record or scalar. Zero and multiple rows are distinct errors.
		one! = |q, connection, params| {
			stmt = Query.prepare!(q, connection)?
			stmt.query!(params, q.limits)
		}

		## Gives `None` for zero rows. Extra rows are still an error.
		optional! = |q, connection, params| match Query.one!(q, connection, params) {
			Ok(row) => Ok(Some(row))
			Err(NoRowsReturned) => Ok(None)
			Err(err) => Err(err)
		}

		## Use ORDER BY and LIMIT 1, so that the query does not find more rows than it
		## needs.
		first! = |q, connection, params| {
			rows = Query.all!(q, connection, params)?
			rows.first().map_err(|_| NoRowsReturned)
		}

		## Run a statement with no result rows. For a value, use RETURNING and `one!`.
		execute! = |q, connection, params| {
			stmt = Query.prepare!(q, connection)?
			stmt.execute!(params)
		}
	}

	## Open a file-backed pool. `Preserve` keeps the database's journal mode, or
	## SQLite's rollback journal for a new file. A statement waits up to 5 seconds for a
	## lock, then fails as busy.
	open! : Str, [Preserve, Wal, Delete] => Try(Sqlite.Db, Sqlite.QueryError)
	open! = |file, journal| {
		config = { ..Sqlite.default_config(Path.utf8(file)), busy_timeout_ms: 5_000 }
		match journal {
			Wal => Sqlite.open!({ ..config, journal_mode: Wal })
			Delete => Sqlite.open!({ ..config, journal_mode: Delete })
			Preserve => if file.is_empty() or file == ":memory:" or file.to_utf8().contains(0) {
				Err(SqliteErr(CanNotOpen, "Preserve requires a database file"))
			} else {
				Sqlite.open!({ ..config, journal_mode: Preserve })
			}
		}
	}

	## Commits when the callback succeeds and rolls back when it fails.
	Work(value, err) : Sqlite.Transaction => Try(value, err)

	## Takes the writer lock before the callback runs.
	transaction! : Sqlite.Db, Work(value, Sqlite.QueryError) => Try(value, Sqlite.QueryError)
	transaction! = |db, write!| transaction_with!(db, |e| e, write!)

	## A transaction with the app's own error type. `map_error` converts failures of the
	## transaction itself, and a rollback failure takes precedence over the callback's
	## error.
	transaction_with! : Sqlite.Db, (Sqlite.QueryError -> err), Work(value, err) => Try(value, err)
	transaction_with! = |db, map_error, write!| scoped!(db, Immediate, map_error, write!)

	## A deferred transaction for related reads. The first read fixes the snapshot.
	snapshot! : Sqlite.Db, Work(value, Sqlite.QueryError) => Try(value, Sqlite.QueryError)
	snapshot! = |db, read!| scoped!(db, Deferred, |e| e, read!)
}

scoped! :
	Sqlite.Db, Sqlite.TransactionMode, (Sqlite.QueryError -> err), SQLite.Work(value, err) => Try(value, err)
scoped! = |db, mode, map_error, work!| {
	tx = Sqlite.begin!(db, mode) ? map_error
	match work!(tx) {
		Err(problem) => {
			tx.rollback!() ? map_error
			Err(problem)
		}
		Ok(value) => {
			tx.commit!() ? map_error
			Ok(value)
		}
	}
}
