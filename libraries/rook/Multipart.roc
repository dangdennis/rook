import Text
import http.Header
import MediaType
import Req
import Uri

## A parser for `multipart/form-data` bodies (RFC 7578), which browsers send for forms
## with a file input.
##
## ```roc
## upload! = |req, ctx| {
##     parts = Multipart.parse_req(req) ? |_| BadRequest("expected a multipart form")
##     input = upload_form.decode(Multipart.fields(parts)) ? Invalid
##     avatar = Multipart.file(parts, "avatar") ? |_| Invalid([("avatar", "is required")])
##     name = avatar.filename() ? |_| Invalid([("avatar", "has no file name")])
##     Storage.save!(ctx.store, name.safe(), avatar.content_type().safe().to_str(), avatar.data())?
##     Ok(Res.redirect("/profile"))
## }
## ```
##
## The client chooses a part's file name and media type. `filename` and `content_type`
## give types whose `safe` methods make a value you can use as a path segment or serve
## back; `as_sent` is for display or logs only.
##
## A form without files does not need this module: read it with `Body.form`.
##
## File contents are never decoded as text, and parsing takes time proportional to the
## body. Lines must end in CRLF. Nested `multipart/mixed` parts come back as one part.
Multipart :: [].{

	Part :: {
		name : Str,
		filename : Try(Str, [Missing]),
		content_type : Str,
		headers : List(Header),
		data : List(U8),
	}.{

		name : Part -> Str
		name = |part| part.name

		## The file name the client sent, or `Missing` for a text field.
		filename : Part -> Try(UploadName, [Missing])
		filename = |part| part.filename.map_ok(|sent| UploadName.{ sent })

		## The part's `Content-Type`, or `text/plain` when it has none.
		content_type : Part -> UploadType
		content_type = |part| UploadType.{ sent: part.content_type }

		headers : Part -> List(Header)
		headers = |part| part.headers

		data : Part -> List(U8)
		data = |part| part.data

		is_eq : Part, Part -> Bool
		is_eq = |a, b|
			a.name == b.name
				and a.filename == b.filename
				and a.content_type == b.content_type
				and a.headers == b.headers
				and a.data == b.data
	}

	## A file name that the client chose, such as `../../etc/passwd`.
	UploadName :: { sent : Str }.{

		## The name as a path segment; see `safe_filename`.
		safe : UploadName -> Str
		safe = |name| safe_filename(name.sent)

		## For display or logs, never as a path.
		as_sent : UploadName -> Str
		as_sent = |name| name.sent

		is_eq : UploadName, UploadName -> Bool
		is_eq = |a, b| a.sent == b.sent
	}

	## A media type that the client chose. Serving a file back with it could run a
	## script on your site.
	UploadType :: { sent : Str }.{

		## The media type if browsers show it without running scripts (common image,
		## audio and video types, PDF, plain text and CSV), otherwise
		## `application/octet-stream`. SVG is not safe. Serve uploads with
		## `X-Content-Type-Options: nosniff` too.
		safe : UploadType -> MediaType
		safe = |media|
			match MediaType.from_header(media.sent) {
				Ok(sent) if List.contains(inert_types, sent) => sent
				_ => "application/octet-stream"
			}

		## Never serve a file with this.
		as_sent : UploadType -> Str
		as_sent = |media| media.sent

		is_eq : UploadType, UploadType -> Bool
		is_eq = |a, b| a.sent == b.sent
	}

	## Parse a body by its full `Content-Type`. Boundaries are limited to 70 bytes and
	## bodies to 1,000 parts.
	parse : Str, List(U8) -> Try(List(Part), [NotMultipart, MissingBoundary, Malformed(Str)])
	parse = |content_type, body| {
		boundary = boundary_of(content_type)?
		parse_body(boundary, body)
	}

	parse_req : Req -> Try(List(Part), [NotMultipart, MissingBoundary, Malformed(Str)])
	parse_req = |req|
		match req.header("Content-Type") {
			Ok(content_type) => parse(content_type, req.body())
			Err(_) => Err(NotMultipart)
		}

	## The text fields in order. Invalid UTF-8 becomes U+FFFD.
	fields : List(Part) -> List((Str, Str))
	fields = |parts|
		parts
			.keep_if(|part| part.filename.is_err())
			.map(|part| (part.name, Str.from_utf8_lossy(part.data)))

	## The parts with a file name.
	files : List(Part) -> List(Part)
	files = |parts|
		parts.keep_if(
			|part|
				match part.filename {
					Ok(filename) => !filename.is_empty()
					Err(_) => Bool.False
				},
		)

	file : List(Part), Str -> Try(Part, [Missing])
	file = |parts, name|
		match files(parts).find_first(|part| part.name == name) {
			Ok(part) => Ok(part)
			Err(_) => Err(Missing)
		}

	## Reduce a client path to a clean basename of at most 255 bytes, or `upload` if
	## nothing is left. Use a unique storage key to avoid collisions.
	safe_filename : Str -> Str
	safe_filename = |filename| {
		last_segment =
			filename.to_utf8()
				.split_if(|byte| byte == '/' or byte == '\\')
				.last()
				?? []
		kept = last_segment.drop_if(is_unsafe_filename_byte)
		cleaned = drop_leading_dots(Str.from_utf8_lossy(kept).trim())
		cut = Text.truncate(cleaned, 255)
		if (cut.is_empty()) "upload" else cut
	}

	text_part : { name : Str, value : Str } -> Part
	text_part = |{ name, value }| Part.{
		name,
		filename: Err(Missing),
		content_type: "text/plain",
		headers: [{ name: "Content-Disposition", value: "form-data; name=\"${quote(name)}\"" }],
		data: value.to_utf8(),
	}

	file_part : { name : Str, filename : Str, content_type : Str, data : List(U8) } -> Part
	file_part = |{ name, filename, content_type, data }| Part.{
		name,
		filename: Ok(filename),
		content_type,
		headers: [
			{
				name: "Content-Disposition",
				value: "form-data; name=\"${quote(name)}\"; filename=\"${quote(filename)}\"",
			},
			{ name: "Content-Type", value: content_type },
		],
		data,
	}

	encode : List(Part), Str -> List(U8)
	encode = |parts, boundary| {
		var $out = []
		for part in parts {
			$out = $out.concat("--${boundary}\r\n".to_utf8())
			for header in part.headers {
				$out = $out.concat("${header.name}: ${header.value}\r\n".to_utf8())
			}
			$out = $out.concat("\r\n".to_utf8()).concat(part.data).concat("\r\n".to_utf8())
		}
		$out.concat("--${boundary}--\r\n".to_utf8())
	}

	## A request with these parts and a boundary that none of them contains:
	##
	## ```roc
	## Req.post("/avatar")
	##     |> Multipart.with_parts([
	##         Multipart.text_part({ name: "caption", value: "Me" }),
	##         Multipart.file_part({ name: "avatar", filename: "me.png", content_type: "image/png", data: png_bytes }),
	##     ])
	## ```
	with_parts : Req, List(Part) -> Req
	with_parts = |req, parts| {
		boundary = boundary_for(parts, 0)
		req
			.with_body(encode(parts, boundary))
			.with_header("Content-Type", "multipart/form-data; boundary=${boundary}")
	}
}

