import Check
import Parse
import Relation
import Row

## The tables that a list of migrations leaves, which queries are checked against.
Catalog :: { tables : List(Relation.Table), problem : Str }.{

	## Read the migrations in order. When one cannot be read, every query checked against
	## the catalog fails with the reason.
	from_migrations : List({ version : I64, statements : List(Str) }) -> Catalog
	from_migrations = |migrations| {
		var $schema = { tables: [schema_table("sqlite_schema"), schema_table("sqlite_master")], views: [] }
		for { version, statements } in migrations {
			for sql in statements {
				match change($schema, sql) {
					Ok(schema) => {
						$schema = schema
					}
					Err(problem) => {
						return Catalog.{ tables: $schema.tables, problem: "migration ${version.to_str()} cannot be read: ${problem}" }
					}
				}
			}
		}
		broken = $schema.views.find_first(|view| !view.problem.is_empty())
		Catalog.{ tables: $schema.tables, problem: broken.map_ok(|view| view.problem) ?? "" }
	}

	check : Catalog, Str, Row.Shape, Row.Shape -> Try({}, Str)
	check = |catalog, sql, params, row| if catalog.problem.is_empty() {
		Check.query(catalog.tables, sql, params, row)
	} else {
		Err(catalog.problem)
	}
}

schema_table : Str -> Relation.Table
schema_table = |name| {
	text = |column| Relation.column(column, { type: Text, nullable: True })
	columns = [text("type"), text("name"), text("tbl_name"), Relation.column("rootpage", { type: Integer, nullable: True }), text("sql")]
	{ name, columns, rowid: Rowid("rowid"), view: False, uniques: [] }
}

Tables : List(Relation.Table)

## A view's CREATE VIEW, to read again when a table changes. `renamed` means that a later
## migration renamed something it names. SQLite rewrites such a view, the checker doesn't.
View : { name : Str, sql : Parse, start : U64, renamed : Bool, problem : Str }

Schema : { tables : Tables, views : List(View) }

## The schema after one statement. Statements that change no table are left alone, and so
## is most of what SQLite itself refuses when the migration runs.
change : Schema, Str -> Try(Schema, Str)
change = |schema, sql| {
	p = Parse.of(sql)?
	tables = schema.tables
	if p.key(0) == "create" {
		start = if (p.key(1) == "temp" or p.key(1) == "temporary") 2 else 1
		match p.key(start) {
			"table" => Ok(read_views({ ..schema, tables: create_table(tables, p, start + 1)? }))
			"view" => create_view(schema, p, start + 1)
			"virtual" => Ok(read_views({ ..schema, tables: create_virtual(tables, p, start + 2)? }))
			"unique" => Ok({ ..schema, tables: create_unique(tables, p, start + 2)? })
			_ => Ok(schema)
		}
	} else if p.key(0) == "drop" and ["table", "view", "index"].contains(p.key(1)) {
		at = if (p.next_is(2, ["if", "exists"])) 4 else 2
		(name, _) = p.table(at)?
		if p.key(1) == "index" {
			Ok({ ..schema, tables: tables.map(|t| { ..t, uniques: t.uniques.drop_if(|u| Relation.same(u.name, name)) }) })
		} else {
			kept = tables.drop_if(|t| Relation.same(t.name, name))
			Ok(read_views({ tables: kept, views: schema.views.drop_if(|view| Relation.same(view.name, name)) }))
		}
	} else if p.next_is(0, ["alter", "table"]) {
		altered = alter(tables, p)?
		Ok(read_views({ tables: altered, views: rename_in_views(schema.views, p)? }))
	} else {
		Ok(schema)
	}
}

