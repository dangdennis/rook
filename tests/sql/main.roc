app [Context, program] {
	host: "../../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-6969628/8ebn7wDj6rXGL2K5JKSVKrzzy1h5VNMAj94YECNjKfHu.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
	sql: "../../libraries/rook-sql/main.roc",
}

import pf.Env
import pf.Path
import pf.Sqlite
import pf.UnixTime
import host.Serve
import rook.App
import rook.Res
import rook.Route
import rook.Testing
import sql.Checked
import sql.Migrate
import sql.SQLite

migrations = [
	{
		version: 1.I64,
		statements: [
			"CREATE TABLE shelves(id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE)",
			"CREATE TABLE books(id INTEGER PRIMARY KEY, shelf INTEGER REFERENCES shelves(id), title TEXT NOT NULL, rating REAL, cover BLOB, extra NUMERIC)",
		],
	},
	{ version: 2, statements: ["ALTER TABLE books ADD COLUMN pages INTEGER NOT NULL DEFAULT 0"] },
]

tables = Checked.catalog(migrations)

Tables := [].{
	catalog : {} -> Checked.Catalog
	catalog = |_| tables
}

Db : Checked(Tables)

Book : { id : I64, title : Str, rating : Try(F64, [Null]), cover : Try(Checked.Blob, [Null]) }

Context : Serve.Running({ pool : Sqlite.Db })

program = Serve.test_program({
	web: || App.new([Route.get("/").handle(|_| Ok(Res.no_content()))]),
	init!: || {
		path = "${Path.display(Env.temp_dir!())}/rook-checked-${UnixTime.now!().nanos_since_epoch().to_str()}.sqlite"
		pool = SQLite.open!(path, Wal) ? |_| Exit(1)
		Migrate.apply!(pool, migrations) ? |_| Exit(1)
		db : Db
		db = Checked.on(SQLite.pool(pool))
		seed!(db) ? |_| Exit(1)
		Ok({ pool: pool })
	},
	tests: [
		Testing.test("rows, NULLs and bytes", |client| rows!(checked(client.context().pool))),
		Testing.test("one row, no row and many rows", |client| cardinality!(checked(client.context().pool))),
		Testing.test("a column with no fixed type is read as the field's type", |client| untyped!(checked(client.context().pool))),
		Testing.test("writes in a transaction", |client| writes!(client.context().pool)),
		Testing.test("limits", |client| limits!(checked(client.context().pool))),
	],
})

checked : Sqlite.Db -> Db
checked = |pool| Checked.on(SQLite.pool(pool))

seed! : Db => Try({}, Sqlite.QueryError)
seed! = |db| {
	db.execute!("INSERT INTO shelves(name) VALUES('fiction'), ('empty')", {})?
	unrated : Try(F64, [Null])
	unrated = Err(Null)
	db.execute!("INSERT INTO books(shelf, title, rating, cover, extra) VALUES(1, :title, :rating, :cover, 7)", { title: "Emma", rating: 4.5.F64, cover: Checked.Blob.from_bytes([0, 255]) })?
	db.execute!("INSERT INTO books(title, rating, extra) VALUES(:title, :rating, 'seven')", { title: "Persuasion", rating: unrated })
}

rows! : Db => Try({}, Str)
rows! = |db| {
	books : List(Book)
	books = db.all!("SELECT id, title, rating, cover FROM books WHERE id > :after ORDER BY id", { after: 0.I64 }) ? |e| Str.inspect(e)
	Testing.that(books.map(|book| (book.id, book.title)) == [(1, "Emma"), (2, "Persuasion")], "wrong books")?
	Testing.that(books.map(|book| book.cover.map_ok(|cover| cover.to_bytes())) == [Ok([0, 255]), Err(Null)], "wrong covers")?
	Testing.that(books.map(|book| book.rating.map_ok(|rating| rating > 4.4 and rating < 4.6)) == [Ok(True), Err(Null)], "wrong ratings")?
	joined : List({ title : Str, shelf : Try(Str, [Null]) })
	joined = db.all!("SELECT b.title, s.name AS shelf FROM books b LEFT JOIN shelves s ON s.id = b.shelf ORDER BY b.id", {}) ? |e| Str.inspect(e)
	Testing.that(joined.map(|row| row.shelf) == [Ok("fiction"), Err(Null)], "wrong shelves")
}

