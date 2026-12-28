import pf.Sqlite
import sql.SQLite

## Steps that run once per key: running one again returns its stored result.
Ledger :: [].{

	## Add to your migrations. Applied migrations are compared with this text byte for
	## byte, so never reformat it.
	schema : List(Str)
	schema = ["CREATE TABLE rook_steps (run TEXT NOT NULL, step TEXT NOT NULL, input TEXT NOT NULL, result TEXT NOT NULL, PRIMARY KEY(run, step)) WITHOUT ROWID"]

	## Each name is 1 to 256 bytes.
	Key : { run : Str, step : Str }

	valid_key : Key -> Bool
	valid_key = |key| valid_name(key.run) and valid_name(key.step)

	## `InputConflict`: the step ran before with another input.
	Error : [Database(Sqlite.QueryError), InputConflict, InvalidKey]

	## The first run's result, or its stored copy.
	Outcome : [Applied(Str), Replayed(Str)]

	## The work of a step, in the ledger's transaction.
	Action : Sqlite.Transaction => Try(Str, Sqlite.QueryError)

	## Run a step and store its result in one transaction.
	run! : Sqlite.Db, Key, Str, Action => Try(Outcome, Error)
	run! = |db, key, input, action!| {
		if !valid_key(key) {
			return Err(InvalidKey)
		}
		SQLite.transaction_with!(
			db,
			|e| Database(e),
			|tx| {
				query = "SELECT input, result FROM rook_steps WHERE run = :run AND step = :step"
				previous : [Some({ input : Str, result : Str }), None]
				previous = SQLite.query(query).optional!(SQLite.within(tx), key) ? |e| Database(e)
				match previous {
					Some(row) => if (input == row.input) Ok(Replayed(row.result)) else Err(InputConflict)
					None => {
						result = action!(tx) ? |e| Database(e)
						record = "INSERT INTO rook_steps(run, step, input, result) VALUES (:run, :step, :input, :result)"
						params = { run: key.run, step: key.step, input, result }
						tx.execute!({ query: record, params }) ? |e| Database(e)
						Ok(Applied(result))
					}
				}
			},
		)
	}
}

valid_name : Str -> Bool
valid_name = |name| !name.is_empty() and name.count_utf8_bytes() <= 256

expect Ledger.valid_key({ run: "run", step: Str.repeat("é", 128) })
expect !Ledger.valid_key({ run: Str.repeat("é", 129), step: "step" })
expect !Ledger.valid_key({ run: "run", step: "" })
