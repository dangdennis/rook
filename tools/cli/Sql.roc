import pf.Env
import pf.Path
import pf.Sqlite
import pf.Stdout
import Files
import Project

Sql :: [].{
	check! : Path, Try(Str, [None]), List(Str) => Try({}, Str)
	check! = |helper, database, paths| {
		cwd = Files.cwd!()?
		roots = if (paths.is_empty()) [Project.load!()?.settings.queries] else paths
		var $files = Set.empty()
		for root in roots {
			found = Files.walk!(Files.resolve(cwd, root), [".sql"], [])?
			for file in found {
				$files = $files.insert(file)
			}
		}
		files = $files.to_list().sort_with(Files.order)
		if (files.is_empty()) return Err("No .sql files found")
		match database {
			Ok(file) => check_files!(Files.resolve(cwd, file), files)
			Err(None) => {
				app = Project.load!()?
				scratch = Env.create_temp_dir_in!(Path.unix(cwd), ".scratch-") ? |_| "Cannot create a temporary database"
				schema = scratch.join("schema.sqlite").display()
				result = match app.inspect!(helper, Migrate(schema)) {
					Ok(_) => check_files!(schema, files)
					Err(reason) => Err(reason)
				}
				scratch.delete_all!() ? |_| "Cannot clean up ${scratch.display()}"
				result
			}
		}
	}
}

check_files! : Str, List(Str) => Try({}, Str)
check_files! = |name, files| {
	path = Path.unix(name)
	if (!(path.exists!() ?? False)) return Err("No database at ${name}")
	db = Sqlite.open!(path, { mode: ReadOnly }) ? |_| "Cannot open ${name} read-only"
	result = prepare_all!(db, files)
	db.close!() ? |_| "Cannot close ${name}"
	result
}

prepare_all! : Sqlite.Db, List(Str) => Try({}, Str)
prepare_all! = |db, files| {
	db.execute!("PRAGMA query_only=ON") ? |_| "Cannot set query_only"
	var $problems = []
	for file in files {
		sql = Files.read!(file, 16777216)?
		match prepare!(db, sql) {
			Ok({}) => {
				Stdout.line!("OK ${file}") ? |_| "Cannot write SQL results"
			}
			Err(reason) => {
				$problems = $problems.append("${file}: ${reason}")
			}
		}
	}
	if ($problems.is_empty()) Ok({}) else Err(Str.join_with($problems, "\n"))
}

# SQLite compiles EXPLAIN against the actual schema. Basic CLI's execute!
# rejects result columns before stepping the statement or binding parameters.
prepare! : Sqlite.Db, Str => Try({}, Str)
prepare! = |db, sql| {
	if (sql.to_utf8().contains(0)) return Err("NUL in SQL statement")
	match db.execute!(Sqlite.Query.new("EXPLAIN ${sql}", [])) {
		Err(SqliteErr(ReturnsRows)) =>
			if (positional(sql)) Err("Use named parameters such as :id, not ?") else Ok({})
		Err(SqliteErr(MultipleStatements)) => Err("Keep one statement per file")
		Err(SqliteErr(Failed(details))) => Err(details.message)
		Err(SqliteErr(other)) => Err(other.to_str())
		_ => Err("Cannot prepare SQL statement")
	}
}

# Basic CLI exposes no sqlite3_bind_parameter_name. Ignore question marks
# inside SQLite strings, quoted identifiers, and line or block comments.
positional : Str -> Bool
positional = |sql| {
	var $mode = Code
	var $bytes = sql.to_utf8()
	while !$bytes.is_empty() {
		match ($mode, $bytes) {
			(_, []) => {
				break
			}
			(Code, ['?', ..]) => {
				return True
			}
			(Code, ['-', '-', .. as rest]) => {
				$mode = Line
				$bytes = rest
			}
			(Code, ['/', '*', .. as rest]) => {
				$mode = Block
				$bytes = rest
			}
			(Block, ['*', '/', .. as rest]) => {
				$mode = Code
				$bytes = rest
			}
			(mode, [c, .. as rest]) => {
				$bytes = rest
				$mode = match mode {
					Code if c == '[' => Quote(']')
					Code if c == '"' or c == 39 or c == 96 => Quote(c)
					Quote(end) if c == end => Code
					Line if c == '\n' => Code
					_ => mode
				}
			}
		}
	}
	False
}

expect positional("SELECT ?1")
expect positional("SELECT '?' /*?*/ , ?")
expect !positional("SELECT 'it''s ?', \"?\", [a?b], :name -- ?\n/* ? */")
