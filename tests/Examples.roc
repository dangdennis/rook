import Check
import Tool

Examples :: [].{

	## The HTTP example's output and the in-process tests of the todo and agents examples.
	run! : {} => Try({}, Str)
	run! = |{}| {
		desk = Tool.capture!(".build/http", [], "")?
		Check.that!("the HTTP example creates a desk", Str.join_with(desk.split_on("\n"), "") == "201{\"title\":\"Desk\"}", desk)?
		Tool.call!(".build/todo-tests", [])?
		Check.that!("the todo example's in-process tests pass", True, "")?
		Tool.call!(".build/agents-tests", [])?
		Check.that!("the agents example's in-process tests pass", True, "")
	}
}
