app [Context, program] {
	auth: "../../libraries/rook-auth/main.roc",
	authdb: "../../libraries/rook-auth-sqlite/main.roc",
	authpg: "../../libraries/rook-auth-postgres/main.roc",
	host: "../../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-8f3ba9a/2QhQNqXrK8wxEEnxsGZ4aeu8xvYHjy7nh3hKm6K61z5P.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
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
import auth.OAuth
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
		Migrate.apply!(db, [{ version: 1, statements: SqliteAuth.schema }, { version: 2, statements: SqliteAuth.oauth_schema }, { version: 3, statements: SqliteAuth.oauth_index }]) ? |_| Exit(1)
		Ok({ db, writer })
	},
	tests: [
		Testing.test("transactions, result cardinality and rollback", |client| queries!(client.context().db)),
		Testing.test("a snapshot keeps its view across a concurrent commit", |client| snapshot!(client.context())),
		Testing.test("SQLite: sessions are scoped to their owner", |client| sessions!(SqliteAuth.logins(client.context().db))),
		Testing.test("SQLite: failed attempts block until success clears them", |client| throttle!(SqliteAuth.throttle(client.context().db))),
		Testing.test("SQLite: a code or a refresh token works once, for one agent, and reuse ends the connection", |client| oauth!(SqliteAuth.oauth(client.context().db))),
		Testing.test("PostgreSQL: sessions are scoped to their owner", |_| postgres!(|db| sessions!(PostgresAuth.logins(db)))),
		Testing.test("PostgreSQL: failed attempts block until success clears them", |_| postgres!(|db| throttle!(PostgresAuth.throttle(db)))),
		Testing.test("PostgreSQL: a code or a refresh token works once, for one agent, and reuse ends the connection", |_| postgres!(|db| oauth!(PostgresAuth.oauth(db)))),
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
## `zig build repo -- pg` (which sets PGHOST), and fails otherwise unless
## ROOK_STORAGE_SQLITE_ONLY is set, so that a skipped run cannot look green.
postgres! = |check!| {
	if Env.var_str!("PGHOST").is_err() {
		return if Env.var_str!("ROOK_STORAGE_SQLITE_ONLY").is_ok() {
			Ok({})
		} else {
			Err("no PostgreSQL: run under `zig build repo -- pg`, or set ROOK_STORAGE_SQLITE_ONLY")
		}
	}
	db = Postgres.open(Duration.seconds(5)) ? |_| "invalid deadline"
	db.migrate!([{ version: 1, statements: PostgresAuth.schema }, { version: 2, statements: PostgresAuth.oauth_schema }, { version: 3, statements: PostgresAuth.oauth_index }]) ? |e| Str.inspect(e)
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

oauth! : OAuth.Storage => Try({}, Str)
oauth! = |storage| {
	add_client! = storage.add_client!
	client! = storage.client!
	add_code! = storage.add_code!
	redeem! = storage.redeem!
	refresh! = storage.refresh!
	find! = storage.find!
	list! = storage.list!
	revoke! = storage.revoke!
	down = |_| "the storage is unavailable"

	register! = |id, now, capacity| add_client!({ client: { id, name: "Agent ${id}", redirects: ["https://agent.example/cb", "http://127.0.0.1:1/cb"] }, now, stale: now - 100, capacity }).map_err(down)
	Testing.that(register!("one", 1_000, 2)? == Added and register!("two", 1_000, 2)? == Added, "an agent was not added")?
	Testing.that(register!("three", 1_050, 2)? == Added and (client!("one") ? down) == None and (client!("two") ? down) != None, "a full app did not replace its oldest unused agent")?
	Testing.that(register!("one", 1_060, 2)? == Added and (client!("two") ? down) == None and (client!("three") ? down) != None, "a full app did not replace its oldest unused agent again")?
	Testing.that(register!("two", 1_060, 3)? == Added, "an agent was not added below the capacity")?
	found = client!("one") ? down
	Testing.that(found == Some({ id: "one", name: "Agent one", redirects: ["https://agent.example/cb", "http://127.0.0.1:1/cb"] }), "the agent changed: ${Str.inspect(found)}")?
	Testing.that((client!("four") ? down) == None, "an unknown agent was found")?

	code! = |code, owner| add_code!({ code, client: "one", owner, redirect: "https://agent.example/cb", challenge: "ch", resource: "https://app/mcp", scope: "books:read", now: 1_000, expires: 1_060 }).map_err(down)
	good = |code| { code, client: "one", redirect: "https://agent.example/cb", challenge: "ch", resource: "https://app/mcp", now: 1_010, id: "id-${code}", access: "access-${code}", access_expires: 1_500, refresh: "refresh-${code}", expires: 2_000 }
	code!("c1", "alice")?
	for (what, wrong) in [
		("another agent", { ..good("c1"), client: "two" }),
		("another address", { ..good("c1"), redirect: "http://127.0.0.1:1/cb" }),
		("a wrong verifier", { ..good("c1"), challenge: "other" }),
		("another endpoint", { ..good("c1"), resource: "https://app/other" }),
		("a late agent", { ..good("c1"), now: 1_060 }),
	] {
		Testing.that((redeem!(wrong) ? down) == Refused, "a code worked for ${what}")?
	}
	Testing.that((redeem!(good("c1")) ? down) == Granted("books:read"), "the right code was refused")?

	owner_of! = |access, now| match find!({ access, resource: "https://app/mcp", now }) ? down {
		Some(row) => Ok(row.owner)
		None => Ok("")
	}
	Testing.that(owner_of!("access-c1", 1_499)? == "alice" and owner_of!("access-c1", 1_500)? == "", "an access token's life is wrong")?
	Testing.that((find!({ access: "access-c1", resource: "https://app/other", now: 1_100 }) ? down) == None, "a token worked at another endpoint")?

	turn! = |refresh, client, next, now| refresh!({ refresh, client, resource: "https://app/mcp", now, access: "access-${next}", access_expires: now + 490, next: "refresh-${next}" }).map_err(down)
	Testing.that(turn!("refresh-c1", "two", "x", 1_600)? == Refused, "another agent used a refresh token")?
	Testing.that(turn!("refresh-c1", "one", "r2", 1_600)? == Granted({ scope: "books:read", access_expires: 2_000 }), "an access token outlives its connection, or the refresh failed")?
	Testing.that(owner_of!("access-c1", 1_400)? == "" and owner_of!("access-r2", 1_700)? == "alice", "the refresh did not replace the access token")?
	Testing.that(turn!("refresh-c1", "one", "r3", 1_700)? == Refused and owner_of!("access-r2", 1_700)? == "", "a reused refresh token left its connection alive")?
	Testing.that(turn!("refresh-r2", "one", "r4", 1_700)? == Refused, "an ended connection was refreshed")?

	code!("c2", "alice")?
	_ = redeem!(good("c2")) ? down
	Testing.that((redeem!({ ..good("c2"), id: "again", access: "again", refresh: "again" }) ? down) == Refused and owner_of!("access-c2", 1_100)? == "", "a reused code left its connection alive")?

	for (code, owner) in [("c3", "alice"), ("c4", "alice"), ("c5", "bob")] {
		code!(code, owner)?
		_ = redeem!(good(code)) ? down
	}
	ids! = |owner, now| list!({ owner, now }).map_ok(|rows| rows.map(|row| "${row.id} ${row.client}")).map_err(down)
	Testing.equal(ids!("alice", 1_100)?, ["id-c3 Agent one", "id-c4 Agent one"])?
	Testing.equal(ids!("alice", 2_000)?, [])?
	revoke!(One({ owner: "alice", id: "id-c5" })) ? down
	revoke!(Token({ client: "two", digest: "access-c5" })) ? down
	Testing.that(owner_of!("access-c5", 1_100)? == "bob", "someone else ended a connection")?
	revoke!(Token({ client: "one", digest: "refresh-c3" })) ? down
	Testing.equal(ids!("alice", 1_100)?, ["id-c4 Agent one"])?
	code!("c6", "alice")?
	revoke!(All("alice")) ? down
	Testing.equal(ids!("alice", 1_100)?, [])?
	Testing.that((redeem!(good("c6")) ? down) == Refused, "a code outlived the end of all connections")?
	Testing.that(owner_of!("access-c5", 1_100)? == "bob", "ending one account's connections reached another")?

	Testing.that(register!("four", 1_165, 2)? == Added, "a stale agent kept its place")?
	Testing.that((client!("one") ? down) != None and (client!("two") ? down) == None, "the wrong agent was cleared")?
	Testing.that(register!("six", 1_165, 1)? == Full and (client!("one") ? down) != None, "an agent in use lost its place")?
	code!("c7", "alice")?
	Testing.that(register!("five", 2_100, 1)? == Added and (client!("one") ? down) == None, "an expired code or connection kept its agent's place")
}