MultipartErr : [NotMultipart, MissingBoundary, Malformed(Str)]

inert_types : List(MediaType)
inert_types = [
	"image/png",
	"image/jpeg",
	"image/gif",
	"image/webp",
	"image/avif",
	"image/bmp",
	"audio/mpeg",
	"audio/ogg",
	"audio/wav",
	"audio/webm",
	"video/mp4",
	"video/webm",
	"video/ogg",
	"application/pdf",
	"text/plain",
	"text/csv",
]

Tail : [Close, Next(U64), NotDelimiter]

boundary_of : Str -> Try(Str, MultipartErr)
boundary_of = |content_type| {
	{ params, .. } = parse_header_value(content_type)
	if MediaType.from_header(content_type) != Ok("multipart/form-data") {
		Err(NotMultipart)
	} else {
		match params.find_first(|(key, _)| key == "boundary") {
			Ok((_, boundary)) =>
				if boundary.is_empty() {
					Err(MissingBoundary)
				} else if boundary.count_utf8_bytes() > 70 {
					Err(Malformed("the boundary is longer than 70 characters"))
				} else if boundary.to_utf8().any(|byte| byte < ' ' or byte >= 0x7F) {
					Err(Malformed("the boundary has characters other than printable ASCII"))
				} else {
					Ok(boundary)
				}

			Err(_) => Err(MissingBoundary)
		}
	}
}

