import Row

## The row type of a statement that returns no rows.
NoRows :: [Nothing].{
	parser_for : Row -> Row.Parser(NoRows)
	parser_for = |_| |state| Ok({ value: Nothing, rest: Row.no_rows(state) })
}
