app [Context, program] {
	auth: "../../libraries/rook-auth/main.roc",
	authdb: "../../libraries/rook-auth-sqlite/main.roc",
	authpg: "../../libraries/rook-auth-postgres/main.roc",
	host: "../../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-6ad3ee8/DDnuqGxAir2BspuwyXXR3UfomjSmdyjqkXda83RdQTjD.tar.zst",
	roc: "0.1.0",
	rook: "../../libraries/rook/main.roc",
	sql: "../../libraries/rook-sql/main.roc",
}

import pf.Sqlite
import pf.Path
import pf.Env
import pf.UnixTime
import host.Serve
import rook.App
import rook.Route
import rook.Res
import rook.Req
import rook.Testing
import rook.Instant
import rook.Codec
import rook.Session
import rook.KeyRing
import sql.SQLite
import sql.Migrate
import rook.Duration
import auth.Logins
import auth.Throttle
import authdb.SqliteAuth
import authpg.PostgresAuth
import sql.Postgres

Context : Serve.Running({ db : Sqlite.Db, writer : Sqlite.Db })

program = Serve.test_program({
	web: || App.new([Route.get("/").handle(|_| Ok(Res.no_content()))]),
	init!: || {
		path = "${Path.display(Env.temp_dir!())}/rook-store-${UnixTime.now!().nanos_since_epoch().to_str()}.sqlite"
		db = SQLite.open!(path, Wal) ? |_| Exit(1)
		writer = SQLite.open!(path, Wal) ? |_| Exit(1)
		Migrate.apply!(db, [{ version: 1, statements: SqliteAuth.schema }]) ? |_| Exit(1)
		Ok({ db, writer })
	},
	tests: [
		Testing.test("transactions, result cardinality and rollback", |client| queries!(client.context().db)),
		Testing.test("a snapshot keeps its view across a concurrent commit", |client| snapshot!(client.context())),
		Testing.test("SQLite: sessions are scoped to their owner", |client| sessions!(SqliteAuth.logins(client.context().db))),
		Testing.test("SQLite: failed attempts block until success clears them", |client| throttle!(SqliteAuth.throttle(client.context().db))),
		Testing.test("PostgreSQL: sessions are scoped to their owner", |_| postgres!(|db| sessions!(PostgresAuth.logins(db)))),
		Testing.test("PostgreSQL: failed attempts block until success clears them", |_| postgres!(|db| throttle!(PostgresAuth.throttle(db)))),
	],
})

queries! = |db| {
	conn = SQLite.pool(db)
	SQLite.query("CREATE TABLE counts(n INTEGER NOT NULL)").execute!(conn, {}) ? |e| Str.inspect(e)
	insert = SQLite.query("INSERT INTO counts(n) VALUES(:n)")
	SQLite.transaction!(db, |tx| insert.execute!(SQLite.within(tx), { n: 7.I64 })) ? |e| Str.inspect(e)
	failed = SQLite.transaction!(
		db,
		|tx| {
			insert.execute!(SQLite.within(tx), { n: 8.I64 })?
			SQLite.query("INSERT INTO counts VALUES(NULL)").execute!(SQLite.within(tx), {})
		},
	)
	Testing.that(failed.is_err(), "broken write committed")?
	refused : Try({}, [Database(Sqlite.QueryError), Rejected])
	refused = SQLite.transaction_with!(
		db,
		|e| Database(e),
		|tx| {
			insert.execute!(SQLite.within(tx), { n: 9.I64 }) ? |e| Database(e)
			Err(Rejected)
		},
	)
	Testing.that(refused == Err(Rejected), "transaction lost the application error")?
	q = SQLite.query("SELECT n FROM counts ORDER BY n").max_rows(2).timeout_ms(5000).max_bytes(512)
	row : I64
	row = q.one!(conn, {}) ? |e| Str.inspect(e)
	Testing.that(row == 7, "rollback lost data")?
	absent : [Some(I64), None]
	absent = SQLite.query("SELECT n FROM counts WHERE n=0").optional!(conn, {}) ? |e| Str.inspect(e)
	Testing.that(absent == None, "missing row")?
	insert.execute!(conn, { n: 8.I64 }) ? |e| Str.inspect(e)
	duplicate : Try(I64, Sqlite.QueryError)
	duplicate = q.one!(conn, {})
	Testing.that(duplicate == Err(TooManyRowsReturned), "one! accepted duplicates")?
	first : I64
	first = q.first!(conn, {}) ? |e| Str.inspect(e)
	Testing.that(first == 7, "wrong first row")
}

