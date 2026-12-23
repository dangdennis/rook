import pf.Stdout

Check :: [].{
	that! : Str, Bool, Str => Try({}, Str)
	that! = |name, ok, detail| {
		if !ok {
			return Err("not ok - ${name}: ${detail}")
		}
		Stdout.line!("ok - ${name}") ? |_| "Cannot write to stdout"
		Ok({})
	}
}