## Work out every view's columns again. A view can read one that comes later in the list,
## when a migration dropped that one and made it again, so this goes round until no more
## views can be read. The others keep the reason.
read_views : Schema -> Schema
read_views = |schema| {
	var $tables = schema.tables.drop_if(|t| t.view)
	var $waiting = schema.views
	var $read = []
	var $more = !schema.views.is_empty()
	while $more {
		var $left = []
		for view in $waiting {
			match view_table($tables, view) {
				Ok(table) => {
					$tables = $tables.append(table)
					$read = $read.append({ ..view, problem: "" })
				}
				Err(problem) => {
					$left = $left.append({ ..view, problem })
				}
			}
		}
		$more = !$left.is_empty() and $left.len() < $waiting.len()
		$waiting = $left
	}
	{ tables: $tables, views: $read.concat($waiting) }
}

## Mark the views that name what an ALTER TABLE renames, reached through its table.
rename_in_views : List(View), Parse -> Try(List(View), Str)
rename_in_views = |views, p| {
	(table, at) = p.table(2)?
	if p.key(at) != "rename" {
		return Ok(views)
	}
	old = if p.key(at + 1) == "to" {
		table
	} else {
		(column, _) = p.name(if (p.key(at + 1) == "column") at + 2 else at + 1)?
		column
	}
	marked = views.fold(
		{ reached: [table], views: [] },
		|found, view| if found.reached.any(|name| mentions(view, name)) {
			{ reached: found.reached.append(view.name), views: found.views.append({ ..view, renamed: view.renamed or mentions(view, old) }) }
		} else {
			{ ..found, views: found.views.append(view) }
		},
	)
	Ok(marked.views)
}

mentions : View, Str -> Bool
mentions = |view, name| {
	var $at = view.start
	while view.sql.token($at).kind != End {
		match view.sql.name($at) {
			Ok((found, _)) => {
				if Relation.same(found, name) {
					return True
				}
			}
			Err(_) => {}
		}
		$at = $at + 1
	}
	False
}

## The name after an optional IF NOT EXISTS.
new_name : Parse, U64 -> Parse.Step(Str)
new_name = |p, at| p.table(if (p.next_is(at, ["if", "not", "exists"])) at + 3 else at)

## Add a table, unless IF NOT EXISTS found one.
add : Tables, Relation.Table -> Tables
add = |tables, table| if (Relation.named(tables, table.name).is_ok()) tables else tables.append(table)

create_table : Tables, Parse, U64 -> Try(Tables, Str)
create_table = |tables, p, at| {
	(name, start) = new_name(p, at)?
	if p.key(start) == "as" {
		(select, _) = p.select(start + 1)?
		columns = Check.view(tables, select)?
		loose = columns.map(|c| { ..c, value: { ..c.value, nullable: True } })
		return Ok(add(tables, { name, columns: loose, rowid: Rowid("rowid"), view: False, uniques: [] }))
	}
	var $at = p.expect_keys(start, ["("])?
	var $columns = []
	var $keys = []
	var $uniques = []
	var $open = True
	while $open {
		first = if (p.key($at) == "constraint") $at + 2 else $at
		if p.next_is(first, ["primary", "key"]) {
			(names, _) = key_names(p, first + 2)?
			$keys = names
		} else if p.key(first) == "unique" {
			(names, _) = key_names(p, first + 1)?
			$uniques = $uniques.append({ name: "", columns: names })
		} else if p.key(first) != "check" and p.key(first) != "foreign" {
			found = column_definition(p, $at)?
			$columns = $columns.append({ column: found.column, integer: found.integer })
			if found.primary {
				$keys = [found.column.name]
			}
			if found.unique {
				$uniques = $uniques.append({ name: "", columns: [found.column.name] })
			}
		}
		end = item_end(p, $at)?
		$open = p.key(end) == ","
		$at = end + 1
	}
	options = trailing(p, $at)
	rowid = !options.contains("without")
	fixed = !rowid or options.contains("strict")
	key = $keys
	columns = $columns.map(
		|{ column, integer }| {
			in_key = key.any(|k| Relation.same(k, column.name))
			if in_key and rowid and integer and key.len() == 1 {
				# The rowid itself: SQLite fills it in for a NULL or a missing value.
				{ ..column, value: { type: Integer, nullable: False }, not_null: False, required: False }
			} else if in_key and fixed {
				{ ..column, value: { ..column.value, nullable: False }, not_null: True, required: column.required or !column.not_null }
			} else {
				column
			}
		},
	)
	uniques = if (key.is_empty()) $uniques else $uniques.append({ name: "", columns: key })
	alias = columns.find_first(|c| c.value.type == Integer and !c.value.nullable and !c.not_null and key.any(|k| Relation.same(k, c.name)))
	table_rowid = if (!rowid) NoRowid else Rowid(alias.map_ok(|c| c.name) ?? "rowid")
	Ok(add(tables, { name, columns, rowid: table_rowid, view: False, uniques }))
}

