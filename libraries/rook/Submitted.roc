import Pairs
import Req

Submitted :: [].{

	## The trimmed header, or else the form field. An unreadable form counts as
	## `Missing`.
	value : Req, Str, Str -> Try(Str, [Missing])
	value = |req, header, field| {
		match req.header(header) {
			Ok(raw) => return Ok(raw.trim())
			Err(_) => {}
		}
		if req.content_type() != Ok("application/x-www-form-urlencoded") {
			return Err(Missing)
		}
		fields = req.form_list() ? |_| Missing
		Pairs.first(fields, field)
	}
}

expect {
	req = Req.post("/").with_form([("x", " first "), ("x", "second")])
	Submitted.value(req, "X-Test", "x") == Ok(" first ")
		and Submitted.value(req.with_header("X-Test", " header "), "X-Test", "x") == Ok("header")
		and Submitted.value(req.with_header("X-Test", ""), "X-Test", "x") == Ok("")
		and Submitted.value(Req.post("/").with_body("x=bad".to_utf8()), "X-Test", "x") == Err(Missing)
}
