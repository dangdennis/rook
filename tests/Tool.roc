import pf.Cmd
import pf.Env
import pf.OsStr
import pf.Path
import pf.Random

Tool :: [].{

	framework! : List(Str), Str => Try({ ok : Bool, stdout : Str, stderr : Str, output : Str }, Str)
	framework! = |args, input| {
		root = if (exists!("tools/cli/main.roc")) "." else ".."
		run!("${root}/scripts/roc", ["run", "${root}/tools/cli/main.roc"].concat(args), input)
	}

	call! : Str, List(Str) => Try({}, Str)
	call! = |program, args|
		Cmd.new(OsStr.from_str(program))
			.args(args.map(OsStr.from_str))
			.call!()
			.map_err(|err| "${program} ${Str.join_with(args, " ")} failed: ${Str.inspect(err)}")

	run! : Str, List(Str), Str => Try({ ok : Bool, stdout : Str, stderr : Str, output : Str }, Str)
	run! = |program, args, input| {
		result = execute!(program, args, input)?
		stdout = Str.from_utf8_lossy(result.stdout_bytes)
		stderr = Str.from_utf8_lossy(result.stderr_bytes)
		Ok({ ok: result.status == Exited(0), stdout, stderr, output: Str.concat(stdout, stderr) })
	}

	capture! : Str, List(Str), Str => Try(Str, Str)
	capture! = |program, args, input| {
		result = execute!(program, args, input)?
		if result.status != Exited(0) {
			return Err("${program} ${Str.join_with(args, " ")} failed: ${Str.inspect(result)}")
		}
		Ok(Str.from_utf8_lossy(result.stdout_bytes))
	}

	read! : Str => Try(Str, Str)
	read! = |file| {
		bytes = Path.read_bytes!(path(file)) ? |err| "Cannot read ${file}: ${Str.inspect(err)}"
		Ok(Str.from_utf8_lossy(bytes))
	}

	write! : Str, Str => Try({}, Str)
	write! = |file, text| Path.write_bytes!(path(file), text.to_utf8()).map_err(|err| "Cannot write ${file}: ${Str.inspect(err)}")

	exists! : Str => Bool
	exists! = |file| Path.exists!(path(file)) ?? False

	copy_dir! : Str, Str => Try({}, Str)
	copy_dir! = |source, target| Path.copy_dir!(path(source), path(target)).map_err(|err| "Cannot copy ${source}: ${Str.inspect(err)}")

	remove_all! : Str => Try({}, Str)
	remove_all! = |dir| Path.delete_all!(path(dir)).map_err(|err| "Cannot remove ${dir}: ${Str.inspect(err)}")

	list! : Str => Try(List(Str), Str)
	list! = |dir| Ok(Path.list!(path(dir)).map_err(|err| "Cannot list ${dir}: ${Str.inspect(err)}")?.map(|entry| entry.display()))

	mkdir! : Str => Try({}, Str)
	mkdir! = |dir| Path.create_all!(path(dir)).map_err(|err| "Cannot create ${dir}: ${Str.inspect(err)}")

	scratch! = |work!|
		match Env.with_temp_dir!(|dir| work!(dir.display())) {
			Ok(value) => Ok(value)
			Err(CallbackErr(message)) => Err(message)
			Err(CallbackAndCleanupErr(message, _, _)) => Err(message)
			Err(err) => Err("Scratch directory: ${Str.inspect(err)}")
		}

	scratch_in! = |parent, prefix, work!| {
		dir = Env.create_temp_dir_in!(path(parent), prefix) ? |err| "Cannot create a directory in ${parent}: ${Str.inspect(err)}"
		result = work!(dir.display())
		_ = Path.delete_all!(dir)
		result
	}

	path : Str -> Path
	path = |text| Path.from_os_str(OsStr.from_str(text))

	random_hex! : U64 => Try(Str, Str)
	random_hex! = |words| {
		var $digits = ""
		for _ in List.repeat(0, words) {
			seed = Random.seed_u64!() ? |err| "No randomness: ${Str.inspect(err)}"
			$digits = Str.concat($digits, hex16(seed))
		}
		Ok($digits)
	}
}

execute! : Str, List(Str), Str => Try(Cmd.Output, Str)
execute! = |program, args, input|
	Cmd.new(OsStr.from_str(program))
		.args(args.map(OsStr.from_str))
		.stdin(Bytes(input.to_utf8()))
		.stdout(Capture)
		.stderr(Capture)
		.run!()
		.map_err(|err| "${program} ${Str.join_with(args, " ")}: ${Str.inspect(err)}")

hex16 : U64 -> Str
hex16 = |number| {
	var $text = ""
	var $rest = number
	for _ in List.repeat(0, 16) {
		digit = ($rest % 16).to_u8_wrap()
		$text = Str.concat(Str.from_utf8_lossy(["0123456789abcdef".to_utf8().get(digit.to_u64()) ?? '0']), $text)
		$rest = $rest // 16
	}
	$text
}

expect hex16(255) == "00000000000000ff"
expect hex16(0xDEADBEEF) == "00000000deadbeef"
