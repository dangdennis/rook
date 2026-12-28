import pf.Sqlite
import rook.JsonValue
import auth.Auth
import auth.Logins
import auth.OAuth
import auth.Throttle
import sql.SQLite

## rook-auth's storage in SQLite, in the tables `rook_sessions` and `rook_throttle`.
## Add `schema` to your migrations as one version, and `oauth_schema` as another if
## people can connect agents, with `oauth_index` after it.
SqliteAuth :: [].{

	## Applied migrations are compared with these texts byte for byte, so never reformat
	## them.
	schema : List(Str)
	schema = [
		"CREATE TABLE rook_sessions(digest TEXT PRIMARY KEY, owner TEXT NOT NULL, expires INTEGER NOT NULL) WITHOUT ROWID",
		"CREATE INDEX rook_session_owner ON rook_sessions(owner,expires)",
	].concat(throttle_schema)

	## For an app that uses only `throttle`.
	throttle_schema : List(Str)
	throttle_schema = ["CREATE TABLE IF NOT EXISTS rook_throttle(digest TEXT PRIMARY KEY, failures INTEGER NOT NULL, ends INTEGER NOT NULL) WITHOUT ROWID"]

	## For `oauth`, in tables named `rook_oauth_...`.
	oauth_schema : List(Str)
	oauth_schema = [
		"CREATE TABLE rook_oauth_clients(id TEXT PRIMARY KEY, name TEXT NOT NULL, redirects TEXT NOT NULL, created INTEGER NOT NULL) WITHOUT ROWID",
		"CREATE TABLE rook_oauth_codes(digest TEXT PRIMARY KEY, client TEXT NOT NULL, owner TEXT NOT NULL, redirect TEXT NOT NULL, challenge TEXT NOT NULL, resource TEXT NOT NULL, scope TEXT NOT NULL, expires INTEGER NOT NULL) WITHOUT ROWID",
		"CREATE INDEX rook_oauth_code_client ON rook_oauth_codes(client)",
		"CREATE TABLE rook_oauth_connections(id TEXT PRIMARY KEY, client TEXT NOT NULL, owner TEXT NOT NULL, resource TEXT NOT NULL, scope TEXT NOT NULL, code TEXT NOT NULL UNIQUE, access TEXT NOT NULL UNIQUE, access_expires INTEGER NOT NULL, refresh TEXT NOT NULL UNIQUE, created INTEGER NOT NULL, expires INTEGER NOT NULL) WITHOUT ROWID",
		"CREATE INDEX rook_oauth_connection_owner ON rook_oauth_connections(owner)",
		"CREATE INDEX rook_oauth_connection_client ON rook_oauth_connections(client)",
		"CREATE TABLE rook_oauth_replaced(refresh TEXT PRIMARY KEY, connection TEXT NOT NULL, expires INTEGER NOT NULL) WITHOUT ROWID",
	]

	## Keeps registering an agent fast when many have. Add it as a version after
	## `oauth_schema`.
	oauth_index : List(Str)
	oauth_index = ["CREATE INDEX rook_oauth_client_created ON rook_oauth_clients(created)"]

	storage : Sqlite.Db -> Auth.Storage
	storage = |db| { logins: SqliteAuth.logins(db), throttle: SqliteAuth.throttle(db) }

	logins : Sqlite.Db -> Logins.Storage
	logins = |db| Logins.Storage.{
		find!: |{ owner, digest, now }| {
			expiry : [Some(I64), None]
			expiry = SQLite.query(find_login).optional!(SQLite.pool(db), { owner, digest, now }) ? |_| Unavailable
			Ok(expiry)
		},
		start!: |{ owner, old, digest, expires, now }|
			SQLite.transaction!(
				db,
				|tx| {
					tx.execute!({ query: replace_login, params: { owner, now, old } })?
					tx.execute!({ query: insert_login, params: { owner, digest, expires } })?
					Ok({})
				},
			).map_err(|_| Unavailable),
		list!: |{ owner, now }| {
			rows : List({ digest : Str, expires : I64 })
			rows = SQLite.query(list_logins).all!(SQLite.pool(db), { owner, now }) ? |_| Unavailable
			Ok(rows)
		},
		revoke!: |{ owner, which }| {
			_ = match which {
				One(digest) => Sqlite.execute!({ db, query: "${revoke_logins} AND digest=:digest", params: { owner, digest } })
				AllBut(keep) => Sqlite.execute!({ db, query: "${revoke_logins} AND digest<>:keep", params: { owner, keep } })
				All => Sqlite.execute!({ db, query: revoke_logins, params: { owner } })
			} ? |_| Unavailable
			Ok({})
		},
	}

	oauth : Sqlite.Db -> OAuth.Storage
	oauth = |db| OAuth.Storage.{
		add_client!: |{ client, now, stale, capacity }| SQLite.transaction!(
			db,
			|tx| {
				tx.execute!({ query: "DELETE FROM rook_oauth_codes WHERE expires<=:now", params: { now: now } })?
				tx.execute!({ query: "DELETE FROM rook_oauth_connections WHERE expires<=:now", params: { now: now } })?
				tx.execute!({ query: drop_stale_clients, params: { stale: stale } })?
				tx.execute!({ query: make_room, params: { capacity: capacity } })?
				added : List({ id : Str })
				added = SQLite.query(insert_client).all!(SQLite.within(tx), { id: client.id, name: client.name, redirects: Json.to_str(client.redirects), now, capacity })?
				Ok(if (added.is_empty()) Full else Added)
			},
		).map_err(|_| Unavailable),
		client!: |id| {
			row : [Some({ name : Str, redirects : Str }), None]
			row = SQLite.query("SELECT name,redirects FROM rook_oauth_clients WHERE id=:id").optional!(SQLite.pool(db), { id: id }) ? |_| Unavailable
			match row {
				Some({ name, redirects }) => {
					addresses : List(Str)
					addresses = JsonValue.parse_typed(redirects) ? |_| Unavailable
					Ok(Some({ id, name, redirects: addresses }))
				}
				None => Ok(None)
			}
		},
		add_code!: |{ code, client, owner, redirect, challenge, resource, scope, now, expires }| SQLite.transaction!(
			db,
			|tx| {
				tx.execute!({ query: "DELETE FROM rook_oauth_codes WHERE expires<=:now", params: { now: now } })?
				tx.execute!({ query: insert_code, params: { code, client, owner, redirect, challenge, resource, scope, expires } })?
				Ok({})
			},
		).map_err(|_| Unavailable),
		redeem!: |{ code, client, redirect, challenge, resource, now, id, access, access_expires, refresh, expires }| SQLite.transaction!(
			db,
			|tx| {
				tx.execute!({ query: "DELETE FROM rook_oauth_connections WHERE code=:code OR expires<=:now", params: { code, now } })?
				rows : List({ owner : Str, scope : Str })
				rows = SQLite.query(take_code).all!(SQLite.within(tx), { code, client, redirect, challenge, resource, now })?
				match rows {
					[{ owner, scope }] => {
						tx.execute!({ query: insert_connection, params: { id, client, owner, resource, scope, code, access, access_expires, refresh, now, expires } })?
						Ok(Granted(scope))
					}
					_ => Ok(Refused)
				}
			},
		).map_err(|_| Unavailable),
		refresh!: |{ refresh, client, resource, now, access, access_expires, next }| SQLite.transaction!(
			db,
			|tx| {
				tx.execute!({ query: drop_reused, params: { refresh, client } })?
				tx.execute!({ query: "DELETE FROM rook_oauth_replaced WHERE expires<=:now", params: { now: now } })?
				rows : List({ id : Str, scope : Str, access_expires : I64, expires : I64 })
				rows = SQLite.query(replace_tokens).all!(SQLite.within(tx), { refresh, client, resource, now, access, access_expires, next })?
				match rows {
					[row] => {
						tx.execute!({ query: "INSERT INTO rook_oauth_replaced(refresh,connection,expires) VALUES(:refresh,:id,:expires)", params: { refresh, id: row.id, expires: row.expires } })?
						Ok(Granted({ scope: row.scope, access_expires: row.access_expires }))
					}
					_ => Ok(Refused)
				}
			},
		).map_err(|_| Unavailable),
		find!: |{ access, resource, now }| {
			row : [Some({ id : Str, owner : Str, scope : Str }), None]
			row = SQLite.query("SELECT id,owner,scope FROM rook_oauth_connections WHERE access=:access AND resource=:resource AND access_expires>:now AND expires>:now").optional!(SQLite.pool(db), { access, resource, now }) ? |_| Unavailable
			Ok(row)
		},
		list!: |{ owner, now }| {
			rows : List(OAuth.Connection)
			rows = SQLite.query(list_connections).all!(SQLite.pool(db), { owner, now }) ? |_| Unavailable
			Ok(rows)
		},
		revoke!: |which| match which {
			One({ owner, id }) => Sqlite.execute!({ db, query: "DELETE FROM rook_oauth_connections WHERE owner=:owner AND id=:id", params: { owner, id } }).map_err(|_| Unavailable)
			Token({ client, digest }) => Sqlite.execute!({ db, query: "DELETE FROM rook_oauth_connections WHERE client=:client AND (access=:digest OR refresh=:digest)", params: { client, digest } }).map_err(|_| Unavailable)
			All(owner) => SQLite.transaction!(
				db,
				|tx| {
					tx.execute!({ query: "DELETE FROM rook_oauth_codes WHERE owner=:owner", params: { owner: owner } })?
					tx.execute!({ query: "DELETE FROM rook_oauth_connections WHERE owner=:owner", params: { owner: owner } })?
					Ok({})
				},
			).map_err(|_| Unavailable)
		},
	}

	throttle : Sqlite.Db -> Throttle.Storage
	throttle = |db| Throttle.Storage.{
		reserve!: |{ now, slots }| SQLite.transaction!(
			db,
			|tx| {
				tx.execute!({ query: "DELETE FROM rook_throttle WHERE ends<=:now", params: { now } })?
				var $wait = 0.I64
				for item in slots {
					row : { used : I64 }
					row = SQLite.query(usage).one!(SQLite.within(tx), { bucket: item.bucket })?
					if row.used >= item.capacity {
						$wait = $wait.max(item.ends - now)
					}
				}
				if $wait == 0 {
					for item in slots {
						tx.execute!({ query: "INSERT OR IGNORE INTO rook_throttle(digest,failures,ends) VALUES(:slot,0,:ends)", params: { slot: item.slot, ends: item.ends } })?
					}
				}
				Ok($wait)
			},
		).map_err(|_| Unavailable),
		finish!: |slots, outcome| SQLite.transaction!(
			db,
			|tx| {
				for item in slots {
					slot = item.slot
					match outcome {
						Charged => tx.execute!({ query: "UPDATE rook_throttle SET failures=1 WHERE digest=:slot AND failures=0", params: { slot } })?
						Cancelled | Succeeded => {
							if outcome == Succeeded and item.clear_local {
								tx.execute!({ query: clear_local, params: { slot, bucket: item.bucket, ends: item.ends } })?
							}
							tx.execute!({ query: "DELETE FROM rook_throttle WHERE digest=:slot AND failures=0", params: { slot } })?
						}
					}
				}
				Ok({})
			},
		).map_err(|_| Unavailable),
	}
}