## The words after a table's columns.
trailing : Parse, U64 -> List(Str)
trailing = |p, start| {
	var $words = []
	var $at = start
	while p.token($at).kind != End {
		$words = $words.append(p.key($at))
		$at = $at + 1
	}
	$words
}

## `(a, b DESC, ...)`, or no names when one of them is an expression.
key_names : Parse, U64 -> Parse.Step(List(Str))
key_names = |p, at| {
	start = p.expect_keys(at, ["("])?
	(names, after) = p.separated(
		start,
		|inner, i| {
			(name, next) = match inner.name(i) {
				Ok(found) => found
				Err(_) => ("", i)
			}
			end = item_end(inner, i)?
			plain = end == next or ["asc", "desc", "collate"].contains(inner.key(next))
			Ok((if (plain) name else "", end))
		},
	)?
	Ok((if (names.contains("")) [] else names, after))
}

## The `,` or `)` that ends an item of a list in parentheses.
item_end : Parse, U64 -> Try(U64, Str)
item_end = |p, start| {
	var $at = start
	var $depth = 0.U64
	while $depth > 0 or (p.key($at) != "," and p.key($at) != ")") {
		if p.token($at).kind == End {
			return Err(p.unexpected($at))
		}
		if p.key($at) == "(" {
			$depth = $depth + 1
		} else if p.key($at) == ")" {
			$depth = $depth - 1
		}
		$at = $at + 1
	}
	Ok($at)
}

## `integer` is whether the declared type is exactly INTEGER, as the rowid's column needs.
Definition : { column : Relation.Column, integer : Bool, primary : Bool, unique : Bool }

column_definition : Parse, U64 -> Try(Definition, Str)
column_definition = |p, start| {
	(name, after) = p.name(start)?
	(words, constraints) = p.type_words(after)?
	var $at = constraints
	var $depth = 0.U64
	var $not_null = False
	var $default = False
	var $generated = False
	var $primary = False
	var $unique = False
	while p.token($at).kind != End and ($depth > 0 or (p.key($at) != "," and p.key($at) != ")")) {
		key = p.key($at)
		if key == "(" {
			$depth = $depth + 1
		} else if key == ")" {
			$depth = $depth - 1
		} else if $depth == 0 {
			if p.next_is($at, ["not", "null"]) {
				$not_null = True
			} else if p.next_is($at, ["primary", "key"]) {
				$primary = True
			} else if key == "unique" {
				$unique = True
			} else if key == "as" {
				$generated = True
			} else if key == "default" and $at > start and p.key($at - 1) != "set" {
				$default = True
			}
		}
		$at = $at + 1
	}
	column = {
		name,
		value: { type: Relation.declared(words), nullable: !$not_null },
		not_null: $not_null,
		required: $not_null and !$default and !$generated,
		generated: $generated,
		hidden: False,
	}
	Ok({ column, integer: Relation.same(words, "INTEGER"), primary: $primary, unique: $unique })
}

create_view : Schema, Parse, U64 -> Try(Schema, Str)
create_view = |schema, p, at| {
	(name, start) = new_name(p, at)?
	if Relation.named(schema.tables, name).is_ok() or schema.views.any(|view| Relation.same(view.name, name)) {
		return Ok(schema)
	}
	view = { name, sql: p, start, renamed: False, problem: "" }
	table = view_table(schema.tables, view)?
	Ok({ tables: schema.tables.append(table), views: schema.views.append(view) })
}

