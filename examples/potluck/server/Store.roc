import pf.Sqlite
import shared.Dish
import sql.Migrate
import sql.SQLite

Store :: [].{

	open! = |file| {
		db = SQLite.open!(file, Wal) ? |_| CannotOpen
		Migrate.apply!(
			db,
			[
				{ version: 1, statements: ["CREATE TABLE dishes(id INTEGER PRIMARY KEY AUTOINCREMENT, cook TEXT NOT NULL, name TEXT NOT NULL, serves INTEGER NOT NULL)"] },
			],
		) ? |_| CannotOpen
		Ok(db)
	}

	all! : Sqlite.Db => Try(List(Dish.Saved), Sqlite.QueryError)
	all! = |db| SQLite.query("SELECT id, cook, name, serves FROM dishes ORDER BY id LIMIT 500").max_rows(500).all!(SQLite.pool(db), {})

	add! : Sqlite.Db, Dish.New => Try(Dish.Saved, Sqlite.QueryError)
	add! = |db, dish| SQLite.query("INSERT INTO dishes(cook, name, serves) VALUES (:cook, :name, :serves) RETURNING id, cook, name, serves").one!(SQLite.pool(db), dish)

	## Whether there was such a dish.
	remove! : Sqlite.Db, I64 => Try(Bool, Sqlite.QueryError)
	remove! = |db, id| {
		gone : List({ id : I64 })
		gone = SQLite.query("DELETE FROM dishes WHERE id = :id RETURNING id").all!(SQLite.pool(db), { id: id })?
		Ok(!gone.is_empty())
	}
}