find_login =
	\\SELECT expires FROM rook_sessions
	\\WHERE owner=:owner AND digest=:digest AND expires>:now

replace_login = "DELETE FROM rook_sessions WHERE expires<=:now OR (owner=:owner AND digest=:old)"

insert_login = "INSERT INTO rook_sessions(owner,digest,expires) VALUES (:owner,:digest,:expires)"

list_logins =
	\\SELECT digest,expires FROM rook_sessions
	\\WHERE owner=:owner AND expires>:now ORDER BY expires DESC,digest

revoke_logins = "DELETE FROM rook_sessions WHERE owner=:owner"

drop_stale_clients =
	\\DELETE FROM rook_oauth_clients WHERE created<=:stale
	\\ AND NOT EXISTS (SELECT 1 FROM rook_oauth_codes c WHERE c.client=rook_oauth_clients.id)
	\\ AND NOT EXISTS (SELECT 1 FROM rook_oauth_connections c WHERE c.client=rook_oauth_clients.id)

make_room =
	\\DELETE FROM rook_oauth_clients WHERE (SELECT COUNT(*) FROM rook_oauth_clients)>=:capacity
	\\ AND id=(SELECT k.id FROM rook_oauth_clients k
	\\  WHERE NOT EXISTS (SELECT 1 FROM rook_oauth_codes c WHERE c.client=k.id)
	\\   AND NOT EXISTS (SELECT 1 FROM rook_oauth_connections c WHERE c.client=k.id)
	\\  ORDER BY k.created,k.id LIMIT 1)