snapshot! = |{ db, writer }| {
	SQLite.query("CREATE TABLE events(id INTEGER PRIMARY KEY)").execute!(SQLite.pool(db), {}) ? |e| Str.inspect(e)
	count = SQLite.query("SELECT count(*) FROM events")
	pair : (I64, I64)
	pair = SQLite.snapshot!(
		db,
		|tx| {
			view = SQLite.within(tx)
			before = count.one!(view, {})?
			SQLite.query("INSERT INTO events DEFAULT VALUES").execute!(SQLite.pool(writer), {})?
			after = count.one!(view, {})?
			Ok((before, after))
		},
	) ? |e| Str.inspect(e)
	latest : I64
	latest = count.one!(SQLite.pool(db), {}) ? |e| Str.inspect(e)
	Testing.that(pair == (0, 0) and latest == 1, "snapshot or committed state was inconsistent")
}

## Runs `check!` on a migrated PostgreSQL when the suite runs under
## `rocky pg` (which sets PGHOST), and fails otherwise unless
## ROOK_STORAGE_SQLITE_ONLY is set, so that a skipped run cannot look green.
postgres! = |check!| {
	if Env.var_str!("PGHOST").is_err() {
		return if Env.var_str!("ROOK_STORAGE_SQLITE_ONLY").is_ok() {
			Ok({})
		} else {
			Err("no PostgreSQL: run under `rocky pg`, or set ROOK_STORAGE_SQLITE_ONLY")
		}
	}
	db = Postgres.open(Duration.seconds(5)) ? |_| "invalid deadline"
	db.migrate!([{ version: 1, statements: PostgresAuth.schema }]) ? |e| Str.inspect(e)
	check!(db)
}

sessions! = |storage| {
	alice = Logins.Store.for_account(storage, "alice") ? |_| "empty owner"
	bob = Logins.Store.for_account(storage, "bob") ? |_| "empty owner"
	cfg = Session.config(KeyRing.single("a test key with more than thirty-two bytes"))
	now = Instant.from_unix_seconds(1000)
	req = Req.get("/").with_time(now)
	start! = storage.start!
	list! = storage.list!
	seed! = |owner, token| start!({ owner, old: "", digest: Codec.sha256_hex(token.to_utf8()), expires: 2000, now: 1000 }).map_err(Str.inspect)
	for (owner, token) in [("alice", "a"), ("alice", "b"), ("bob", "c")] {
		seed!(owner, token)?
	}
	saved = Session.save(Res.text("ok"), Session.load(req, cfg).insert("id", "a"), cfg) ? |e| Str.inspect(e)
	request = req.with_cookie("session", Testing.set_cookie(saved, "session")?)
	login = Logins.active!(alice, cfg, request) ? |e| Str.inspect(e)
	Testing.that(Logins.active!(bob, cfg, request).is_err(), "wrong account authorized")?
	Testing.that(Logins.active!(alice, cfg, req.with_time(Instant.from_unix_seconds(2000)).with_cookie("session", Testing.set_cookie(saved, "session")?)).is_err(), "expired login accepted")?
	listed = Logins.sessions!(alice, login, now) ? |e| Str.inspect(e)
	Testing.that(listed.len() == 2 and listed.keep_if(|r| r.current).len() == 1, "incorrect account list")?
	Logins.revoke!(bob, Codec.sha256_hex("a".to_utf8())) ? |e| Str.inspect(e)
	_ = Logins.end!(bob, cfg, request, Res.no_content()) ? |e| Str.inspect(e)
	Testing.that(Logins.active!(alice, cfg, request).is_ok(), "another account ended this login")?
	Testing.that(Logins.revoke_others!(bob, login).is_err(), "a foreign login could revoke sessions")?
	Logins.revoke_others!(alice, login) ? |e| Str.inspect(e)
	remaining = Logins.sessions!(alice, login, now) ? |e| Str.inspect(e)
	Testing.that(remaining.len() == 1 and remaining.all(|r| r.current), "wrong login revoked")?
	_ = Logins.end!(alice, cfg, request, Res.no_content()) ? |e| Str.inspect(e)
	Testing.that(Logins.active!(alice, cfg, request).is_err(), "signed out login accepted")?
	seed!("alice", "a")?
	Logins.revoke_all!(alice) ? |e| Str.inspect(e)
	Testing.that(Logins.active!(alice, cfg, request).is_err(), "revoked login accepted")?
	left = (list!({ owner: "alice", now: 1000 }) ? |e| Str.inspect(e)).len()
	kept = (list!({ owner: "bob", now: 1000 }) ? |e| Str.inspect(e)).len()
	Testing.that(left == 0 and kept == 1, "cross-account revocation")?
	seed!("alice", "d")?
	start!({ owner: "alice", old: Codec.sha256_hex("d".to_utf8()), digest: Codec.sha256_hex("e".to_utf8()), expires: 4000, now: 2000 }) ? |e| Str.inspect(e)
	rotated = list!({ owner: "alice", now: 2000 }) ? |e| Str.inspect(e)
	swept = (list!({ owner: "bob", now: 1000 }) ? |e| Str.inspect(e)).len()
	Testing.that(rotated.map(|r| r.digest) == [Codec.sha256_hex("e".to_utf8())] and swept == 0, "starting a login kept the old id or expired rows")
}

