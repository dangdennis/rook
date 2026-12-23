import auth.Auth
import auth.Logins
import auth.Throttle
import sql.Postgres
import sql.Statement

## rook-auth's storage in PostgreSQL, in the tables `rook_sessions` and `rook_throttle`.
## Add `schema` to your migrations as one version.
PostgresAuth :: [].{

	## Applied migrations are compared with these texts byte for byte, so never reformat
	## them.
	schema : List(Str)
	schema = [
		"CREATE TABLE rook_sessions (digest TEXT PRIMARY KEY, owner TEXT NOT NULL, expires BIGINT NOT NULL)",
		"CREATE INDEX rook_session_owner ON rook_sessions(owner, expires)",
	].concat(throttle_schema)

	throttle_schema : List(Str)
	throttle_schema = ["CREATE TABLE rook_throttle (digest TEXT PRIMARY KEY, failures BIGINT NOT NULL, ends BIGINT NOT NULL)"]

	storage : Postgres -> Auth.Storage
	storage = |db| { logins: PostgresAuth.logins(db), throttle: PostgresAuth.throttle(db) }

	logins : Postgres -> Logins.Storage
	logins = |db| Logins.Storage.{
		find!: |{ owner, digest, now }| {
			at = now.to_str()
			query : Statement
			query =
				\\SELECT expires FROM rook_sessions
				\\WHERE owner = ${owner} AND digest = ${digest} AND expires > ${at}::bigint
			rows : List({ expires : I64 })
			rows = db.query!(query) ? |_| Unavailable
			Ok(
				match rows.first() {
					Ok(row) => Some(row.expires)
					Err(_) => None
				},
			)
		},
		start!: |{ owner, old, digest, expires, now }| {
			at = now.to_str()
			until = expires.to_str()
			replaced : Statement
			replaced =
				\\DELETE FROM rook_sessions
				\\WHERE expires <= ${at}::bigint OR (owner = ${owner} AND digest = ${old})
			added : Statement
			added =
				\\INSERT INTO rook_sessions(owner, digest, expires)
				\\VALUES (${owner}, ${digest}, ${until}::bigint)
			run!(db, [replaced, added])
		},
		list!: |{ owner, now }| {
			at = now.to_str()
			# At most 1,000 rows, so one account's sessions cannot fill memory.
			query : Statement
			query =
				\\SELECT digest, expires FROM rook_sessions
				\\WHERE owner = ${owner} AND expires > ${at}::bigint
				\\ORDER BY expires DESC, digest LIMIT 1000
			rows : List({ digest : Str, expires : I64 })
			rows = db.query!(query) ? |_| Unavailable
			Ok(rows)
		},
		revoke!: |{ owner, which }|
			run!(
				db,
				[
					match which {
						One(digest) => "DELETE FROM rook_sessions WHERE owner = ${owner} AND digest = ${digest}"
						AllBut(keep) => "DELETE FROM rook_sessions WHERE owner = ${owner} AND digest <> ${keep}"
						All => "DELETE FROM rook_sessions WHERE owner = ${owner}"
					},
				],
			),
	}

	throttle : Postgres -> Throttle.Storage
	throttle = |db| Throttle.Storage.{
		reserve!: |{ now, slots }| {
			at = now.to_str()
			data = Json.to_str(slots)
			expired : Statement
			expired = "DELETE FROM rook_throttle WHERE ends<=${at}::bigint"
			reserve : Statement
			reserve =
				\\WITH wanted AS (
				\\ SELECT * FROM jsonb_to_recordset(${data}::jsonb) AS w(bucket text, slot text, ends bigint, capacity bigint)
				\\), blocked AS (
				\\ SELECT COALESCE(MAX(w.ends - ${at}::bigint),0) AS wait_seconds FROM wanted w
				\\ WHERE (SELECT COALESCE(SUM(GREATEST(t.failures,1)),0) FROM rook_throttle t
				\\        WHERE left(t.digest,64)=w.bucket) >= w.capacity
				\\), admitted AS (
				\\ INSERT INTO rook_throttle(digest,failures,ends)
				\\ SELECT DISTINCT slot,0,ends FROM wanted WHERE (SELECT wait_seconds FROM blocked)=0
				\\)
				\\SELECT wait_seconds FROM blocked
			rows : List({ wait_seconds : I64 })
			rows = db.transaction!([writer_lock, expired, reserve]) ? |_| Unavailable
			match rows {
				[row] => Ok(row.wait_seconds)
				_ => Err(Unavailable)
			}
		},
		finish!: |slots, outcome| {
			data = Json.to_str(slots)
			update : Statement
			update = match outcome {
				Charged => "UPDATE rook_throttle SET failures=1 WHERE failures=0 AND digest IN (SELECT slot FROM jsonb_to_recordset(${data}::jsonb) AS s(slot text))"
				Cancelled => "DELETE FROM rook_throttle WHERE failures=0 AND digest IN (SELECT slot FROM jsonb_to_recordset(${data}::jsonb) AS s(slot text))"
				Succeeded =>
					\\DELETE FROM rook_throttle t USING jsonb_to_recordset(${data}::jsonb)
					\\ AS s(bucket text,slot text,ends bigint,clear_local boolean)
					\\ WHERE (t.digest=s.slot AND t.failures=0)
					\\ OR (s.clear_local AND t.failures>0 AND t.ends=s.ends AND left(t.digest,64)=s.bucket AND EXISTS (SELECT 1 FROM rook_throttle p WHERE p.digest=s.slot AND p.failures=0))
			}
			run!(db, [writer_lock, update])
		},
	}
}

# Serializes only the short admission and completion transactions. Hashing happens after
# commit, outside this lock.
writer_lock : Statement
writer_lock = "LOCK TABLE rook_throttle IN SHARE ROW EXCLUSIVE MODE"

## One transaction for the whole batch.
run! : Postgres, List(Statement) => Try({}, [Unavailable])
run! = |db, statements| {
	_rows : List({})
	_rows = db.transaction!(statements) ? |_| Unavailable
	Ok({})
}

expect PostgresAuth.schema.len() == 3
