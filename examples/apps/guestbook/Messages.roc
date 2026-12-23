import pf.Sqlite

Messages :: [].{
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

	add! = |db, item| Sqlite.execute!({ db, query: "INSERT INTO messages(author,message) VALUES(:author,:message)", params: item })

	recent! : Sqlite.Db => Try(List(Entry), Sqlite.QueryError)
	recent! = |db| Sqlite.query_many!({ db, query: "SELECT author,message FROM messages ORDER BY id DESC LIMIT 25", params: {}, limits: Sqlite.default_query_limits })
}

expect Messages.entry(" Ana ", " First visit! ") == Ok({ author: "Ana", message: "First visit!" })
expect Messages.entry("  ", "hi") == Err(Invalid)
