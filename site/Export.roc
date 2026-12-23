import rook.Decimal
import rook.Req

## The parts of the waitlist's CSV export that need no database.
Export :: [].{

	cursor : Req -> Try(I64, [InvalidCursor])
	cursor = |req| match req.query_all("after") {
		[] => Ok(0)
		[text] => {
			n = Decimal.i64(text) ? |_| InvalidCursor
			if n < 0 or n.to_str() != text {
				Err(InvalidCursor)
			} else {
				Ok(n)
			}
		}
		_ => Err(InvalidCursor)
	}

	cell : Str -> Str
	cell = |value| {
		formula = ["=", "+", "-", "@", "\t", "\r"].any(|prefix| value.starts_with(prefix))
		text = if (formula) "'".concat(value) else value
		if formula or ["\"", ",", "\n", "\r"].any(|c| text.contains(c)) {
			"\"${text.replace_each("\"", "\"\"")}\""
		} else {
			text
		}
	}
}

expect Export.cursor(Req.get("/?after=23")) == Ok(23)
expect Export.cursor(Req.get("/?after=1&after=2")).is_err()
expect Export.cursor(Req.get("/?after=-1")).is_err()
expect Export.cursor(Req.get("/?after=0x10")).is_err()
expect Export.cell("ann@example.com") == "ann@example.com"
expect Export.cell("a, b") == "\"a, b\""
expect Export.cell("=1+1") == "\"'=1+1\""
expect Export.cell("say \"hi\"") == "\"say \"\"hi\"\"\""
