import Check
import Tool

Consumers :: [].{
	run! : Str => Try({}, Str)
	run! = |helper| {
		libraries = "libraries"
		for (name, siblings) in [("rook-log", []), ("rook", ["rook-log"]), ("rook-mail", ["rook", "rook-log"]), ("rook-trace", ["rook", "rook-log"])] {
			Tool.scratch!(
				|dir| {
					Tool.copy_dir!("${libraries}/${name}", "${dir}/${name}")?
					if Tool.exists!("${dir}/${name}/bench") {
						Tool.remove_all!("${dir}/${name}/bench")?
					}
					for sibling in siblings {
						Tool.copy_dir!("${libraries}/${sibling}", "${dir}/${sibling}")?
					}
					Tool.call!(helper, ["roc", "test", "${dir}/${name}/main.roc", "--no-cache"])?
					Check.that!("a copy of ${name} passes its expectations", True, "")
				},
			)?
		}
		Tool.call!(helper, ["roc", "test", "${libraries}/rook-temporal/Temporal.roc", "--no-cache"])?
		Check.that!("rook-temporal's client passes its expectations", True, "")?
		Tool.scratch!(
			|dir| {
				Tool.copy_dir!(libraries, "${dir}/libraries")?
				Tool.copy_dir!("examples/apps/guestbook", "${dir}/examples/apps/guestbook")?
				Tool.call!("scripts/roc", ["build", "${dir}/examples/apps/guestbook/main.roc", "--output=${dir}/guestbook"])?
				Check.that!("the plain compiler builds a copied database app", Tool.exists!("${dir}/guestbook"), "")
			},
		)
	}
}
