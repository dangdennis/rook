import pf.Cmd
import pf.Duration
import pf.Env
import pf.OsStr
import pf.Path
import pf.Stdout
import Files
import Project

Examples :: [].{
	check! : Path, List(Str) => Try({}, Str)
	check! = |helper, paths| {
		root = Files.root!()?
		cwd = Files.cwd!()?
		template = Files.read!("${root}/tools/templates/simple.roc", 1048576)?
		sources = if (paths.is_empty()) defaults!(root)? else paths.map(|path| Files.resolve(cwd, path))
		var $count = 0.U64
		for path in sources {
			files = Files.walk!(path, [".md", ".roc"], [])?
			for file in files.sort_with(Files.order) {
				examples = find(file, Files.read!(file, 16777216)?)?
				var $app = template
				for example in examples {
					label = "${file}:${example.line.to_str()} (${example.label})"
					Stdout.line!(label) ? |_| "Cannot write output"
					source = render(example, template, $app)
					if example.mode == Check and example.code.contains("program =") {
						$app = source
					}
					stage = Env.create_temp_dir_in!(Path.unix(root).join("tests"), ".scratch-") ? |_| "Cannot stage the example"
					result = run!(helper, root, stage, source, example)
					stage.delete_all!() ? |_| "Cannot clean up ${stage.display()}"
					result ? |problem| "${label}: ${problem}"
					$count = $count + 1
				}
			}
		}
		if ($count == 0) return Err("No marked Roc examples found")
		Stdout.line!("Verified ${$count.to_str()} examples").map_err(|_| "Cannot write output")
	}
}

defaults! : Str => Try(List(Str), Str)
defaults! = |root| {
	entries = Path.unix(root).join("libraries").list!() ? |_| "Cannot list libraries/"
	var $libraries = []
	for entry in entries {
		if (entry.filename() ?? entry).display().starts_with("rook") and (entry.is_dir!() ?? False) {
			$libraries = $libraries.append(entry.display())
		}
	}
	Ok(["${root}/docs/pages"].concat($libraries.sort_with(Files.order)))
}

Mode : [Check, Test, Http, CompileFail(Str)]

Example : { line : U64, label : Str, mode : Mode, code : Str }

find : Str, Str -> Try(List(Example), Str)
find = |file, text| {
	var $found = []
	var $line = 0.U64
	var $open = Err(Closed)
	var $code = []
	for raw in text.split_on("\n") {
		$line = $line + 1
		body = if (!file.ends_with(".roc")) raw else if (raw.trim_start().starts_with("##")) raw.trim_start().drop_prefix("##").drop_prefix(" ") else ""
		match $open {
			Ok(example) => {
				if body.drop_suffix("\r") == "```" {
					$found = $found.append({ ..example, code: Str.join_with($code, "\n") })
					$open = Err(Closed)
					$code = []
				} else {
					$code = $code.append(body)
				}
			}
			Err(Closed) if body.starts_with("```roc ") => {
				marker = body.drop_prefix("```roc ").trim()
				label = marker.split_on(" ").first() ?? ""
				diagnostic = marker.drop_prefix(label).trim()
				at = "${file}:${$line.to_str()}"
				mode = match label {
					"check" => Check
					"test" => Test
					"http" => Http
					"compile_fail" if !diagnostic.is_empty() => CompileFail(diagnostic)
					"compile_fail" => return Err("${at} expected diagnostic required")
					_ => return Err("${at} unknown example mode ${label}")
				}
				$open = Ok({ line: $line, label, mode, code: "" })
			}
			Err(Closed) => {}
		}
	}
	match $open {
		Ok(example) => Err("${file}:${example.line.to_str()} unterminated example")
		Err(_) => Ok($found)
	}
}

render = |example, template, app| {
	code = example.code
	match example.mode {
		Check if code.contains("program =") => {
			before = template.split_first("hello =").map_ok(|parts| parts.before) ?? template
			"${before}${code}\n"
		}
		Http => {
			imports = app.replace_each("import host.Starter", "import rook.App\nimport rook.Testing")
			head = imports.split_first("program =").map_ok(|parts| parts.before) ?? imports
			"${head}\nprogram = Serve.test_program({\n    web: || App.bind(routes),\n    init!,\n    tests: [Testing.test(\"manual\", |_client| {\n${code}\n    })],\n})\n"
		}
		_ => "${template}\n${code}\n"
	}
}

run! : Path, Str, Path, Str, Example => Try({}, Str)
run! = |helper, root, stage, source, example| {
	main = stage.join("main.roc").display()
	Files.write!(main, source)?
	op = if (example.mode == Test) "test" else "check"
	cmd = Cmd.new(helper.to_os_str()).cwd(Path.unix(root)).args(["roc", op, main, "--no-cache"].map(OsStr.from_str))
	match example.mode {
		Http => {
			binary = stage.join("test")
			Project.compile!(helper, main, binary.display(), ["--opt=speed"])?
			output = Cmd.new(binary.to_os_str()).cwd(Path.unix(root)).timeout(Duration.seconds(30)).run!() ? |_| "Cannot run the test"
			if (output.status != Exited(0)) return Err("The HTTP test failed:\n${output.stdout_utf8_lossy()}${output.stderr_utf8_lossy()}")
			Ok({})
		}
		CompileFail(diagnostic) => {
			output = cmd.run!() ? |_| "Cannot run the compiler"
			text = output.stdout_utf8_lossy().concat(output.stderr_utf8_lossy())
			collapsed = Str.join_with(text.replace_each("\n", " ").replace_each("\t", " ").replace_each("\r", " ").split_on(" ").drop_if(Str.is_empty), " ")
			if (output.status != Exited(1) or !collapsed.contains(diagnostic)) return Err("Expected compiler rejection containing \"${diagnostic}\"\n${text}")
			Ok({})
		}
		Check | Test => {
			if (example.mode == Test and !example.code.split_on("\n").any(|line| line == "expect" or line.starts_with("expect ") or line.starts_with("expect\t"))) return Err("The example needs an expect")
			cmd.inherit_stdio().call!().map_err(|_| "The compiler refused the example")
		}
	}
}

expect find("a.roc", "## ```roc test\n## expect True\n## ```") == Ok([{ line: 1, label: "test", mode: Test, code: "expect True" }])
expect !find("a.md", "```roc compile_fail\nbad\n```").is_ok()
expect !find("a.md", "```roc check\nunterminated").is_ok()
expect !find("a.md", "```roc run\n```").is_ok()
