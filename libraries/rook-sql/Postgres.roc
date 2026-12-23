import plan.MigrationPlan
import pf.Pg
import rook.Duration
import PgRow
import Statement

## The native PostgreSQL pool with a deadline for each transaction. In a `Statement`
## literal, each `${value}` becomes a bound parameter.
Postgres :: { timeout_ms : U64 }.{
	Error : Pg.Error

	## Connections are acquired on the first query. `deadline` is for each transaction,
	## from 1 millisecond to 1 minute.
	open : Duration -> Try(Postgres, [InvalidInput])
	open = |deadline| {
		ms = deadline.to_millis()
		if ms < 1 or ms > 60_000 {
			return Err(InvalidInput)
		}
		Ok(Postgres.{ timeout_ms: ms.to_u64_wrap() })
	}

	## Run one statement in an implicit transaction. Annotate the result as
	## `List(YourRow)`, or `List({})` for a command with no rows.
	query! : Postgres, Statement => Try(List(row), Error)
		where [row.parser_for : PgRow -> PgRow.Parser(row)]
	query! = |db, statement| run!(db, Single(bound(statement)))

	## Run a nonempty batch atomically. Only the final statement supplies rows.
	transaction! : Postgres, List(Statement) => Try(List(row), Error)
		where [row.parser_for : PgRow -> PgRow.Parser(row)]
	transaction! = |db, statements| {
		if statements.is_empty() or statements.len() > 128 {
			return Err(InvalidInput)
		}
		run!(db, Transaction(statements.map(bound)))
	}

	## Apply an append-only plan. Startups that run at once take turns, and changed or
	## missing versions are refused.
	migrate! : Postgres, List(MigrationPlan.Migration) => Try({}, Error)
	migrate! = |db, migrations| {
		_ = MigrationPlan.pending(migrations, []) ? |_| InvalidInput
		plan = Json.to_str(migrations)
		apply : List(Statement)
		apply =
			if plan.count_utf8_bytes() <= 65536 {
				["SELECT pg_temp.rook_migrate(${plan}::jsonb)"]
			} else {
				upload_manifest!(db, plan)?
			}
		setup : List(Statement)
		setup = [
			migration_lock,
			"CREATE TABLE IF NOT EXISTS rook_migrations (version BIGINT PRIMARY KEY, source JSONB NOT NULL)",
			migration_function,
		]
		_rows : List({})
		_rows = transaction!(db, setup.concat(apply))?
		Ok({})
	}
}

migration_lock : Statement
migration_lock = "SELECT pg_advisory_xact_lock(641199204181::bigint)"

upload_manifest! : Postgres, Str => Try(List(Statement), Postgres.Error)
upload_manifest! = |db, plan| {
	receipt : List({ id : Str })
	receipt = Postgres.transaction!(
		db,
		[
			migration_lock,
			"CREATE TABLE IF NOT EXISTS rook_migration_uploads (upload uuid, part bigint, body text NOT NULL, created_at timestamptz NOT NULL DEFAULT now(), PRIMARY KEY(upload, part))",
			"DELETE FROM rook_migration_uploads WHERE created_at < now() - interval '1 day'",
			"SELECT gen_random_uuid()::text AS id",
		],
	)?
	id = match receipt {
		[row] => row.id
		_ => return Err(Committed(UnexpectedOutput))
	}
	bytes = plan.to_utf8()
	var $start = 0.U64
	var $part = 0.U64
	while $start < bytes.len() {
		var $end = ($start + 65536).min(bytes.len())
		# Step back over continuation bytes to a character boundary.
		while (bytes.get($end) ?? 0) >= 128 and (bytes.get($end) ?? 0) < 192 {
			$end = $end - 1
		}
		body = Str.from_utf8_lossy(bytes.sublist({ start: $start, len: $end - $start }))
		part = $part.to_str()
		upload = "INSERT INTO rook_migration_uploads(upload,part,body) VALUES (${id}::uuid,${part}::bigint,${body})"
		_rows : List({})
		_rows = Postgres.query!(db, upload)?
		$part = $part + 1
		$start = $end
	}
	parts = $part.to_str()
	Ok([
		"SELECT pg_temp.rook_migrate((CASE WHEN count(*) = ${parts}::bigint THEN string_agg(body,'' ORDER BY part) ELSE 'incomplete manifest' END)::jsonb) FROM rook_migration_uploads WHERE upload=${id}::uuid",
		"DELETE FROM rook_migration_uploads WHERE upload=${id}::uuid",
	])
}

migration_function : Statement
migration_function =
	\\CREATE FUNCTION pg_temp.rook_migrate(plan jsonb) RETURNS void LANGUAGE plpgsql AS $fn$
	\\DECLARE item jsonb; old_source jsonb; ddl text; n bigint;
	\\BEGIN
	\\  IF EXISTS (SELECT version FROM rook_migrations EXCEPT
	\\    SELECT (e->>'version')::bigint FROM jsonb_array_elements(plan) e)
	\\    THEN RAISE EXCEPTION 'migration missing from plan'; END IF;
	\\  FOR item IN SELECT value FROM jsonb_array_elements(plan) LOOP
	\\    n := (item->>'version')::bigint;
	\\    SELECT source INTO old_source FROM rook_migrations WHERE version = n;
	\\    IF FOUND THEN
	\\      IF old_source <> item->'statements' THEN RAISE EXCEPTION 'migration drift at %', n; END IF;
	\\    ELSE
	\\      IF EXISTS (SELECT 1 FROM rook_migrations WHERE version > n) THEN RAISE EXCEPTION 'migration out of order'; END IF;
	\\      FOR ddl IN SELECT jsonb_array_elements_text(item->'statements') LOOP EXECUTE ddl; END LOOP;
	\\      INSERT INTO rook_migrations VALUES (n, item->'statements');
	\\    END IF;
	\\  END LOOP;
	\\END $fn$

bound : Statement -> Pg.Statement
bound = |s| { sql: s.sql(), params: s.params() }

run! : Postgres, Pg.Plan => Try(List(row), Postgres.Error)
	where [row.parser_for : PgRow -> PgRow.Parser(row)]
run! = |db, plan| {
	result = Pg.run!(plan, db.timeout_ms)?
	PgRow.decode(result).map_err(|_| Committed(UnexpectedOutput))
}

expect Postgres.open(Duration.millis(1)).is_ok()
expect Postgres.open(Duration.minutes(1)).is_ok()
expect Postgres.open(Duration.zero).is_err()
expect Postgres.open(Duration.millis(60_001)).is_err()
expect Postgres.open(Duration.seconds(-1)).is_err()
