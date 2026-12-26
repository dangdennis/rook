import pf.Sqlite
import sql.Checked
import "migrations/0001_messages.sql" as schema : Str

Messages :: [].{

	## The compiler checks the queries below against these.
	migrations = [{ version: 1.I64, statements: [schema] }]

	Db : Checked(Tables)

	Entry : { author : Str, message : Str }

	entry : Str, Str -> Try(Entry, [Invalid])
	entry = |name, text| {
		author = name.trim()
		message = text.trim()
		if author.is_empty() or author.count_utf8_bytes() > 60 or message.is_empty() or message.count_utf8_bytes() > 400 {
			Err(Invalid)
		} else {
			Ok({ author, message })
		}
	}

	add! : Db, Entry => Try({}, Sqlite.QueryError)
	add! = |db, { author, message }| db.execute!("INSERT INTO messages(author,message) VALUES(:author,:message)", { author, message })

	recent! : Db => Try(List(Entry), Sqlite.QueryError)
	recent! = |db| db.all!("SELECT author,message FROM messages ORDER BY id DESC LIMIT 25", {})
}

tables = Checked.catalog(Messages.migrations)

Tables := [].{
	catalog : {} -> Checked.Catalog
	catalog = |_| tables
}

expect Messages.entry(" Ana ", " First visit! ") == Ok({ author: "Ana", message: "First visit!" })
expect Messages.entry("  ", "hi") == Err(Invalid)
