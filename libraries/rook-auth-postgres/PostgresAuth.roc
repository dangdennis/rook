import auth.Auth
import rook.JsonValue
import auth.Logins
import auth.OAuth
import auth.Throttle
import sql.Postgres
import sql.Statement

## rook-auth's storage in PostgreSQL, in the tables `rook_sessions` and `rook_throttle`.
## Add `schema` to your migrations as one version, and `oauth_schema` as another if
## people can connect agents, with `oauth_index` after it.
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

	## For `oauth`, in tables named `rook_oauth_...`.
	oauth_schema : List(Str)
	oauth_schema = [
		"CREATE TABLE rook_oauth_clients (id TEXT PRIMARY KEY, name TEXT NOT NULL, redirects TEXT NOT NULL, created BIGINT NOT NULL)",
		"CREATE TABLE rook_oauth_codes (digest TEXT PRIMARY KEY, client TEXT NOT NULL, owner TEXT NOT NULL, redirect TEXT NOT NULL, challenge TEXT NOT NULL, resource TEXT NOT NULL, scope TEXT NOT NULL, expires BIGINT NOT NULL)",
		"CREATE INDEX rook_oauth_code_client ON rook_oauth_codes(client)",
		"CREATE TABLE rook_oauth_connections (id TEXT PRIMARY KEY, client TEXT NOT NULL, owner TEXT NOT NULL, resource TEXT NOT NULL, scope TEXT NOT NULL, code TEXT NOT NULL UNIQUE, access TEXT NOT NULL UNIQUE, access_expires BIGINT NOT NULL, refresh TEXT NOT NULL UNIQUE, created BIGINT NOT NULL, expires BIGINT NOT NULL)",
		"CREATE INDEX rook_oauth_connection_owner ON rook_oauth_connections(owner)",
		"CREATE INDEX rook_oauth_connection_client ON rook_oauth_connections(client)",
		"CREATE TABLE rook_oauth_replaced (refresh TEXT PRIMARY KEY, connection TEXT NOT NULL, expires BIGINT NOT NULL)",
	]

	## Keeps registering an agent fast when many have. Add it as a version after
	## `oauth_schema`.
	oauth_index : List(Str)
	oauth_index = ["CREATE INDEX rook_oauth_client_created ON rook_oauth_clients(created)"]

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

	oauth : Postgres -> OAuth.Storage
	oauth = |db| OAuth.Storage.{
		add_client!: |{ client, now, stale, capacity }| {
			at = now.to_str()
			oldest = stale.to_str()
			most = capacity.to_str()
			id = client.id
			name = client.name
			redirects = Json.to_str(client.redirects)
			cleared : Statement
			cleared =
				\\DELETE FROM rook_oauth_clients k WHERE k.created <= ${oldest}::bigint
				\\ AND NOT EXISTS (SELECT 1 FROM rook_oauth_codes c WHERE c.client = k.id)
				\\ AND NOT EXISTS (SELECT 1 FROM rook_oauth_connections c WHERE c.client = k.id)
			room : Statement
			room =
				\\DELETE FROM rook_oauth_clients WHERE (SELECT COUNT(*) FROM rook_oauth_clients) >= ${most}::bigint
				\\ AND id = (SELECT k.id FROM rook_oauth_clients k
				\\  WHERE NOT EXISTS (SELECT 1 FROM rook_oauth_codes c WHERE c.client = k.id)
				\\   AND NOT EXISTS (SELECT 1 FROM rook_oauth_connections c WHERE c.client = k.id)
				\\  ORDER BY k.created, k.id LIMIT 1)
			added : Statement
			added =
				\\INSERT INTO rook_oauth_clients(id, name, redirects, created)
				\\SELECT ${id}, ${name}, ${redirects}, ${at}::bigint
				\\ WHERE (SELECT COUNT(*) FROM rook_oauth_clients) < ${most}::bigint
				\\RETURNING id
			rows : List({ id : Str })
			rows = db.transaction!([
				"LOCK TABLE rook_oauth_clients IN SHARE ROW EXCLUSIVE MODE",
				"DELETE FROM rook_oauth_codes WHERE expires <= ${at}::bigint",
				"DELETE FROM rook_oauth_connections WHERE expires <= ${at}::bigint",
				cleared,
				room,
				added,
			]) ? |_| Unavailable
			Ok(if (rows.is_empty()) Full else Added)
		},
		client!: |id| {
			rows : List({ name : Str, redirects : Str })
			rows = db.query!("SELECT name, redirects FROM rook_oauth_clients WHERE id = ${id}") ? |_| Unavailable
			match rows {
				[{ name, redirects }] => {
					addresses : List(Str)
					addresses = JsonValue.parse_typed(redirects) ? |_| Unavailable
					Ok(Some({ id, name, redirects: addresses }))
				}
				_ => Ok(None)
			}
		},
		add_code!: |{ code, client, owner, redirect, challenge, resource, scope, now, expires }| {
			at = now.to_str()
			until = expires.to_str()
			added : Statement
			added =
				\\INSERT INTO rook_oauth_codes(digest, client, owner, redirect, challenge, resource, scope, expires)
				\\VALUES (${code}, ${client}, ${owner}, ${redirect}, ${challenge}, ${resource}, ${scope}, ${until}::bigint)
			run!(db, ["DELETE FROM rook_oauth_codes WHERE expires <= ${at}::bigint", added])
		},
		redeem!: |{ code, client, redirect, challenge, resource, now, id, access, access_expires, refresh, expires }| {
			at = now.to_str()
			access_until = access_expires.to_str()
			until = expires.to_str()
			ended : Statement
			ended = "DELETE FROM rook_oauth_connections WHERE code = ${code} OR expires <= ${at}::bigint"
			started : Statement
			started =
				\\WITH taken AS (
				\\ DELETE FROM rook_oauth_codes
				\\ WHERE digest = ${code} AND client = ${client} AND redirect = ${redirect}
				\\  AND challenge = ${challenge} AND resource = ${resource} AND expires > ${at}::bigint
				\\ RETURNING owner, scope
				\\)
				\\INSERT INTO rook_oauth_connections(id, client, owner, resource, scope, code, access, access_expires, refresh, created, expires)
				\\SELECT ${id}, ${client}, owner, ${resource}, scope, ${code}, ${access}, ${access_until}::bigint, ${refresh}, ${at}::bigint, ${until}::bigint
				\\FROM taken RETURNING scope
			rows : List({ scope : Str })
			rows = db.transaction!([one_exchange, ended, started]) ? |_| Unavailable
			match rows {
				[row] => Ok(Granted(row.scope))
				_ => Ok(Refused)
			}
		},
		refresh!: |{ refresh, client, resource, now, access, access_expires, next }| {
			at = now.to_str()
			access_until = access_expires.to_str()
			reused : Statement
			reused =
				\\DELETE FROM rook_oauth_connections WHERE client = ${client}
				\\ AND id IN (SELECT connection FROM rook_oauth_replaced WHERE refresh = ${refresh})
			replaced : Statement
			replaced =
				\\WITH moved AS (
				\\ UPDATE rook_oauth_connections SET refresh = ${next}, access = ${access},
				\\  access_expires = LEAST(${access_until}::bigint, expires)
				\\ WHERE refresh = ${refresh} AND client = ${client} AND resource = ${resource} AND expires > ${at}::bigint
				\\ RETURNING id, scope, access_expires, expires
				\\), kept AS (
				\\ INSERT INTO rook_oauth_replaced(refresh, connection, expires) SELECT ${refresh}, id, expires FROM moved
				\\)
				\\SELECT scope, access_expires FROM moved
			rows : List({ scope : Str, access_expires : I64 })
			rows = db.transaction!([one_exchange, reused, "DELETE FROM rook_oauth_replaced WHERE expires <= ${at}::bigint", replaced]) ? |_| Unavailable
			match rows {
				[row] => Ok(Granted(row))
				_ => Ok(Refused)
			}
		},
		find!: |{ access, resource, now }| {
			at = now.to_str()
			query : Statement
			query =
				\\SELECT id, owner, scope FROM rook_oauth_connections
				\\WHERE access = ${access} AND resource = ${resource}
				\\ AND access_expires > ${at}::bigint AND expires > ${at}::bigint
			rows : List({ id : Str, owner : Str, scope : Str })
			rows = db.query!(query) ? |_| Unavailable
			match rows {
				[row] => Ok(Some(row))
				_ => Ok(None)
			}
		},
		list!: |{ owner, now }| {
			at = now.to_str()
			query : Statement
			query =
				\\SELECT c.id, COALESCE(k.name, 'An agent') AS client, c.scope, c.created, c.expires
				\\FROM rook_oauth_connections c LEFT JOIN rook_oauth_clients k ON k.id = c.client
				\\WHERE c.owner = ${owner} AND c.expires > ${at}::bigint
				\\ORDER BY c.created DESC, c.id LIMIT 1000
			rows : List(OAuth.Connection)
			rows = db.query!(query) ? |_| Unavailable
			Ok(rows)
		},
		revoke!: |which| run!(
			db,
			match which {
				One({ owner, id }) => ["DELETE FROM rook_oauth_connections WHERE owner = ${owner} AND id = ${id}"]
				Token({ client, digest }) => ["DELETE FROM rook_oauth_connections WHERE client = ${client} AND (access = ${digest} OR refresh = ${digest})"]
				All(owner) => ["DELETE FROM rook_oauth_codes WHERE owner = ${owner}", "DELETE FROM rook_oauth_connections WHERE owner = ${owner}"]
			},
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

## Take codes and refresh tokens in turn, so that the second of two concurrent uses sees
## the first and ends the connection.
one_exchange : Statement
one_exchange = "LOCK TABLE rook_oauth_connections IN SHARE ROW EXCLUSIVE MODE"