parse_header_value : Str -> { kind : Str, params : List((Str, Str)) }
parse_header_value = |text| {
	bytes = text.to_utf8()
	n = bytes.len()
	kind_end =
		match bytes.find_first_index(|byte| byte == ';') {
			Ok(index) => index
			Err(_) => n
		}
	kind = Str.from_utf8_lossy(bytes.take_first(kind_end)).trim().with_ascii_lowercased()
	var $params = []
	var $i = kind_end + 1
	while $i < n {
		name_start = $i
		while $i < n and bytes.get($i) != Ok('=') and bytes.get($i) != Ok(';') {
			$i = $i + 1
		}
		key_bytes = bytes.sublist({ start: name_start, len: $i - name_start })
		key = Str.from_utf8_lossy(key_bytes).trim().with_ascii_lowercased()
		if bytes.get($i) == Ok('=') {
			$i = skip_spaces(bytes, $i + 1)
			read =
				if bytes.get($i) == Ok('"') {
					read_quoted(bytes, $i + 1)
				} else {
					read_token(bytes, $i)
				}
			if !key.is_empty() {
				$params = $params.append((key, read.value))
			}
			$i = read.next
		}
		while $i < n and bytes.get($i) != Ok(';') {
			$i = $i + 1
		}
		$i = $i + 1
	}
	{ kind, params: $params }
}

skip_spaces : List(U8), U64 -> U64
skip_spaces = |bytes, from| {
	var $i = from
	while bytes.get($i) == Ok(' ') or bytes.get($i) == Ok('\t') {
		$i = $i + 1
	}
	$i
}

read_quoted : List(U8), U64 -> { value : Str, next : U64 }
read_quoted = |bytes, from| {
	n = bytes.len()
	var $out = []
	var $i = from
	var $open = True
	while $open and $i < n {
		byte = bytes.get($i) ?? 0
		if byte == '"' {
			$open = False
			$i = $i + 1
		} else if byte == '\\' and $i + 1 < n {
			$out = $out.append(bytes.get($i + 1) ?? 0)
			$i = $i + 2
		} else {
			$out = $out.append(byte)
			$i = $i + 1
		}
	}
	{ value: Str.from_utf8_lossy($out), next: $i }
}

read_token : List(U8), U64 -> { value : Str, next : U64 }
read_token = |bytes, from| {
	n = bytes.len()
	var $i = from
	while $i < n and bytes.get($i) != Ok(';') {
		$i = $i + 1
	}
	{ value: Str.from_utf8_lossy(bytes.sublist({ start: from, len: $i - from })).trim(), next: $i }
}

decode_ext_value : Str -> Try(Str, [Unsupported])
decode_ext_value = |value|
	match value.split_first("'") {
		Ok({ before: charset, after }) =>
			match after.split_first("'") {
				Ok({ after: encoded, .. }) =>
					if charset.caseless_ascii_equals("utf-8") {
						Uri.percent_decode(encoded).map_err(|_| Unsupported)
					} else {
						Err(Unsupported)
					}

				Err(_) => Err(Unsupported)
			}

		Err(_) => Err(Unsupported)
	}

parse_body : Str, List(U8) -> Try(List(Multipart.Part), MultipartErr)
parse_body = |boundary, body|
	if body.all(|byte| byte == ' ' or byte == '\t' or byte == '\r' or byte == '\n') {
		Ok([])
	} else {
		dash_boundary = "--${boundary}".to_utf8()
		delimiter = "\r\n--${boundary}".to_utf8()
		first_tail =
			if body.starts_with(dash_boundary) {
				delimiter_tail(body, dash_boundary.len())
			} else {
				NotDelimiter
			}
		start =
			match first_tail {
				NotDelimiter =>
					match find_delimiter(body, delimiter, 0) {
						Ok({ tail, .. }) => Ok(tail)
						Err(_) => Err(Malformed("the body has no boundary line"))
					}

				found => Ok(found)
			}
		match start {
			Ok(tail) => parse_parts(body, delimiter, tail)
			Err(err) => Err(err)
		}
	}

parse_parts : List(U8), List(U8), Tail -> Try(List(Multipart.Part), MultipartErr)
parse_parts = |body, delimiter, first_tail| {
	var $parts = []
	var $tail = first_tail
	while True {
		content_start =
			match $tail {
				Next(at) => at
				_ => break
			}
		if $parts.len() >= max_parts {
			return Err(Malformed("the form has more than ${max_parts.to_str()} parts"))
		}
		{ start: content_end, tail } = find_delimiter(body, delimiter, content_start)
			? |_| Malformed("the body ends before the closing boundary")
		$parts = $parts.append(parse_part(body, content_start, content_end)?)
		$tail = tail
	}
	Ok($parts)
}

## Keeps a body of many tiny parts from allocating without end.
max_parts : U64
max_parts = 1_000

