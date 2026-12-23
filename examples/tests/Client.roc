import pf.Http
import http.Request

## Requests to an example on 127.0.0.1:8000: JSON calls without cookies, and
## browser requests with a cookie jar that follow redirects.
Client :: [].{
	Reply : { status : U16, headers : List((Str, Str)), body : Str }

	Cookie : { name : Str, value : Str, http_only : Bool }

	## A request without cookies. A non-empty body is sent as JSON.
	call! = |method, path, body, headers| {
		content_type = if (body.is_empty()) [] else [("Content-Type", "application/json")]
		send!(method, path, body, headers.concat(content_type), [])
	}

	## A browser request: the form fields are URL-encoded, the jar's cookies
	## are sent, and redirects are followed. Returns the final reply and the
	## updated jar.
	browse! = |jar, method, path, form, headers| {
		form_headers = if (form.is_empty()) [] else [("Content-Type", "application/x-www-form-urlencoded")]
		body = Str.join_with(form.map(|(key, value)| "${encode(key)}=${encode(value)}"), "&")
		var $reply = send!(method, path, body, headers.concat(form_headers), jar)?
		var $jar = store(jar, $reply)
		var $hops = 0
		while $reply.status >= 301 and $reply.status <= 303 {
			if $hops == 5 {
				return Err("too many redirects from ${path}")
			}
			location = header($reply, "Location") ? |_| "a redirect without a Location from ${path}"
			$reply = send!(GET, location, "", headers, $jar)?
			$jar = store($jar, $reply)
			$hops = $hops + 1
		}
		Ok(($reply, $jar))
	}

	## The value of the first header named `name`, ignoring case.
	header : Reply, Str -> Try(Str, [NotFound])
	header = |reply, name|
		match reply.headers.find_first(|(key, _)| key.caseless_ascii_equals(name)) {
			Ok((_, value)) => Ok(value)
			Err(_) => Err(NotFound)
		}

	## The text between the first `before` and the next `after`.
	between : Str, Str, Str -> Try(Str, [NotFound])
	between = |text, before, after| {
		start = text.split_first(before) ? |_| NotFound
		end = start.after.split_first(after) ? |_| NotFound
		Ok(end.before)
	}
}

send! : _, Str, Str, List((Str, Str)), List(Client.Cookie) => Try(Client.Reply, Str)
send! = |method, path, body, headers, jar| {
	cookie = if (jar.is_empty()) [] else [("Cookie", Str.join_with(jar.map(|c| "${c.name}=${c.value}"), "; "))]
	request = headers.concat(cookie).fold(
		Request.from_method(method).with_uri("http://127.0.0.1:8000${path}").with_body(body.to_utf8()).with_timeout(TimeoutMilliseconds(5000)),
		|req, (name, value)| req.add_header(name, value),
	)
	response = Http.send!(request, {}) ? |err| "${path}: ${Str.inspect(err)}"
	Ok({
		status: response.status(),
		headers: response.headers().map(|h| (h.name, h.value)),
		body: Str.from_utf8_lossy(response.body()),
	})
}

## Keep each Set-Cookie's name, value and HttpOnly flag; Max-Age=0 removes the cookie.
store : List(Client.Cookie), Client.Reply -> List(Client.Cookie)
store = |jar, reply| {
	var $jar = jar
	for (name, value) in reply.headers {
		if name.caseless_ascii_equals("Set-Cookie") {
			match value.split_on(";").map(|part| part.trim()) {
				[pair, .. as attributes] =>
					match pair.split_first("=") {
						Ok({ before, after }) => {
							expired = attributes.any(|a| a.starts_with("Max-Age=") and (I64.from_str(a.drop_prefix("Max-Age=")) ?? 0) <= 0)
							$jar = $jar.keep_if(|c| c.name != before)
							if !expired {
								$jar = $jar.append({ name: before, value: after, http_only: attributes.any(|a| a.caseless_ascii_equals("HttpOnly")) })
							}
						}
						Err(_) => {}
					}
				[] => {}
			}
		}
	}
	$jar
}

## Percent-encode a form field, with spaces as `+`.
encode : Str -> Str
encode = |text|
	Str.join_with(
		text.to_utf8().map(
			|byte| {
				unreserved = (byte >= 'A' and byte <= 'Z') or (byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9') or byte == '-' or byte == '_' or byte == '.' or byte == '~'
				if unreserved {
					Str.from_utf8_lossy([byte])
				} else if byte == ' ' {
					"+"
				} else {
					"%${hex(byte // 16)}${hex(byte % 16)}"
				}
			},
		),
		"",
	)

hex : U8 -> Str
hex = |digit| Str.from_utf8_lossy(["0123456789ABCDEF".to_utf8().get(digit.to_u64()) ?? '0'])

expect encode("Ship <Rook> & co") == "Ship+%3CRook%3E+%26+co"
expect Client.between("<input name=\"_csrf\" value=\"abc\">", "value=\"", "\"") == Ok("abc")

expect {
	reply = { status: 200, headers: [("Set-Cookie", "session=s1; Path=/; HttpOnly"), ("set-cookie", "flash=hi; Path=/")], body: "" }
	jar = store([], reply)
	cleared = store(jar, { status: 200, headers: [("Set-Cookie", "flash=; Max-Age=0")], body: "" })
	jar == [{ name: "session", value: "s1", http_only: True }, { name: "flash", value: "hi", http_only: False }]
		and cleared == [{ name: "session", value: "s1", http_only: True }]
}
