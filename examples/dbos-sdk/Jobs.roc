import pf.Dbos

Jobs :: [].{
	echo! : Str, U64 => Try(Str, Dbos.Error)
	echo! = |id, input| Dbos.enqueue!(
		{ id, name: "rook.echo", queue: "jobs", application: "rook" },
		[input],
	)
}