find_delimiter : List(U8), List(U8), U64 -> Try({ start : U64, tail : Tail }, [NotFound])
find_delimiter = |body, delimiter, from| {
	var $from = from
	var $found = Err(NotFound)
	var $searching = True
	while $searching {
		match index_of(body, delimiter, $from, body.len()) {
			Ok(at) =>
				match delimiter_tail(body, at + delimiter.len()) {
					NotDelimiter => {
						$from = at + 1
					}

					tail => {
						$found = Ok({ start: at, tail })
						$searching = False
					}
				}

			Err(_) => {
				$searching = False
			}
		}
	}
	$found
}

delimiter_tail : List(U8), U64 -> Tail
delimiter_tail = |body, at|
	if body.get(at) == Ok('-') and body.get(at + 1) == Ok('-') {
		Close
	} else {
		after_spaces = skip_spaces(body, at)
		if body.get(after_spaces) == Ok('\r') and body.get(after_spaces + 1) == Ok('\n') {
			Next(after_spaces + 2)
		} else {
			NotDelimiter
		}
	}

index_of : List(U8), List(U8), U64, U64 -> Try(U64, [NotFound])
index_of = |haystack, needle, from, until| {
	m = needle.len()
	first_byte = needle.first() ?? 0
	var $i = from
	var $found = Err(NotFound)
	while $i + m <= until {
		if haystack.get($i) == Ok(first_byte) and matches_at(haystack, needle, $i) {
			$found = Ok($i)
			break
		}
		$i = $i + 1
	}
	$found
}

matches_at : List(U8), List(U8), U64 -> Bool
matches_at = |haystack, needle, at| {
	m = needle.len()
	var $j = 0
	var $same = True
	while $same and $j < m {
		if haystack.get(at + $j) != needle.get($j) {
			$same = False
		}
		$j = $j + 1
	}
	$same
}

parse_part : List(U8), U64, U64 -> Try(Multipart.Part, MultipartErr)
parse_part = |body, start, end| {
	(header_end, data_start) =
		if end >= start + 2 and body.get(start) == Ok('\r') and body.get(start + 1) == Ok('\n') {
			(start, start + 2)
		} else {
			match index_of(body, "\r\n\r\n".to_utf8(), start, end) {
				Ok(at) => (at, at + 4)
				Err(_) => (end, end)
			}
		}
	headers = parse_headers(body.sublist({ start, len: header_end - start }))?
	disposition =
		match headers.find_first(|h| h.name.caseless_ascii_equals("Content-Disposition")) {
			Ok(h) => h.value
			Err(_) => return Err(Malformed("a part has no Content-Disposition header"))
		}
	{ kind, params } = parse_header_value(disposition)
	if kind != "form-data" {
		return Err(Malformed("a part's Content-Disposition is not form-data"))
	}
	name =
		match params.find_first(|(key, _)| key == "name") {
			Ok((_, value)) => value
			Err(_) => return Err(Malformed("a part has no name"))
		}
	plain_filename =
		match params.find_first(|(key, _)| key == "filename") {
			Ok((_, value)) => Ok(value)
			Err(_) => Err(Missing)
		}
	filename =
		match params.find_first(|(key, _)| key == "filename*") {
			Ok((_, value)) =>
				match decode_ext_value(value) {
					Ok(decoded) => Ok(decoded)
					Err(_) => plain_filename
				}

			Err(_) => plain_filename
		}
	content_type =
		match headers.find_first(|h| h.name.caseless_ascii_equals("Content-Type")) {
			Ok(h) => h.value
			Err(_) => "text/plain"
		}
	Ok(
		Multipart.Part.{
			name,
			filename,
			content_type,
			headers,
			data: body.sublist({ start: data_start, len: end - data_start }),
		},
	)
}

parse_headers : List(U8) -> Try(List(Header), MultipartErr)
parse_headers = |bytes| {
	var $headers = []
	var $name = ""
	var $pieces = []
	for line in Str.from_utf8_lossy(bytes).split_on("\r\n") {
		if line.starts_with(" ") or line.starts_with("\t") {
			if $pieces.is_empty() {
				return Err(Malformed("a part's headers start with a continuation line"))
			}
			$pieces = $pieces.append(line.trim())
		} else if !line.is_empty() {
			match line.split_first(":") {
				Ok({ before, after }) => {
					if before.trim().is_empty() {
						return Err(Malformed("a part has a header without a name"))
					}
					if !$pieces.is_empty() {
						folded = Str.join_with($pieces, " ")
						$headers = $headers.append({ name: $name, value: folded })
					}
					$name = before.trim()
					$pieces = [after.trim()]
				}

				Err(_) => return Err(Malformed("a part has a header line without a colon"))
			}
		}
	}
	if $pieces.is_empty() {
		Ok($headers)
	} else {
		Ok($headers.append({ name: $name, value: Str.join_with($pieces, " ") }))
	}
}

