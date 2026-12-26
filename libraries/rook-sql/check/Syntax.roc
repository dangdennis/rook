## The parts of a SQLite statement that the checker reads.
Syntax :: [].{
	Expr := [
		Null,

		## Literals as written, and a string with its quotes.
		Integer(Str),
		Real(Str),
		Text(Str),
		Bytes,
		Param(Str),
		Column({ table : Str, name : Str, quoted : Bool }),
		Unary(Str, Expr),
		Binary(Str, Expr, Expr),

		## `IS NULL` when True and `IS NOT NULL` when False.
		IsNull(Expr, Bool),
		Between({ value : Expr, low : Expr, high : Expr, negated : Bool }),
		InList({ value : Expr, items : List(Expr), negated : Bool }),
		InSelect({ value : Expr, select : Select, negated : Bool }),
		Exists(Select),
		Subquery(Select),
		Case({ base : List(Expr), arms : List((Expr, Expr)), otherwise : List(Expr) }),
		Cast(Expr, Str),

		## `inner` has the expressions of FILTER and of an ORDER BY among the arguments.
		Call({ name : Str, args : List(Expr), star : Bool, inner : List(Expr), over : [NoWindow, Window(Window), Named(Str)] }),
		Tuple(List(Expr)),
	]

	## `framed` when it names a frame, which can be empty for some rows.
	Window : { exprs : List(Expr), framed : Bool }

	## `text` is the expression as written, which SQLite uses as the column's name when
	## there is no `AS`.
	Output : [Star, TableStar(Str), Value({ expr : Expr, alias : Str, text : Str })]

	Join : [First, Inner, Left, Right, Full]

	Source := {
		from : [Table(Str), Function(Str, List(Expr)), Derived(Select), Nested(List(Source))],
		alias : Str,
		join : Join,
		on : [Nothing, Natural, On(Expr), Using(List(Str))],
	}

	Core := [
		Pick({ outputs : List(Output), from : List(Source), where_ : List(Expr), group : List(Expr), having : List(Expr), windows : List((Str, Window)) }),
		Values(List(List(Expr))),
	]

	Common := { name : Str, columns : List(Str), select : Select }

	Select := { with_ : List(Common), cores : List(Core), order : List(Expr), limit : List(Expr) }

	Assign : { columns : List(Str), value : Expr }

	Upsert : { target : List(Expr), target_where : List(Expr), sets : List(Assign), where_ : List(Expr) }

	Statement : [
		Read(Select),
		Insert({ with_ : List(Common), table : Str, alias : Str, columns : List(Str), values : [Defaults, From(Select)], upserts : List(Upsert), returning : List(Output) }),
		Update({ with_ : List(Common), table : Str, alias : Str, sets : List(Assign), from : List(Source), where_ : List(Expr), returning : List(Output) }),
		Delete({ with_ : List(Common), table : Str, alias : Str, where_ : List(Expr), returning : List(Output) }),
	]
}
