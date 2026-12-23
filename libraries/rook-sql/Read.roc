import pf.Sqlite
import PgRow
import Postgres
import SQLite
import Statement

## One read for either database. Keep request values in the SQLite parameters and in the
## `${value}` parts of the PostgreSQL `Statement`.
Read :: [].{
	Error : [SQLite(Sqlite.QueryError), PostgreSQL(Postgres.Error)]

	query! : [SQLite(Sqlite.Db), PostgreSQL(Postgres)], { sqlite : { query : Str, params : params }, pg : Statement } => Try(List(row), Error)
		where [
			params.encoder_for : Sqlite.ParamsEncoding -> (params, Sqlite.ParamsState -> Try(Sqlite.ParamsState, Sqlite.QueryError)),
			row.parser_for : PgRow -> PgRow.Parser(row),
		]
	query! = |db, statements| match db {
		SQLite(pool) => {
			{ query, params } = statements.sqlite
			rows : List(Shared(row))
			rows = SQLite.query(query).all!(SQLite.pool(pool), params).map_err(|err| SQLite(err))?
			Ok(rows.map(|r| r.value))
		}

		PostgreSQL(cfg) => Postgres.query!(cfg, statements.pg).map_err(|err| PostgreSQL(err))
	}
}

# Roc derives one parser_for per type, so SQLite's columns are adapted to the parser
# that PostgreSQL rows use.
Shared(row) :: { value : row }.{
	parser_for : Sqlite.RowEncoding -> (Sqlite.RowState -> Try({ value : Shared(row), rest : Sqlite.RowState }, Sqlite.QueryError))
		where [row.parser_for : PgRow -> PgRow.Parser(row)]
	parser_for = |_| {
		parse = PgRow.parser({})
		|state| {
			values = state.values.map(
				|v| match v {
					Null => Null
					Integer(n) => Integer(n)
					String(s) => Text(s)
					Real(n) => Real(n)
					Bytes(b) => Bytes(b)
				},
			)
			value = parse(state.columns, values) ? |_| MalformedRow
			Ok({ value: Shared.{ value: value }, rest: { ..state, next: state.columns.len() } })
		}
	}
}
