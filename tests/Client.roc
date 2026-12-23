import pf.Duration
import pf.Monotonic
import pf.Tcp

Client :: [].{
	Request : { method : Str, path : Str, body : Str, headers : List((Str, Str)) }

	Reply : { status : U16, headers : List((Str, Str)), body : Str, bytes : List(U8), micros : U64 }

	request! : U16, Str, Str, Str, List((Str, Str)) => Try(Reply, Str)
	request! = |port, method, path, body, headers| {
		replies = all!(port, [{ method, path, body, headers }], 1)?
		replies.first().map_err(|_| "No reply to ${method} ${path}")
	}

	get! : U16, Str => Try(Reply, Str)
	get! = |port, path| request!(port, "GET", path, "", [])

	status! : U16, Str, Str, Str, List((Str, Str)) => Try(U16, Str)
	status! = |port, method, path, body, headers| Ok(request!(port, method, path, body, headers)?.status)

	all! : U16, List(Request), U64 => Try(List(Reply), Str)
	all! = |port, requests, width| {
		var $replies = []
		for group in requests.chunks_of(width.max(1)) {
			started = Monotonic.now!()
			var $open = []
			for request in group {
				conn = Tcp.connect!("127.0.0.1", port, { connect_timeout: Duration.seconds(10), io_timeout: Duration.seconds(10) }) ? |err| "${request.method} ${request.path}: cannot connect to port ${port.to_str()}: ${Str.inspect(err)}"
				conn.write_bytes!(encode(port, request)) ? |err| "${request.method} ${request.path}: ${Str.inspect(err)}"
				$open = $open.append((conn, request))
			}
			for (conn, request) in $open {
				reply = receive!(conn, request.method) ? |err| "${request.method} ${request.path}: ${err}"
				$replies = $replies.append({ ..reply, micros: Monotonic.elapsed!(started).to_nanos() // 1000 })
			}
		}
		Ok($replies)
	}

	header : Reply, Str -> Try(Str, [NotFound])
	header = |reply, name| find_header(reply.headers, name)

	quote : Str -> Str
	quote = |text| escape(text, Bool.False)

	form : List((Str, Str)) -> Str
	form = |pairs| Str.join_with(pairs.map(|(name, value)| "${escape(name, Bool.True)}=${escape(value, Bool.True)}"), "&")
}

escape : Str, Bool -> Str
escape = |text, plus|
	Str.join_with(
		text.to_utf8().map(
			|byte| {
				unreserved = (byte >= 'A' and byte <= 'Z') or (byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9') or byte == '-' or byte == '_' or byte == '.' or byte == '~'
				if unreserved {
					Str.from_utf8_lossy([byte])
				} else if plus and byte == ' ' {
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

find_header : List((Str, Str)), Str -> Try(Str, [NotFound])
find_header = |headers, name|
	match headers.find_first(|(key, _)| key.caseless_ascii_equals(name)) {
		Ok((_, value)) => Ok(value)
		Err(_) => Err(NotFound)
	}

encode : U16, Client.Request -> List(U8)
encode = |port, request| {
	given = |name| find_header(request.headers, name).is_ok()
	host = if (given("Host")) [] else [("Host", "127.0.0.1:${port.to_str()}")]
	accept = if (given("Accept-Encoding")) [] else [("Accept-Encoding", "identity")]
	length = if (!request.body.is_empty() or ["POST", "PUT", "PATCH"].contains(request.method)) [("Content-Length", request.body.count_utf8_bytes().to_str())] else []
	lines = host.concat(accept).concat(length).concat([("Connection", "close")]).concat(request.headers).map(|(key, value)| "${key}: ${value}\r\n")
	"${request.method} ${request.path} HTTP/1.1\r\n${Str.join_with(lines, "")}\r\n${request.body}".to_utf8()
}

receive! = |conn, method| {
	status_line = conn.read_line!() ? |err| "no status line: ${Str.inspect(err)}"
	status = match status_line.split_on(" ") {
		[_, code, ..] => U16.from_str(code) ? |_| "bad status line ${Str.inspect(status_line)}"
		_ => return Err("bad status line ${Str.inspect(status_line)}")
	}
	var $headers = []
	var $reading = True
	while $reading {
		line = conn.read_line!() ? |err| "bad header: ${Str.inspect(err)}"
		if line.is_empty() {
			$reading = False
		} else {
			match line.split_first(":") {
				Ok({ before, after }) => {
					$headers = $headers.append((before.trim(), after.trim()))
				}
				Err(_) => {}
			}
		}
	}
	bytes = read_body!(conn, method, status, $headers)?
	Ok({ status, headers: $headers, body: Str.from_utf8_lossy(bytes), bytes, micros: 0 })
}

read_body! = |conn, method, status, headers| {
	if method == "HEAD" or status == 204 or status == 304 or status < 200 {
		return Ok([])
	}
	if (find_header(headers, "Transfer-Encoding") ?? "").with_ascii_lowercased().contains("chunked") {
		return read_chunks!(conn)
	}
	match find_header(headers, "Content-Length") {
		Ok(text) => {
			length = U64.from_str(text) ? |_| "bad Content-Length ${text}"
			conn.read_exactly!(length).map_err(|err| "short body: ${Str.inspect(err)}")
		}
		Err(_) => read_to_end!(conn)
	}
}

read_chunks! = |conn| {
	var $body = []
	var $more = True
	while $more {
		line = conn.read_line!() ? |err| "bad chunk: ${Str.inspect(err)}"
		size_text = match line.split_first(";") {
			Ok({ before, after: _ }) => before.trim()
			Err(_) => line.trim()
		}
		size = from_hex(size_text) ? |_| "bad chunk size ${Str.inspect(line)}"
		if size == 0 {
			var $trailer = "-"
			while !$trailer.is_empty() {
				$trailer = conn.read_line!() ?? ""
			}
			$more = False
		} else {
			chunk = conn.read_exactly!(size) ? |err| "short chunk: ${Str.inspect(err)}"
			$body = $body.concat(chunk)
			_ = conn.read_line!() ? |err| "bad chunk end: ${Str.inspect(err)}"
		}
	}
	Ok($body)
}

read_to_end! = |conn| {
	var $body = []
	var $open = True
	while $open {
		match conn.read_up_to!(65536) {
			Ok(bytes) => {
				$body = $body.concat(bytes)
			}
			Err(EndOfInput) => {
				$open = False
			}
			Err(err) => {
				return Err("body: ${Str.inspect(err)}")
			}
		}
	}
	Ok($body)
}

from_hex : Str -> Try(U64, [BadHex])
from_hex = |text|
	if text.is_empty() {
		Err(BadHex)
	} else {
		text.to_utf8().fold_try(
			0,
			|total, byte|
				if byte >= '0' and byte <= '9' {
					Ok(total * 16 + (byte - '0').to_u64())
				} else if byte >= 'a' and byte <= 'f' {
					Ok(total * 16 + (byte - 'a' + 10).to_u64())
				} else if byte >= 'A' and byte <= 'F' {
					Ok(total * 16 + (byte - 'A' + 10).to_u64())
				} else {
					Err(BadHex)
				},
		)
	}

expect from_hex("1aF") == Ok(431)
expect from_hex("") == Err(BadHex)
expect from_hex("g") == Err(BadHex)

expect
	Str.from_utf8_lossy(encode(8080, { method: "POST", path: "/a/..", body: "", headers: [("host", "other.example")] }))
		== "POST /a/.. HTTP/1.1\r\nAccept-Encoding: identity\r\nContent-Length: 0\r\nConnection: close\r\nhost: other.example\r\n\r\n"

expect
	Str.from_utf8_lossy(encode(8080, { method: "GET", path: "/", body: "", headers: [] }))
		== "GET / HTTP/1.1\r\nHost: 127.0.0.1:8080\r\nAccept-Encoding: identity\r\nConnection: close\r\n\r\n"

expect Client.quote("café ?#") == "caf%C3%A9%20%3F%23"
expect Client.quote("a/b") == "a%2Fb"
expect Client.form([("author", "  Sam  "), ("message", "<b>Hello & welcome</b>")]) == "author=++Sam++&message=%3Cb%3EHello+%26+welcome%3C%2Fb%3E"