cardinality! : Db => Try({}, Str)
cardinality! = |db| {
	total : I64
	total = db.one!("SELECT count(*) FROM books", {}) ? |e| Str.inspect(e)
	Testing.that(total == 2, "wrong count")?
	top : Try(F64, [Null])
	top = db.one!("SELECT max(rating) FROM books WHERE id = :id", { id: 2.I64 }) ? |e| Str.inspect(e)
	Testing.that(top.is_err(), "max of no ratings was not NULL")?
	missing : [Some(Str), None]
	missing = db.optional!("SELECT title FROM books WHERE id = :id", { id: 99.I64 }) ? |e| Str.inspect(e)
	Testing.that(missing == None, "found a missing book")?
	found : [Some(Str), None]
	found = db.optional!("SELECT title FROM books WHERE id = :id", { id: 1.I64 }) ? |e| Str.inspect(e)
	Testing.that(found == Some("Emma"), "lost a book")?
	many : Try(Str, Sqlite.QueryError)
	many = db.one!("SELECT title FROM books", {})
	Testing.that(many == Err(TooManyRowsReturned), "one! accepted two rows")?
	first : Try(Str, Sqlite.QueryError)
	first = db.first!("SELECT title FROM books ORDER BY title DESC LIMIT 1", {})
	Testing.that(first == Ok("Persuasion"), "wrong first row")?
	none : Try(Str, Sqlite.QueryError)
	none = db.first!("SELECT title FROM books WHERE id = 99 LIMIT 1", {})
	Testing.that(none == Err(NoRowsReturned), "first! found a missing book")
}

untyped! : Db => Try({}, Str)
untyped! = |db| {
	number : Try(Try(I64, [Null]), Sqlite.QueryError)
	number = db.one!("SELECT extra FROM books WHERE id = 1", {})
	Testing.that(number == Ok(Ok(7)), "wrong number")?
	word : Try(Try(I64, [Null]), Sqlite.QueryError)
	word = db.one!("SELECT extra FROM books WHERE id = 2", {})
	Testing.that(word.is_err(), "read text as a number")
}

writes! : Sqlite.Db => Try({}, Str)
writes! = |pool| {
	db = checked(pool)
	id : I64
	id = SQLite.transaction!(
		pool,
		|tx| {
			inside : Db
			inside = Checked.on(SQLite.within(tx))
			inside.one!("INSERT INTO shelves(name) VALUES(:name) RETURNING id", { name: "poetry" })
		},
	) ? |e| Str.inspect(e)
	name : Str
	name = db.one!("SELECT name FROM shelves WHERE id = :id", { id: id }) ? |e| Str.inspect(e)
	Testing.that(name == "poetry", "lost the committed shelf")?
	failed = SQLite.transaction!(
		pool,
		|tx| {
			inside : Db
			inside = Checked.on(SQLite.within(tx))
			inside.execute!("DELETE FROM shelves WHERE id = :id", { id: id })?
			inside.execute!("INSERT INTO shelves(name) VALUES(:name)", { name: "fiction" })
		},
	)
	Testing.that(failed.is_err(), "accepted a second fiction shelf")?
	kept : I64
	kept = db.one!("SELECT count(*) FROM shelves WHERE id = :id", { id: id }) ? |e| Str.inspect(e)
	Testing.that(kept == 1, "a failed transaction kept its delete")
}

limits! : Db => Try({}, Str)
limits! = |db| {
	small = db.with_limits({ ..Sqlite.default_query_limits, max_rows: 1 })
	titles : Try(List(Str), Sqlite.QueryError)
	titles = small.all!("SELECT title FROM books", {})
	Testing.that(titles.is_err(), "read more rows than the limit")
}