throttle! = |storage| {
	window = Duration.minutes(15)
	everyone = Throttle.global({ max_failures: 3, window })
	alice = Throttle.Limits.new(Throttle.per_account("alice", { max_failures: 2, window }), [everyone])
	bob = Throttle.Limits.new(Throttle.per_account("bob", { max_failures: 2, window }), [everyone])
	now = Instant.from_unix_seconds(1_000)
	begin! = |limits, at| Throttle.begin!(storage, limits, at).map_err(Str.inspect)
	fail! = |limits| match begin!(limits, now)? {
		Allowed(attempt) => Throttle.finish!(storage, attempt, Charged).map_err(Str.inspect)
		Blocked(_) => Err("blocked too early")
	}
	# Admit two checks without completing either. A third must wait.
	reserve! = || match begin!(alice, now)? {
		Allowed(attempt) => Ok(attempt)
		Blocked(_) => Err("unexpected admission refusal")
	}
	first = reserve!()?
	second = reserve!()?
	blocked! = || match begin!(alice, now)? {
		Blocked(_) => Ok({})
		Allowed(_) => Err("pending checks did not reserve capacity")
	}
	blocked!()?
	Throttle.finish!(storage, first, Succeeded) ? |e| Str.inspect(e)
	third = reserve!()?
	blocked!()?
	Throttle.finish!(storage, second, Cancelled) ? |e| Str.inspect(e)
	Throttle.finish!(storage, third, Cancelled) ? |e| Str.inspect(e)
	fail!(alice)?
	# Replaying an old completion must leave subsequent failures intact.
	Throttle.finish!(storage, first, Succeeded) ? |e| Str.inspect(e)
	fail!(alice)?
	waited = match begin!(alice, now)? {
		Blocked(wait) => wait.to_seconds_rounded_up() == 800
		Allowed(_) => False
	}
	Testing.that(waited, "two failures did not block the account until its window ends")?
	match begin!(bob, now)? {
		Allowed(attempt) => Throttle.finish!(storage, attempt, Succeeded) ? |e| Str.inspect(e)
		Blocked(_) => return Err("another account was blocked")
	}
	fail!(bob)?
	global = match begin!(bob, now)? {
		Blocked(_) => True
		Allowed(_) => False
	}
	Testing.that(global, "a success cleared the global count")?
	later = match begin!(alice, Instant.from_unix_seconds(1_800))? {
		Allowed(_) => True
		Blocked(_) => False
	}
	Testing.that(later, "counts outlived their window")
}
