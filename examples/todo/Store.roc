import pf.Path
import pf.Sqlite

Store :: [].{
	Todo : { id : I64, title : Str, done : Bool }

	open! : Str => Try(Sqlite.Db, [SqliteErr(Str)])
	open! = |path| {
		db = Sqlite.open!(Sqlite.default_config(Path.unix(path))).map_err(sql_err)?
		Sqlite.execute!({
			db,
			query: "CREATE TABLE IF NOT EXISTS todos (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, done INTEGER NOT NULL DEFAULT 0)",
			params: {},
		}).map_err(sql_err)?
		Ok(db)
	}

	all! : Sqlite.Db => Try(List(Todo), [SqliteErr(Str)])
	all! = |db| {
		rows : List(Row)
		rows = Sqlite.query_many!({ db, query: "SELECT id, title, done FROM todos ORDER BY id DESC LIMIT 1000", params: {}, limits: Sqlite.default_query_limits }).map_err(sql_err)?
		Ok(rows.rev().map(from_row))
	}

	find! : Sqlite.Db, I64 => Try(Todo, [NotFound, SqliteErr(Str)])
	find! = |db, id| {
		rows : List(Row)
		rows = Sqlite.query_many!({ db, query: "SELECT id, title, done FROM todos WHERE id = :id", params: { id }, limits: Sqlite.default_query_limits }).map_err(sql_err)?
		match rows.first() {
			Ok(row) => Ok(from_row(row))
			Err(_) => Err(NotFound)
		}
	}

	add! : Sqlite.Db, Str => Try(Todo, [SqliteErr(Str)])
	add! = |db, title| {
		row : Row
		row = Sqlite.query!({ db, query: "INSERT INTO todos (title) VALUES (:title) RETURNING id, title, done", params: { title }, limits: Sqlite.default_query_limits }).map_err(sql_err)?
		Ok(from_row(row))
	}

	update! : Sqlite.Db, I64, { title : Try(Str, [Missing]), done : Try(Bool, [Missing]) } => Try(Todo, [NotFound, SqliteErr(Str)])
	update! = |db, id, changes| {
		current = find!(db, id)?
		title = changes.title ?? current.title
		done = changes.done ?? current.done
		Sqlite.execute!({ db, query: "UPDATE todos SET title = :title, done = :done WHERE id = :id", params: { id, title, done: if (done) 1.I64 else 0 } }).map_err(sql_err)?
		Ok({ id, title, done })
	}

	delete! : Sqlite.Db, I64 => Try({}, [NotFound, SqliteErr(Str)])
	delete! = |db, id| {
		_ = find!(db, id)?
		Sqlite.execute!({ db, query: "DELETE FROM todos WHERE id = :id", params: { id } }).map_err(sql_err)
	}
}

Row : { id : I64, title : Str, done : I64 }

from_row : Row -> Store.Todo
from_row = |row| { id: row.id, title: row.title, done: row.done != 0 }

sql_err : _ -> [SqliteErr(Str)]
sql_err = |err| SqliteErr(Str.inspect(err))
