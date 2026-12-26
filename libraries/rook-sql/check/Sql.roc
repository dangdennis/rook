import Catalog
import Row

## A SQLite query that the compiler checked. Write it as a string literal where one is
## expected. `schema` names the tables, `params` is the record of its parameters and
## `row` what each row becomes, or `NoRows`.
Sql(schema, params, row) :: { text : Str }.{
	from_quote : Str -> Try(Sql(schema, params, row), [BadQuotedBytes(Str)])
		where [
			schema.catalog : {} -> Catalog,
			params.parser_for : Row -> Row.Parser(params),
			row.parser_for : Row -> Row.Parser(row),
		]
	from_quote = |written| {
		Schema : schema
		Params : params
		Result : row
		params_shape = Row.shape(Params.parser_for(Row.Nulls), Params.parser_for(Row.Kinds)) ? |_| BadQuotedBytes("a parameter must be an I64, F64, Str, Blob or a Try of one with [Null]")
		row_shape = Row.shape(Result.parser_for(Row.Nulls), Result.parser_for(Row.Kinds)) ? |_| BadQuotedBytes("a row's field must be an I64, F64, Str, Blob or a Try of one with [Null]")
		Schema.catalog({}).check(written, params_shape, row_shape) ? |problem| BadQuotedBytes(problem)
		Ok(Sql.{ text: written })
	}

	text : Sql(schema, params, row) -> Str
	text = |sql| sql.text
}
