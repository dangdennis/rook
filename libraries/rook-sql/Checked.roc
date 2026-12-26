import check.Blob
import check.Catalog
import check.NoRows
import check.Row
import check.Sql
import pf.Sqlite
import SQLite

## SQLite queries that the compiler checks against the app's migrations. A query is a
## string literal, and `roc check` refuses one that names a missing table or column, reads
## or binds a value as the wrong type, or forgets that a value can be NULL.
##
## ```roc
## schema = Checked.catalog(migrations)
##
## Shop := [].{
##     catalog : {} -> Checked.Catalog
##     catalog = |_| schema
## }
##
## db : Checked(Shop)
## db = Checked.on(SQLite.pool(pool))
## notes : List({ id : I64, tag : Try(Str, [Null]) })
## notes = db.all!("SELECT id, tag FROM notes WHERE id > :after", { after: after })?
## ```
Checked(schema) :: { connection : SQLite.Connection, limits : Sqlite.QueryLimits }.{

	## The tables that an app's migrations leave.
	Catalog : Catalog.Catalog

	## Bytes in a parameter or a field of a row.
	Blob : Blob.Blob

	## A query as `all!` and the others take it.
	Query(schema, params, row) : Sql.Sql(schema, params, row)

	## Read the tables from the migrations that the app applies. Keep the result in a
	## top-level value, so that it is computed once, while the app compiles.
	catalog : List({ version : I64, statements : List(Str) }) -> Catalog.Catalog
	catalog = |migrations| Catalog.from_migrations(migrations)

	## Run checked queries on `SQLite.pool(db)` or `SQLite.within(tx)`.
	on : SQLite.Connection -> Checked(schema)
	on = |connection| Checked.{ connection, limits: Sqlite.default_query_limits }

	with_limits : Checked(schema), Sqlite.QueryLimits -> Checked(schema)
	with_limits = |db, limits| { ..db, limits }

	all! : Checked(schema), Query(schema, params, row), params => Try(List(row), Sqlite.QueryError)
		where [
			params.encoder_for : Sqlite.ParamsEncoding -> (params, Sqlite.ParamsState -> Try(Sqlite.ParamsState, Sqlite.QueryError)),
			row.parser_for : Row -> Row.Parser(row),
		]
	all! = |db, sql, params| {
		rows : List(Decoded(row))
		rows = limited(db, sql).all!(db.connection, params)?
		Ok(rows.map(|decoded| decoded.value))
	}

	## Exactly one record or value. Zero and multiple rows are distinct errors.
	one! : Checked(schema), Query(schema, params, row), params => Try(row, Sqlite.QueryError)
		where [
			params.encoder_for : Sqlite.ParamsEncoding -> (params, Sqlite.ParamsState -> Try(Sqlite.ParamsState, Sqlite.QueryError)),
			row.parser_for : Row -> Row.Parser(row),
		]
	one! = |db, sql, params| {
		decoded : Decoded(row)
		decoded = limited(db, sql).one!(db.connection, params)?
		Ok(decoded.value)
	}

	## Gives `None` for zero rows. Extra rows are still an error.
	optional! : Checked(schema), Query(schema, params, row), params => Try([Some(row), None], Sqlite.QueryError)
		where [
			params.encoder_for : Sqlite.ParamsEncoding -> (params, Sqlite.ParamsState -> Try(Sqlite.ParamsState, Sqlite.QueryError)),
			row.parser_for : Row -> Row.Parser(row),
		]
	optional! = |db, sql, params| match Checked.one!(db, sql, params) {
		Ok(row) => Ok(Some(row))
		Err(NoRowsReturned) => Ok(None)
		Err(err) => Err(err)
	}

	## Use ORDER BY and LIMIT 1, so that the query does not find more rows than it needs.
	first! : Checked(schema), Query(schema, params, row), params => Try(row, Sqlite.QueryError)
		where [
			params.encoder_for : Sqlite.ParamsEncoding -> (params, Sqlite.ParamsState -> Try(Sqlite.ParamsState, Sqlite.QueryError)),
			row.parser_for : Row -> Row.Parser(row),
		]
	first! = |db, sql, params| {
		rows = Checked.all!(db, sql, params)?
		rows.first().map_err(|_| NoRowsReturned)
	}

	## Run a statement with no result rows. For a value, use RETURNING and `one!`.
	execute! : Checked(schema), Query(schema, params, NoRows), params => Try({}, Sqlite.QueryError)
		where [
			params.encoder_for : Sqlite.ParamsEncoding -> (params, Sqlite.ParamsState -> Try(Sqlite.ParamsState, Sqlite.QueryError)),
		]
	execute! = |db, sql, params| SQLite.query(sql.text()).execute!(db.connection, params)
}

limited : Checked(schema), Checked.Query(schema, params, row) -> SQLite.Query
limited = |db, sql| SQLite.query(sql.text())
	.max_rows(db.limits.max_rows)
	.timeout_ms(db.limits.timeout_ms)
	.max_bytes(db.limits.max_bytes)

# The platform's parser has no NULL for a field, so a row is read with `Row`'s.
Decoded(row) :: { value : row }.{
	parser_for : Sqlite.RowEncoding -> (Sqlite.RowState -> Try({ value : Decoded(row), rest : Sqlite.RowState }, Sqlite.QueryError))
		where [row.parser_for : Row -> Row.Parser(row)]
	parser_for = |_| {
		Result : row
		parse = Result.parser_for(Row.Decode)
		|state| match Row.decode(parse, state.columns, state.values) {
			Ok(value) => Ok({ value: Decoded.{ value }, rest: { ..state, next: state.columns.len() } })
			Err(MissingField(name)) => Err(MissingRequiredField(name))
			Err(UnexpectedType(found)) => Err(UnexpectedType(found))
			Err(NestedRecord) => Err(MalformedRow)
		}
	}
}
