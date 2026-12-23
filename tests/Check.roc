import pf.Stdout

Check :: [].{
	that! : Str, Bool, Str => Try({}, Str)
	that! = |name, ok, detail| {
		if !ok {
			return Err("not ok - ${name}: ${detail}")
		}
		say!("ok - ${name}")
	}

	say! : Str => Try({}, Str)
	say! = |line| Stdout.line!(line).map_err(|_| "Cannot write to stdout")
}