view_table : Tables, View -> Try(Relation.Table, Str)
view_table = |tables, { name, sql, start, renamed, .. }| {
	if renamed {
		return Err("the view `${name}` uses a name that a later migration changes; add a migration that drops the view and creates it again")
	}
	(names, end) = if (sql.key(start) == "(") sql.names(start)? else ([], start)
	(select, last) = sql.select(sql.expect_keys(end, ["as"])?)?
	sql.finish(last)?
	found = Check.view(tables, select) ? |problem| "in the view `${name}`, ${problem}"
	columns = if names.is_empty() {
		found
	} else if names.len() == found.len() {
		found.map2(names, |c, chosen| { ..c, name: chosen })
	} else {
		return Err("the view `${name}` names ${names.len().to_str()} columns, but its query returns ${found.len().to_str()}")
	}
	Ok({ name, columns, rowid: NoRowid, view: True, uniques: [] })
}

## A virtual table such as FTS5's or R*Tree's, whose arguments name its columns, apart
## from options written `name = value`. Its values can be anything.
create_virtual : Tables, Parse, U64 -> Try(Tables, Str)
create_virtual = |tables, p, at| {
	(name, after) = new_name(p, at)?
	start = p.expect_keys(after, ["using"])?
	(_, arguments_at) = p.name(start)?
	anything = { type: Any, nullable: True }
	arguments = if (p.key(arguments_at) != "(") [] else {
		(found, _) = p.separated(
			arguments_at + 1,
			|inner, i| {
				end = item_end(inner, i)?
				(argument, next) = inner.name(i)?
				Ok((if (inner.key(next) == "=") "" else argument, end))
			},
		)?
		found.drop_if(|argument| argument.is_empty())
	}
	hidden = [name, "rank"].map(|n| { ..Relation.column(n, anything), hidden: True })
	columns = arguments.map(|n| Relation.column(n, anything)).concat(hidden)
	Ok(add(tables, { name, columns, rowid: Rowid("rowid"), view: False, uniques: [] }))
}

create_unique : Tables, Parse, U64 -> Try(Tables, Str)
create_unique = |tables, p, at| {
	(index, after) = new_name(p, at)?
	start = p.expect_keys(after, ["on"])?
	(table, keys) = p.table(start)?
	(columns, end) = key_names(p, keys)?
	partial = p.key(end + 1) == "where"
	if columns.is_empty() or partial {
		return Ok(tables)
	}
	Ok(tables.map(|t| if (Relation.same(t.name, table)) { ..t, uniques: t.uniques.append({ name: index, columns }) } else t))
}

alter : Tables, Parse -> Try(Tables, Str)
alter = |tables, p| {
	(name, at) = p.table(2)?
	_ = Relation.named(tables, name) ? |_| "table `${name}` does not exist"
	on_table = |update| Ok(tables.map(|t| if (Relation.same(t.name, name)) update(t) else t))
	column_at = if (p.key(at + 1) == "column") at + 2 else at + 1
	if p.next_is(at, ["rename", "to"]) {
		(renamed, _) = p.name(at + 2)?
		on_table(|t| { ..t, name: renamed })
	} else if p.key(at) == "rename" {
		(old, after) = p.name(column_at)?
		start = p.expect_keys(after, ["to"])?
		(renamed, _) = p.name(start)?
		rename = |n| if (Relation.same(n, old)) renamed else n
		on_table(
			|t| {
				..t,
				columns: t.columns.map(|c| { ..c, name: rename(c.name) }),
				uniques: t.uniques.map(|u| { ..u, columns: u.columns.map(rename) }),
			},
		)
	} else if p.key(at) == "add" and p.key(at + 1) != "constraint" {
		found = column_definition(p, column_at)?
		on_table(|t| { ..t, columns: t.columns.append(found.column) })
	} else if p.key(at) == "drop" and p.key(at + 1) != "constraint" {
		(dropped, _) = p.name(column_at)?
		on_table(|t| { ..t, columns: t.columns.drop_if(|c| Relation.same(c.name, dropped)) })
	} else {
		Err("the checker doesn't know this ALTER TABLE")
	}
}

