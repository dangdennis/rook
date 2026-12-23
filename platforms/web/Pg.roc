## PostgreSQL protocol for the native pool. Use sql.Postgres in application code.
Pg := [].{
	Statement : { sql : Str, params : List(Str) }

	Plan : [Single(Statement), Transaction(List(Statement))]

	Value : [Null, Text(Str), Integer(I64), Real(F64), Boolean(Bool), Bytes(List(U8))]

	Rows : { columns : List(Str), rows : List(List(Value)) }

	Error : [InvalidInput, TimedOut, Unavailable, Database(Str), OutputLimit, UnexpectedOutput, PoolSaturated, CommitUnknown, Committed([OutputLimit, UnexpectedOutput])]

	run! : Plan, U64 => Try(Rows, Error)
}
