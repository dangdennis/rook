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

	## One statement counts and inserts, so the board never holds more than `all!` reads.
	add! : Sqlite.Db, Dish.New => Try([Added(Dish.Saved), Full], Sqlite.QueryError)
	add! = |db, dish| {
		insert = SQLite.query("INSERT INTO dishes(cook, name, serves) SELECT :cook, :name, :serves WHERE (SELECT count(*) FROM dishes) < 500 RETURNING id, cook, name, serves")
		saved : [Some(Dish.Saved), None]
		saved = insert.optional!(SQLite.pool(db), dish)?
		Ok(
			match saved {
				Some(row) => Added(row)
				None => Full
			},
		)
	}

	## Whether there was such a dish.
	remove! : Sqlite.Db, I64 => Try(Bool, Sqlite.QueryError)
	remove! = |db, id| {
		gone : List({ id : I64 })
		gone = SQLite.query("DELETE FROM dishes WHERE id = :id RETURNING id").all!(SQLite.pool(db), { id: id })?
		Ok(!gone.is_empty())
	}
}
