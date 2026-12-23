import pf.Workflow

Registered :: [].{
	workflows = |handlers| {
		echo! : U64 => Try(_, Workflow.Error)
		echo! = handlers.echo!
		[
			Workflow.define("rook.echo", echo!),
		]
	}
}
