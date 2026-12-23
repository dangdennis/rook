import pf.Sqlite
import SQLite
import rook.Instant

## Short-lived values in SQLite. Add `Cache.schema` to your migrations and call `sweep!`
## now and then, for example from a recurring job.
Cache :: [].{

	schema : List(Str)
	schema = [
		"CREATE TABLE rook_cache (name TEXT PRIMARY KEY, value TEXT NOT NULL, expires INTEGER NOT NULL) WITHOUT ROWID",
		"CREATE INDEX rook_cache_expiry ON rook_cache(expires)",
	]

	## Names hold 1 to 256 bytes and values up to 64 KiB.
	put! : Sqlite.Db, { name : Str, value : Str, expires : Instant } => Try({}, [InvalidInput, Storage])
	put! = |db, { name, value, expires }| {
		bad_name = name.is_empty() or name.count_utf8_bytes() > 256
		if bad_name or value.count_utf8_bytes() > 65_536 {
			return Err(InvalidInput)
		}
		Sqlite.execute!({
			db,
			query: "INSERT INTO rook_cache VALUES(:name,:value,:expires) ON CONFLICT(name) DO UPDATE SET value=excluded.value,expires=excluded.expires",
			params: { name, value, expires: expires.to_unix_millis() },
		}).map_err(|_| Storage)
	}

	## The value, if it has not expired at `now`.
	get! : Sqlite.Db, Str, Instant => Try([Found(Str), Missing], [Storage])
	get! = |db, name, now| {
		hit : [Some(Str), None]
		hit = SQLite.query("SELECT value FROM rook_cache WHERE name=:name AND expires>:now")
			.optional!(SQLite.pool(db), { name, now: now.to_unix_millis() })
			? |_| Storage
		Ok(
			match hit {
				Some(value) => Found(value)
				None => Missing
			},
		)
	}

	delete! : Sqlite.Db, Str => Try({}, [Storage])
	delete! = |db, name|
		Sqlite.execute!({ db, query: "DELETE FROM rook_cache WHERE name=:name", params: { name: name } })
			.map_err(|_| Storage)

	## Delete up to 1000 values that expired by `now`.
	sweep! : Sqlite.Db, Instant => Try({}, [Storage])
	sweep! = |db, now|
		Sqlite.execute!({
			db,
			query: "DELETE FROM rook_cache WHERE name IN (SELECT name FROM rook_cache WHERE expires<=:now ORDER BY expires LIMIT 1000)",
			params: { now: now.to_unix_millis() },
		}).map_err(|_| Storage)
}