test_catalog : Catalog
test_catalog = Catalog.from_migrations([
	{
		version: 1,
		statements: [
			"CREATE TABLE planets (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE, gravity REAL, climate TEXT, moons INTEGER NOT NULL DEFAULT 0)",
			"CREATE TABLE moons (id INTEGER PRIMARY KEY, planet_id INTEGER NOT NULL REFERENCES planets(id) ON DELETE SET NULL, name TEXT NOT NULL, mass REAL NOT NULL, photo BLOB)",
			"CREATE UNIQUE INDEX moons_name ON moons(planet_id, name)",
			"CREATE VIEW moon_counts AS SELECT p.id, count(m.id) AS n FROM planets p LEFT JOIN moons m ON m.planet_id = p.id GROUP BY p.id",
			"CREATE TRIGGER moons_added AFTER INSERT ON moons BEGIN UPDATE planets SET moons = moons + 1; SELECT 1; END",
		],
	},
	{
		version: 2,
		statements: [
			"ALTER TABLE planets RENAME COLUMN climate TO weather",
			"ALTER TABLE planets ADD COLUMN orbit REAL NOT NULL DEFAULT 1.0",
			"CREATE TABLE old (x)",
			"DROP TABLE old",
		],
	},
])

field : Str, Row.Kind -> Row.Field
field = |name, kind| { name, kind, nullable: False }

maybe : Str, Row.Kind -> Row.Field
maybe = |name, kind| { name, kind, nullable: True }

## "ok", or why the query does not compile.
ask : Str, List(Row.Field), List(Row.Field) -> Str
ask = |sql, params, row| match test_catalog.check(sql, Record(params), Record(row)) {
	Ok({}) => "ok"
	Err(problem) => problem
}

write : Str, List(Row.Field) -> Str
write = |sql, params| match test_catalog.check(sql, Record(params), Scalar(field("", NoRows))) {
	Ok({}) => "ok"
	Err(problem) => problem
}

expect test_catalog.problem == ""

# Names
expect ask("SELECT id, name FROM planets WHERE id = :id", [field("id", Integer)], [field("id", Integer), field("name", Text)]) == "ok"
expect ask("SELECT id FROM planet", [], []) == "table `planet` does not exist in the migrations (did you mean `planets`?)"
expect ask("SELECT x FROM old", [], []) == "table `old` does not exist in the migrations"
expect ask("SELECT climate FROM planets", [], []) == "column `climate` does not exist in `planets`"
expect ask("SELECT id, nmae FROM planets", [], []) == "column `nmae` does not exist in `planets` (did you mean `name`?)"
expect ask("SELECT p.id, name FROM planets p JOIN moons m ON m.planet_id = p.id", [], []) == "column `name` is ambiguous: it is in `p`, `m`"
expect ask("SELECT id, id FROM planets", [], []) == "two result columns are named `id`; name one of them with AS"
expect ask("SELECT id FROM planets", [], [field("ident", Integer)]) == "the row has a field `ident`, but the query returns no column by that name; it returns `id`"

# Parameters
expect ask("SELECT id FROM planets WHERE id = :idd", [field("id", Integer)], []) == "`:idd` is not a field of the parameter record (did you mean `id`?)"
expect ask("SELECT id FROM planets", [field("id", Integer)], []) == "the parameter record has a field `id`, but the query has no `:id`"
expect ask("SELECT id FROM planets WHERE id = ?", [], []) == "write a parameter as `:name`, after a field of the parameter record, not `?`"

