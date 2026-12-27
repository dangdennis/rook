## Decide which migrations to run, without touching a database. The caller runs `table`,
## reads `history`, executes what `pending` returns and records each version with its
## `source`, all in one transaction. Every tool that does this can share one
## `rook_migrations` table.
MigrationPlan :: [].{

	## A positive version and its trusted SQL statements.
	Migration : { version : I64, statements : List(Str) }

	## A version and the statements it ran, as JSON.
	Applied : { version : I64, source : Str }

	table : Str
	table = "CREATE TABLE IF NOT EXISTS rook_migrations (version INTEGER PRIMARY KEY, source TEXT NOT NULL)"

	history : Str
	history = "SELECT version, source FROM rook_migrations ORDER BY version"

	source : Migration -> Str
	source = |migration| Json.to_str(migration.statements)

	## The migrations still to run. Versions must be positive and increasing, and each
	## needs a statement (`InvalidVersion`). The recorded rows must equal the first
	## migrations, statement for statement: after an edit or a removal
	## (`HistoryMismatch`), run nothing.
	pending :
		List(Migration), List(Applied) -> Try(List(Migration), [HistoryMismatch, InvalidVersion])
	pending = |migrations, applied| {
		var $previous = 0.I64
		for migration in migrations {
			if migration.version <= $previous or migration.statements.is_empty() {
				return Err(InvalidVersion)
			}
			$previous = migration.version
		}
		recorded = |m| { version: m.version, source: source(m) }
		known = migrations.take_first(applied.len()).map(recorded)
		if known != applied {
			return Err(HistoryMismatch)
		}
		Ok(migrations.drop_first(applied.len()))
	}
}

test_one : MigrationPlan.Migration
test_one = { version: 1.I64, statements: ["CREATE TABLE a(x)"] }

test_two : MigrationPlan.Migration
test_two = { version: 2.I64, statements: ["CREATE TABLE b(x)", "CREATE INDEX b_x ON b(x)"] }

applied_row = |migration| { version: migration.version, source: MigrationPlan.source(migration) }

expect MigrationPlan.pending([test_one, test_two], []) == Ok([test_one, test_two])
expect MigrationPlan.pending([test_one, test_two], [applied_row(test_one)]) == Ok([test_two])
expect MigrationPlan.pending([test_one, test_two], [applied_row(test_one), applied_row(test_two)]) == Ok([])
expect MigrationPlan.pending([test_one], [applied_row(test_one), applied_row(test_two)])
	== Err(HistoryMismatch)
expect MigrationPlan.pending([test_one, test_two], [applied_row(test_two)]) == Err(HistoryMismatch)
expect {
	edited = { version: 1.I64, source: "[\"DROP TABLE a\"]" }
	MigrationPlan.pending([test_one, test_two], [edited]) == Err(HistoryMismatch)
}
expect MigrationPlan.pending([test_two, test_one], []) == Err(InvalidVersion)
expect MigrationPlan.pending([{ version: 0, statements: ["x"] }], []) == Err(InvalidVersion)
expect MigrationPlan.pending([{ version: 1, statements: [] }], []) == Err(InvalidVersion)