insert_client =
	\\INSERT INTO rook_oauth_clients(id,name,redirects,created)
	\\SELECT :id,:name,:redirects,:now WHERE (SELECT COUNT(*) FROM rook_oauth_clients)<:capacity
	\\RETURNING id

insert_code =
	\\INSERT INTO rook_oauth_codes(digest,client,owner,redirect,challenge,resource,scope,expires)
	\\VALUES(:code,:client,:owner,:redirect,:challenge,:resource,:scope,:expires)

take_code =
	\\DELETE FROM rook_oauth_codes
	\\WHERE digest=:code AND client=:client AND redirect=:redirect AND challenge=:challenge
	\\ AND resource=:resource AND expires>:now RETURNING owner,scope

insert_connection =
	\\INSERT INTO rook_oauth_connections(id,client,owner,resource,scope,code,access,access_expires,refresh,created,expires)
	\\VALUES(:id,:client,:owner,:resource,:scope,:code,:access,:access_expires,:refresh,:now,:expires)

drop_reused =
	\\DELETE FROM rook_oauth_connections WHERE client=:client
	\\ AND id IN (SELECT connection FROM rook_oauth_replaced WHERE refresh=:refresh)

replace_tokens =
	\\UPDATE rook_oauth_connections SET refresh=:next,access=:access,access_expires=min(:access_expires,expires)
	\\WHERE refresh=:refresh AND client=:client AND resource=:resource AND expires>:now
	\\RETURNING id,scope,access_expires,expires

list_connections =
	\\SELECT c.id,COALESCE(k.name,'An agent') AS client,c.scope,c.created,c.expires
	\\FROM rook_oauth_connections c LEFT JOIN rook_oauth_clients k ON k.id=c.client
	\\WHERE c.owner=:owner AND c.expires>:now ORDER BY c.created DESC,c.id LIMIT 1000

# Legacy digests can hold several failures. New suffixes identify one pending (zero) or
# completed (one) attempt each.
usage = "SELECT COALESCE(SUM(max(failures,1)),0) AS used FROM rook_throttle WHERE substr(digest,1,64)=:bucket"

clear_local = "DELETE FROM rook_throttle WHERE substr(digest,1,64)=:bucket AND failures>0 AND ends=:ends AND EXISTS (SELECT 1 FROM rook_throttle WHERE digest=:slot AND failures=0)"

expect SqliteAuth.schema.len() == 3 and SqliteAuth.throttle_schema.len() == 1
