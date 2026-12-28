import Check
import Tool

Sql :: [].{
	run! : Str => Try({}, Str)
	run! = |helper| {
		Tool.call!(".build/checked-sql-tests", [])?
		source = Tool.read!("tests/sql/main.roc")?
		Check.that!("the test app can call a probe", source.contains(entry), "")?
		Check.that!("the test app has a second migration", source.contains(migration), "")?
		Tool.scratch_in!(
			"tests",
			".probe",
			|dir| {
				probe = "${dir}/main.roc"
				check! = |text| {
					Tool.write!(probe, text)?
					result = Tool.run!(helper, ["roc", "check", probe, "--no-cache"], "")?
					Ok((result.ok, squash(result.output)))
				}
				with_probe = |result, query| "${source.replace_each(entry, "\t_ = probe!(db)\n${entry}")}\nprobe! : Db => Try(${result}, Sqlite.QueryError)\nprobe! = |db| db.${query}\n"
				for (result, query) in accepted {
					(ok, output) = check!(with_probe(result, query))?
					Check.that!("${query} compiles", ok, output)?
				}
				for (result, query, diagnostic) in refused {
					(ok, output) = check!(with_probe(result, query))?
					Check.that!("${query} as ${result} does not compile: ${diagnostic}", !ok and output.contains(diagnostic), output)?
				}
				(renamed_ok, renamed) = check!(source.replace_each(migration, "${migration}, \"ALTER TABLE books RENAME COLUMN title TO name\""))?
				Check.that!("a migration that renames a column stops the queries that use it", !renamed_ok and renamed.contains("column `title` does not exist"), renamed)
			},
		)?
		Check.say!("Passed checked queries on SQLite, and ${refused.len().to_str()} queries that do not compile.")
	}
}

entry = "\tsmall = db.with_limits("

migration = "\"ALTER TABLE books ADD COLUMN pages INTEGER NOT NULL DEFAULT 0\""

accepted = [
	("{}", "execute!(\"DELETE FROM books WHERE id = :id\", { id: 1.I64 })"),
	("{}", "execute!(\"UPDATE books SET pages = pages + :more\", { more: 1.I64 })"),
	("List({ title : Str, shelf : Str })", "all!(\"SELECT b.title, s.name AS shelf FROM books b JOIN shelves s ON s.id = b.shelf\", {})"),
	("List({ shelf : Str, books : I64 })", "all!(\"WITH counts AS (SELECT shelf, count(*) AS n FROM books GROUP BY shelf) SELECT s.name AS shelf, coalesce(c.n, 0) AS books FROM shelves s LEFT JOIN counts c ON c.shelf = s.id\", {})"),
	("List({ rating : F64 })", "all!(\"SELECT rating FROM books WHERE rating IS NOT NULL\", {})"),
]

refused = [
	("{}", "execute!(\"DELETE FROM book WHERE id = :id\", { id: 1.I64 })", "table `book` does not exist in the migrations (did you mean `books`?)"),
	("{}", "execute!(\"UPDATE books SET titel = :title\", { title: \"Emma\" })", "column `titel` does not exist in `books` (did you mean `title`?)"),
	("{}", "execute!(\"UPDATE books SET pages = :pages\", { pages: \"ten\" })", "column `pages` is INTEGER, but the value for it is TEXT"),
	("{}", "execute!(\"INSERT INTO books(pages) VALUES(1)\", {})", "column `title` of `books` is NOT NULL and has no default"),
	("{}", "execute!(\"DELETE FROM books WHERE id = :id\", {})", "`:id` is not a field of the parameter record"),
	("{}", "execute!(\"DELETE FROM books\", { id: 1.I64 })", "the parameter record has a field `id`, but the query has no `:id`"),
	("{}", "execute!(\"DELETE FROM books RETURNING id\", {})", "this statement returns rows"),
	("{}", "execute!(\"DELETE FROM books; DELETE FROM shelves\", {})", "write one statement in each query"),
	("{}", "execute!(\"DROP TABLE books\", {})", "the checker reads SELECT, INSERT, UPDATE and DELETE"),
	("List({ title : I64 })", "all!(\"SELECT title FROM books\", {})", "column `title` is TEXT, but its field is I64"),
	("I64", "one!(\"SELECT title FROM books\", {})", "column `title` is TEXT, but the row is I64"),
	("List({ rating : F64 })", "all!(\"SELECT rating FROM books\", {})", "column `rating` can be NULL, so its field must be Try(F64, [Null])"),
	("List({ name : Str })", "all!(\"SELECT s.name FROM books b LEFT JOIN shelves s ON s.id = b.shelf\", {})", "column `name` can be NULL, so its field must be Try(Str, [Null])"),
	("Str", "one!(\"SELECT max(name) FROM shelves\", {})", "column `max(name)` can be NULL, so the row must be Try(Str, [Null])"),
	("List({ id : I64, titel : Str })", "all!(\"SELECT id, title FROM books\", {})", "the row has a field `titel`, but the query returns no column by that name"),
	("List({ id : I64 })", "all!(\"SELECT b.id FROM books b JOIN shelves s ON s.id = shelf WHERE id = 1\", {})", "column `id` is ambiguous: it is in `b`, `s`"),
	("List({ id : I64 })", "all!(\"SELECT id FROM books WHERE title = 1\", {})", "cannot compare `title`, which is TEXT, with 1, which is INTEGER"),
	("List({ id : I64 })", "all!(\"SELECT id FROM books ORDER BY\", {})", "syntax error: the SQL ends too early"),
]

squash : Str -> Str
squash = |text| Str.join_with(text.replace_each("\n", " ").replace_each("\t", " ").split_on(" ").keep_if(|word| !word.is_empty()), " ")