## Control bytes and the characters that Windows refuses in a file name.
is_unsafe_filename_byte : U8 -> Bool
is_unsafe_filename_byte = |byte|
	byte < ' ' or byte == 0x7F or List.contains(['<', '>', ':', '"', '|', '?', '*'], byte)

quote : Str -> Str
quote = |text|
	text
		.replace_each("\\", "\\\\")
		.replace_each("\"", "\\\"")
		.replace_each("\r", "%0D")
		.replace_each("\n", "%0A")

boundary_for : List(Multipart.Part), U64 -> Str
boundary_for = |parts, attempt| {
	base = "rook-form-boundary-4f9c2a7e"
	candidate = if (attempt == 0) base else "${base}-${attempt.to_str()}"
	delimiter = "\r\n--${candidate}".to_utf8()
	if parts.any(|part| contains_bytes("\r\n".to_utf8().concat(part.data), delimiter)) {
		boundary_for(parts, attempt + 1)
	} else {
		candidate
	}
}

drop_leading_dots : Str -> Str
drop_leading_dots = |text| {
	bytes = text.to_utf8()
	dots = bytes.find_first_index(|byte| byte != '.') ?? bytes.len()
	Str.from_utf8_lossy(bytes.drop_first(dots))
}

contains_bytes : List(U8), List(U8) -> Bool
contains_bytes = |haystack, needle| index_of(haystack, needle, 0, haystack.len()).is_ok()

crlf : List(Str) -> List(U8)
crlf = |lines| Str.join_with(lines, "\r\n").to_utf8()

form_data : Str
form_data = "multipart/form-data; boundary=XyZ"

expect {
	body = crlf([
		"--XyZ",
		"Content-Disposition: form-data; name=\"title\"",
		"",
		"Hello, world",
		"--XyZ",
		"Content-Disposition: form-data; name=\"avatar\"; filename=\"me.png\"",
		"Content-Type: image/png",
		"",
		"PNG\u(0)\u(1)",
		"--XyZ--",
		"",
	])
	match Multipart.parse(form_data, body) {
		Ok([title, avatar]) =>
			title.name == "title"
				and title.filename == Err(Missing)
				and title.content_type == "text/plain"
				and title.data == "Hello, world".to_utf8()
				and avatar.name == "avatar"
				and avatar.filename == Ok("me.png")
				and avatar.content_type == "image/png"
				and avatar.data == [0x50, 0x4E, 0x47, 0, 1]
				and avatar.headers == [{ name: "Content-Disposition", value: "form-data; name=\"avatar\"; filename=\"me.png\"" }, { name: "Content-Type", value: "image/png" }]

		_ => Bool.False
	}
}

expect Multipart.parse("application/x-www-form-urlencoded", []) == Err(NotMultipart)
expect Multipart.parse("", []) == Err(NotMultipart)
expect Multipart.parse("multipart/mixed; boundary=a", []) == Err(NotMultipart)
expect Multipart.parse("multipart/form-data", []) == Err(MissingBoundary)
expect Multipart.parse("multipart/form-data; boundary=", []) == Err(MissingBoundary)
expect Multipart.parse("multipart/form-data; boundary=\"\"", []) == Err(MissingBoundary)
expect Multipart.parse("multipart/form-data; charset=utf-8", []) == Err(MissingBoundary)
expect Multipart.parse("multipart/form-data; boundary=${Str.repeat("a", 71)}", []) == Err(Malformed("the boundary is longer than 70 characters"))
expect Multipart.parse("multipart/form-data; boundary=${Str.repeat("a", 70)}", []) == Ok([])
expect Multipart.parse("multipart/form-data; boundary=a\u(7)b", []) == Err(Malformed("the boundary has characters other than printable ASCII"))
expect Multipart.parse(form_data, []) == Ok([])
expect Multipart.parse(form_data, "\r\n".to_utf8()) == Ok([])
expect Multipart.parse(form_data, crlf(["--XyZ--", ""])) == Ok([])
expect parse_header_value("Multipart/Form-Data;BOUNDARY=\"a;b\\\"c\" ; x = y ;; z") == { kind: "multipart/form-data", params: [("boundary", "a;b\"c"), ("x", "y")] }
expect parse_header_value("form-data; name=\"unterminated") == { kind: "form-data", params: [("name", "unterminated")] }

