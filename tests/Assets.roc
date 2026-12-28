import Check
import Tool

Assets :: [].{

	## A build embeds the current version of an imported file, and a file the
	## app does not import is not a build input.
	run! : Str => Try({}, Str)
	run! = |helper| {
		assets!(helper)?
		Check.say!("Passed build-cache asset tracking.")
	}
}

assets! = |helper|
	Tool.scratch!(
		|root| {
			Tool.mkdir!("${root}/src")?
			Tool.write!("${root}/src/main.roc", "app [main!] {}\nimport \"../icon.svg\" as icon : Str\nmain! = |_| {\n echo!(icon)\n Ok({})\n}\n")?
			Tool.write!("${root}/state.db", "")?
			binary = "${root}/build/asset-probe"
			for label in ["first", "second"] {
				icon = "<svg>${label}</svg>"
				Tool.write!("${root}/icon.svg", icon)?
				_ = Tool.capture!(helper, ["build", "${root}/src/main.roc", binary], "")?
				output = Tool.capture!(binary, [], "")?
				Check.that!("the ${label} build embeds the ${label} icon", output.trim() == icon, output)?
			}
			key = Tool.read!("${binary}.sha256")?
			Tool.write!("${root}/state.db", "changed")?
			_ = Tool.capture!(helper, ["build", "${root}/src/main.roc", binary], "")?
			Check.that!("an unrelated file is not a build input", Tool.read!("${binary}.sha256")? == key, "")
		},
	)

Event : {
	event : Str,
	method : Str,
	status : U16,
	route : Try(Str, [Missing]),
	request_id : Str,
	duration_micros : Try(U64, [Missing]),
	error_code : Try(Str, [Missing]),
}