# Types
expect ask("SELECT id FROM planets WHERE id = :id", [field("id", Text)], []) == "cannot compare `id`, which is INTEGER, with `:id`, which is TEXT"
expect ask("SELECT gravity FROM planets", [], [maybe("gravity", Text)]) == "column `gravity` is REAL, but its field is Str"
expect ask("SELECT count(*) AS n, avg(moons) AS mean FROM planets", [], [field("n", Integer), maybe("mean", Real)]) == "ok"
expect ask("SELECT strftime('%s', 'now') > 5 AS late", [], []) == "cannot compare strftime(), which is TEXT, with 5, which is INTEGER"

# NULL
expect ask("SELECT weather FROM planets", [], [field("weather", Text)]) == "column `weather` can be NULL, so its field must be Try(Str, [Null])"
expect ask("SELECT weather FROM planets WHERE weather IS NOT NULL", [], [field("weather", Text)]) == "ok"
expect ask("SELECT weather FROM planets WHERE weather <> 'dry' AND id > 1", [], [field("weather", Text)]) == "ok"
expect ask("SELECT weather FROM planets WHERE weather <> 'dry' OR id > 1", [], [field("weather", Text)]) != "ok"
expect ask("SELECT weather FROM planets WHERE 'a' NOT BETWEEN name AND weather", [], [field("weather", Text)]) != "ok"
expect ask("SELECT coalesce(weather, 'dry') AS weather FROM planets", [], [field("weather", Text)]) == "ok"
expect ask("SELECT CASE WHEN gravity IS NULL THEN 0.0 ELSE gravity END AS g FROM planets", [], [field("g", Real)]) == "ok"
expect ask("SELECT m.name FROM planets p JOIN moons m ON m.planet_id = p.id", [], [field("name", Text)]) == "ok"
expect ask("SELECT m.name FROM planets p LEFT JOIN moons m ON m.planet_id = p.id", [], [field("name", Text)]) == "column `name` can be NULL, so its field must be Try(Str, [Null])"
expect ask("SELECT max(id) AS top FROM planets", [], [field("top", Integer)]) == "column `top` can be NULL, so its field must be Try(I64, [Null])"
expect ask("SELECT planet_id, max(mass) AS top FROM moons GROUP BY planet_id", [], [field("top", Real)]) == "ok"
expect ask("SELECT (SELECT count(*) FROM moons) AS n, (SELECT id FROM moons) AS one", [], [field("n", Integer), maybe("one", Integer)]) == "ok"
expect ask("SELECT id / 2 AS a, id / moons AS b FROM planets", [], [field("a", Integer), maybe("b", Integer)]) == "ok"

# Larger queries
expect ask("SELECT id, n FROM moon_counts WHERE n > 1", [], [field("id", Integer), field("n", Integer)]) == "ok"
expect ask("WITH RECURSIVE t(i, before) AS (SELECT 1, NULL UNION ALL SELECT i + 1, i FROM t WHERE i < 9) SELECT i, before FROM t", [], [field("i", Integer), maybe("before", Integer)]) == "ok"
expect ask("SELECT id, row_number() OVER (ORDER BY name) AS place FROM planets", [], [field("place", Integer)]) == "ok"
expect ask("SELECT id FROM planets WHERE count(*) > 1", [], []) == "the aggregate count() cannot be used here"
expect ask("SELECT id FROM planets UNION SELECT id, name FROM moons", [], []) == "the SELECTs around UNION, INTERSECT or EXCEPT return different numbers of columns"