expect {
	body = crlf([
		"This is the preamble.",
		"--a b:c",
		"Content-Disposition: form-data; name=n",
		"",
		"v",
		"--a b:c--",
		"This is the epilogue.",
	])
	Multipart.parse("Multipart/Form-Data; boundary=\"a b:c\"", body).map_ok(Multipart.fields) == Ok([("n", "v")])
}

expect {
	body = crlf([
		"--XyZ  ",
		"content-disposition: Form-Data;",
		"\tname=\"folded\"",
		"",
		"ok",
		"--XyZ--",
	])
	Multipart.parse(form_data, body).map_ok(Multipart.fields) == Ok([("folded", "ok")])
}

expect {
	data = "a--XyZ\r\n--XyZX\r\n--XyZ-\r\n --XyZ\r\nend\r\n\r\n--Xy"
	body = crlf([
		"--XyZ",
		"Content-Disposition: form-data; name=\"f\"; filename=\"b.bin\"",
		"Content-Type: application/octet-stream",
		"",
		"${data}",
		"--XyZ--",
	])
	match Multipart.parse(form_data, body) {
		Ok([part]) => part.data == data.to_utf8() and part.filename == Ok("b.bin")
		_ => Bool.False
	}
}

expect {
	body = crlf([
		"--XyZ",
		"Content-Disposition: form-data; name=\"empty\"",
		"",
		"",
		"--XyZ",
		"Content-Disposition: form-data; name=\"nofile\"; filename=\"\"",
		"Content-Type: application/octet-stream",
		"",
		"",
		"--XyZ",
		"Content-Disposition: form-data; name=\"lines\"",
		"",
		"one",
		"two",
		"",
		"--XyZ--",
	])
	match Multipart.parse(form_data, body) {
		Ok(parts) =>
			Multipart.fields(parts) == [("empty", ""), ("lines", "one\r\ntwo\r\n")]
				and Multipart.files(parts) == []
				and Multipart.file(parts, "nofile") == Err(Missing)
				and parts.len() == 3

		Err(_) => Bool.False
	}
}

expect {
	folded = crlf(["--XyZ", "Content-Disposition: form-data;", " name=\"a\";", "\tfilename=\"f.txt\"", "X-Empty:", "  more", "", "v", "--XyZ--"])
	long = "--XyZ\r\nContent-Disposition: form-data; name=\"b\"\r\nX-Long: start${Str.repeat("\r\n x", 100_000)}\r\n\r\nv\r\n--XyZ--".to_utf8()
	match (Multipart.parse(form_data, folded), Multipart.parse(form_data, long)) {
		(Ok([part]), Ok([long_part])) =>
			part.headers == [{ name: "Content-Disposition", value: "form-data; name=\"a\"; filename=\"f.txt\"" }, { name: "X-Empty", value: " more" }]
				and part.filename == Ok("f.txt")
				and long_part.name == "b"
				and long_part.headers.map(|h| (h.name, h.value.count_utf8_bytes())) == [("Content-Disposition", 19), ("X-Long", 5 + 2 * 100_000)]

		_ => Bool.False
	}
}

expect {
	body = crlf(["--XyZ", "Content-Disposition: form-data; name=\"a\"", "--XyZ--"])
	Multipart.parse(form_data, body).map_ok(Multipart.fields) == Ok([("a", "")])
}

expect {
	body = crlf([
		"--XyZ",
		"Content-Disposition: form-data; name=\"doc\"; filename=\"rates.txt\"; filename*=UTF-8''%E2%82%AC%20rates.txt",
		"",
		"x",
		"--XyZ",
		"Content-Disposition: form-data; name=\"other\"; filename=\"fallback.txt\"; filename*=ISO-8859-1''%A3.txt",
		"",
		"y",
		"--XyZ",
		"Content-Disposition: form-data; name=\"q\\\"uote;d\"; filename=\"naïve résumé.pdf\"",
		"",
		"z",
		"--XyZ--",
	])
	match Multipart.parse(form_data, body) {
		Ok([doc, other, quoted]) =>
			doc.filename == Ok("€ rates.txt")
				and other.filename == Ok("fallback.txt")
				and quoted.name == "q\"uote;d"
				and quoted.filename == Ok("naïve résumé.pdf")

		_ => Bool.False
	}
}

