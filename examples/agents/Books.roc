import pf.Sqlite
import sql.SQLite

## Each account's reading list. Every query names the owner.
Books :: [].{

	Book : { id : I64, title : Str, finished : Bool }

	schema : List(Str)
	schema = [
		"CREATE TABLE books(id INTEGER PRIMARY KEY, owner TEXT NOT NULL, title TEXT NOT NULL, finished INTEGER NOT NULL DEFAULT 0)",
		"CREATE INDEX books_by_owner ON books(owner,id)",
	]

	list! : Sqlite.Db, Str => Try(List(Book), [Unavailable, ..others])
	list! = |db, owner| {
		rows : List(Row)
		rows = SQLite.query("SELECT id,title,finished FROM books WHERE owner=:owner ORDER BY id LIMIT 500").all!(SQLite.pool(db), { owner: owner }) ? |_| Unavailable
		Ok(rows.map(from_row))
	}

	add! : Sqlite.Db, Str, Str => Try(Book, [Unavailable, ..others])
	add! = |db, owner, title| {
		row : Row
		row = SQLite.query("INSERT INTO books(owner,title) VALUES(:owner,:title) RETURNING id,title,finished").one!(SQLite.pool(db), { owner, title }) ? |_| Unavailable
		Ok(from_row(row))
	}

	finish! : Sqlite.Db, Str, I64 => Try(Book, [NotFound, Unavailable, ..others])
	finish! = |db, owner, id| {
		found : [Some(Row), None]
		found = SQLite.query("UPDATE books SET finished=1 WHERE owner=:owner AND id=:id RETURNING id,title,finished").optional!(SQLite.pool(db), { owner, id }) ? |_| Unavailable
		match found {
			Some(row) => Ok(from_row(row))
			None => Err(NotFound)
		}
	}

	remove! : Sqlite.Db, Str, I64 => Try({}, [Unavailable, ..others])
	remove! = |db, owner, id| Sqlite.execute!({ db, query: "DELETE FROM books WHERE owner=:owner AND id=:id", params: { owner, id } }).map_err(|_| Unavailable)
}

Row : { id : I64, title : Str, finished : I64 }

from_row : Row -> Books.Book
from_row = |row| { id: row.id, title: row.title, finished: row.finished != 0 }