# Writes
expect write("INSERT INTO moons (planet_id, name, mass) VALUES (:planet, :name, 1)", [field("planet", Integer), field("name", Text)]) == "ok"
expect write("INSERT INTO moons (planet_id, name) VALUES (:planet, :name)", [field("planet", Integer), field("name", Text)]) == "column `mass` of `moons` is NOT NULL and has no default, but the INSERT leaves it out"
expect write("INSERT INTO planets (name) VALUES (:name)", [maybe("name", Text)]) == "column `name` is NOT NULL, but `:name` can be Err(Null)"
expect write("INSERT INTO planets (name, moons) VALUES ('Mars', 'two')", []) == "column `moons` is INTEGER, but the value for it is TEXT"
expect write("INSERT INTO planets VALUES (1, 'Mars')", []) == "the INSERT gives 2 values for 6 columns of `planets` (`id`, `name`, `gravity`, `weather`, `moons`, `orbit`)"
expect write("INSERT INTO moons (planet_id, name, mass) VALUES (1, 'Io', 2) ON CONFLICT (name, planet_id) DO UPDATE SET mass = excluded.mass", []) == "ok"
expect write("INSERT INTO moons (planet_id, name, mass) VALUES (1, 'Io', 2) ON CONFLICT (name) DO NOTHING", []) == "ON CONFLICT (name) matches no PRIMARY KEY or UNIQUE of `moons`"
expect write("UPDATE planets SET weather = NULL WHERE id = 1", []) == "ok"
expect write("UPDATE planets SET name = NULL WHERE id = 1", []) == "column `name` is NOT NULL"
expect write("UPDATE moon_counts SET n = 1", []) == "`moon_counts` is a view, which cannot be written to"
expect write("DELETE FROM moons WHERE id = 1 RETURNING id", []) == "this statement returns rows; read them with all!, one!, optional! or first!"
expect ask("DELETE FROM moons WHERE id = 1", [], []) == "this statement returns no rows; run it with execute!, or add RETURNING"

expect {
	broken = Catalog.from_migrations([{ version: 3, statements: ["CREATE TABLE t (id INTEGER"] }])
	broken.check("SELECT 1 AS one", Record([]), Record([])) == Err("migration 3 cannot be read: syntax error: the SQL ends too early")
}

# Views after a change to their tables
tables_after : List(Str), Str, List(Row.Field) -> Str
tables_after = |statements, sql, row| {
	made = ["CREATE TABLE t(x TEXT NOT NULL, n INTEGER NOT NULL)", "CREATE TABLE other(x TEXT)", "CREATE VIEW every AS SELECT * FROM t", "CREATE VIEW one AS SELECT x FROM t"]
	match Catalog.from_migrations([{ version: 1, statements: made.concat(statements) }]).check(sql, Record([]), Record(row)) {
		Ok({}) => "ok"
		Err(problem) => problem
	}
}

expect tables_after([], "SELECT x FROM one", [field("x", Text)]) == "ok"
expect tables_after(["ALTER TABLE t ADD COLUMN extra REAL"], "SELECT * FROM every", [field("x", Text), field("n", Integer), maybe("extra", Real)]) == "ok"
expect tables_after(["ALTER TABLE t RENAME COLUMN n TO m"], "SELECT m FROM every", [field("m", Integer)]) == "ok"
expect tables_after(["ALTER TABLE t RENAME COLUMN x TO y"], "SELECT x FROM one", [field("x", Text)]) == "the view `one` uses a name that a later migration changes; add a migration that drops the view and creates it again"
expect tables_after(["ALTER TABLE t RENAME COLUMN x TO y", "ALTER TABLE t ADD COLUMN x TEXT"], "SELECT x FROM one", [maybe("x", Text)]) != "ok"
expect tables_after(["ALTER TABLE t RENAME COLUMN x TO y", "DROP VIEW one", "CREATE VIEW one AS SELECT y FROM t"], "SELECT y FROM one", [field("y", Text)]) == "ok"
expect tables_after(["ALTER TABLE other RENAME COLUMN x TO y"], "SELECT x FROM one", [field("x", Text)]) == "ok"
expect tables_after(["CREATE TABLE new_t(x INTEGER, n INTEGER)", "DROP TABLE t", "ALTER TABLE new_t RENAME TO t"], "SELECT x FROM one", [maybe("x", Integer)]) == "ok"
expect tables_after(["DROP TABLE t"], "SELECT x FROM other", [maybe("x", Text)]) == "in the view `every`, table `t` does not exist in the migrations"