expect {
	body =
		crlf(["--XyZ", "Content-Disposition: form-data; name=\"tag\"", "", "a", "--XyZ", "Content-Disposition: form-data; name=\"tag\"", "", ""])
			.concat([0xFF, 'b'])
			.concat(crlf(["", "--XyZ--"]))
	Multipart.parse(form_data, body).map_ok(Multipart.fields) == Ok([("tag", "a"), ("tag", "\u(FFFD)b")])
}

expect Multipart.parse(form_data, "no boundary here".to_utf8()) == Err(Malformed("the body has no boundary line"))
expect Multipart.parse(form_data, crlf(["--XyZ", "Content-Disposition: form-data; name=\"a\"", "", "truncated"])) == Err(Malformed("the body ends before the closing boundary"))
expect Multipart.parse(form_data, crlf(["--XyZ", "Content-Disposition: form-data; name=\"a\"", "", "x", "--XyZ"])) == Err(Malformed("the body ends before the closing boundary"))
expect Multipart.parse(form_data, crlf(["--XyZ", "Content-Type: text/plain", "", "x", "--XyZ--"])) == Err(Malformed("a part has no Content-Disposition header"))
expect Multipart.parse(form_data, crlf(["--XyZ", "Content-Disposition: attachment; name=\"a\"", "", "x", "--XyZ--"])) == Err(Malformed("a part's Content-Disposition is not form-data"))
expect Multipart.parse(form_data, crlf(["--XyZ", "Content-Disposition: form-data; filename=\"a\"", "", "x", "--XyZ--"])) == Err(Malformed("a part has no name"))
expect Multipart.parse(form_data, crlf(["--XyZ", "garbage", "", "x", "--XyZ--"])) == Err(Malformed("a part has a header line without a colon"))
expect Multipart.parse(form_data, crlf(["--XyZ", ": no name", "", "x", "--XyZ--"])) == Err(Malformed("a part has a header without a name"))
expect Multipart.parse(form_data, crlf(["--XyZ", " folded", "", "x", "--XyZ--"])) == Err(Malformed("a part's headers start with a continuation line"))
expect Multipart.parse(form_data, crlf(["--XyZ", "", "no headers", "--XyZ--"])) == Err(Malformed("a part has no Content-Disposition header"))
expect Multipart.parse(form_data, crlf(["--XyZ", "--XyZ--"])) == Err(Malformed("the body ends before the closing boundary"))
expect Multipart.parse(form_data, crlf(["--XyZ", "", "--XyZ--"])) == Err(Malformed("a part has no Content-Disposition header"))
expect Multipart.parse(form_data, "--XyZ\nContent-Disposition: form-data; name=\"a\"\n\nx\n--XyZ--\n".to_utf8()) == Err(Malformed("the body has no boundary line"))

expect Multipart.parse_req(Req.post("/")) == Err(NotMultipart)
expect Multipart.parse_req(Req.post("/").with_form([("a", "1")])) == Err(NotMultipart)

