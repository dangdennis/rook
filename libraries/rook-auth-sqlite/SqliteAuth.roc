import pf.Sqlite
import auth.Auth
import auth.Logins
import auth.Throttle
import sql.SQLite

## rook-auth's storage in SQLite, in the tables `rook_sessions` and `rook_throttle`.
## Add `schema` to your migrations as one version.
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

# Legacy digests can hold several failures. New suffixes identify one pending (zero) or
# completed (one) attempt each.
usage = "SELECT COALESCE(SUM(max(failures,1)),0) AS used FROM rook_throttle WHERE substr(digest,1,64)=:bucket"

clear_local = "DELETE FROM rook_throttle WHERE substr(digest,1,64)=:bucket AND failures>0 AND ends=:ends AND EXISTS (SELECT 1 FROM rook_throttle WHERE digest=:slot AND failures=0)"

expect SqliteAuth.schema.len() == 3 and SqliteAuth.throttle_schema.len() == 1