expect {
	parts = [
		Multipart.text_part({ name: "title", value: "Hi \"there\"\r\nInjected: header" }),
		Multipart.text_part({ name: "emoji", value: "👍 ünïcode" }),
		Multipart.file_part({ name: "avatar", filename: "me\\you.png", content_type: "image/png", data: [0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n', 0] }),
		Multipart.file_part({ name: "notes", filename: "", content_type: "application/octet-stream", data: [] }),
	]
	req = Req.post("/upload") |> Multipart.with_parts(parts)
	match Multipart.parse_req(req) {
		Ok(parsed) =>
			parsed == parts
				and Multipart.fields(parsed) == [("title", "Hi \"there\"\r\nInjected: header"), ("emoji", "👍 ünïcode")]
				and Multipart.files(parsed).map(|p| p.name) == ["avatar"]
				and Multipart.file(parsed, "avatar").map_ok(|p| p.filename) == Ok(Ok("me\\you.png"))

		Err(_) => Bool.False
	}
}

expect {
	req = Req.post("/") |> Multipart.with_parts([Multipart.text_part({ name: "a\r\nContent-Type: text/html", value: "x" })])
	match Multipart.parse_req(req) {
		Ok([part]) => part.name == "a%0D%0AContent-Type: text/html" and part.content_type == "text/plain"
		_ => Bool.False
	}
}

expect {
	clash = "\r\n--rook-form-boundary-4f9c2a7e--\r\n"
	req = Req.post("/") |> Multipart.with_parts([Multipart.text_part({ name: "a", value: clash }), Multipart.text_part({ name: "b", value: "--rook-form-boundary-4f9c2a7e-1" })])
	Multipart.parse_req(req).map_ok(Multipart.fields) == Ok([("a", clash), ("b", "--rook-form-boundary-4f9c2a7e-1")])
		and req.header("Content-Type") == Ok("multipart/form-data; boundary=rook-form-boundary-4f9c2a7e-2")
}

expect Multipart.encode([Multipart.text_part({ name: "a", value: "1" })], "B") == crlf(["--B", "Content-Disposition: form-data; name=\"a\"", "", "1", "--B--", ""])
expect Multipart.encode([], "B") == crlf(["--B--", ""])

expect {
	big = List.repeat('\r', 200000).concat("\r\n--XyZ".to_utf8()).concat(List.repeat('-', 1000))
	parts = List.repeat(Multipart.text_part({ name: "n", value: "v" }), 999).append(Multipart.file_part({ name: "big", filename: "big.bin", content_type: "application/octet-stream", data: big }))
	req = Req.post("/") |> Multipart.with_parts(parts)
	match Multipart.parse_req(req) {
		Ok(parsed) => parsed.len() == 1000 and Multipart.file(parsed, "big").map_ok(|p| p.data) == Ok(big)
		Err(_) => Bool.False
	}
}

expect Multipart.safe_filename("../../etc/passwd") == "passwd"
expect Multipart.safe_filename("C:\\Users\\me\\a.png") == "a.png"
expect Multipart.safe_filename("..") == "upload"
expect Multipart.safe_filename(".htaccess") == "htaccess"
expect Multipart.safe_filename("") == "upload"
expect Multipart.safe_filename("dir/") == "upload"
expect Multipart.safe_filename("a\u(0)b<c>:d\"e|f?g*h\r\n.txt") == "abcdefgh.txt"
expect Multipart.safe_filename(" résumé 2024.pdf ") == "résumé 2024.pdf"
expect Multipart.safe_filename("${Str.repeat("é", 200)}.txt") == Str.repeat("é", 127)
expect Multipart.safe_filename("${Str.repeat("a", 300)}.txt").count_utf8_bytes() == 255

expect {
	parts = [
		Multipart.text_part({ name: "caption", value: "Me" }),
		Multipart.file_part({ name: "avatar", filename: "../../etc/passwd", content_type: "text/html; charset=utf-8", data: [1, 2] }),
	]
	match Multipart.parse_req(Req.post("/") |> Multipart.with_parts(parts)) {
		Ok([caption, avatar]) =>
			caption.name() == "caption"
				and caption.filename().is_err()
				and caption.data() == "Me".to_utf8()
				and avatar.name() == "avatar"
				and avatar.filename().map_ok(|name| name.safe()) == Ok("passwd")
				and avatar.filename().map_ok(|name| name.as_sent()) == Ok("../../etc/passwd")
				and avatar.content_type().safe() == "application/octet-stream"
				and avatar.content_type().as_sent() == "text/html; charset=utf-8"
				and avatar.data() == [1, 2]
				and avatar.headers().len() == 2

		_ => Bool.False
	}
}

expect {
	media = |sent| Multipart.file_part({ name: "f", filename: "f", content_type: sent, data: [] }).content_type().safe()
	media("IMAGE/PNG; name=x") == "image/png"
		and media(" image/jpeg ") == "image/jpeg"
		and media("application/pdf") == "application/pdf"
		and media("text/plain;charset=utf-8") == "text/plain"
		and ["image/svg+xml", "text/html", "application/xhtml+xml", "text/xml", "application/javascript", "text/javascript", "", "image/png, text/html", "multipart/mixed", "image/*", "image/png/x"].all(|sent| media(sent) == "application/octet-stream")
}

expect {
	safe = |sent| Multipart.file_part({ name: "f", filename: sent, content_type: "text/plain", data: [] }).filename().map_ok(|name| name.safe())
	["..", "...", "./", "/", "\\"].all(|sent| safe(sent) == Ok("upload")) and safe("a\u(0)") == Ok("a")
}

expect {
	part = "--b\r\nContent-Disposition: form-data; name=\"x\"\r\n\r\n1\r\n"
	at_limit = Str.repeat(part, 1_000).concat("--b--\r\n").to_utf8()
	over_limit = Str.repeat(part, 1_001).concat("--b--\r\n").to_utf8()
	content_type = "multipart/form-data; boundary=b"
	Multipart.parse(content_type, at_limit).map_ok(|parts| parts.len()) == Ok(1_000)
		and Multipart.parse(content_type, over_limit) == Err(Malformed("the form has more than 1000 parts"))
}
