import http.Method
import http.Request
import http.Response
import rook.Decimal
import rook.Duration
import rook.Instant
import rook.Io
import rook.MediaType
import S3

## The calls to an S3 store, over effects that you supply. Disable redirects in `send!`,
## because the signature binds the request to one host.
##
## ```roc
## io = Io.{
##     send!: |request| Http.send!(request).map_err(|_| Transport),
##     sleep!: |pause| Sleep.millis!(pause.to_millis().to_u64_try() ?? 0),
##     now!: || Instant.from_unix_nanos(UnixTime.now!().nanos_since_epoch()),
## }
## ```
Bucket :: [].{

	## `InvalidResponse`: a required header was missing or malformed. `Empty`: an upload
	## had no bytes. `ReadBack(status)`: after a write answered with `status`, the
	## object did not read back as written.
	Error : [Transport, Rejected(U16), InvalidResponse, Empty, ReadBack(U16)]

	Write : {
		key : S3.Key,
		condition : Condition,
		bytes : List(U8),
		content_type : MediaType,
	}

	## A precondition that makes the store refuse the write if a good object appeared
	## after the check. Only `condition!` makes one, so a write cannot skip it.
	Condition :: { header : S3.Header }.{
		is_eq : Condition, Condition -> Bool
		is_eq = |a, b| a.header == b.header
	}

	## Send a signed call, with up to three attempts for a 429, a 5xx or a transport
	## failure. Any final response is returned as it is.
	send! : Io, S3, S3.Call => Try(Response, [Transport])
	send! = |io, store, call| {
		send_once! = io.send!
		sleep! = io.sleep!
		now! = io.now!
		var $attempt = 0.U64
		while $attempt < 3 {
			match send_once!(S3.request(store, call, now!())) {
				Ok(res) => if res.status() < 500 and res.status() != 429 or $attempt == 2 {
					return Ok(res)
				}
				Err(_) => if $attempt == 2 {
					return Err(Transport)
				}
			}
			$attempt = $attempt + 1
			sleep!(Duration.millis(250).times($attempt.to_i64_wrap()))
		}
		Err(Transport)
	}

	## Visit every key under `prefix`, page by page, until `visit!` fails. A store that
	## repeats a continuation token is an error instead of an endless loop.
	each_key! : Io, S3, Str, (S3.Key => Try({}, err)) => Try({}, [Storage(Error), Visit(err)])
	each_key! = |io, store, prefix, visit!| {
		var $after = Start
		var $seen = Set.empty()
		while True {
			listing = { method: GET, target: Listing({ prefix, after: $after }), headers: [], body: [] }
			res = send!(io, store, listing) ? |_| Storage(Transport)
			if res.status() != 200 {
				return Err(Storage(Rejected(res.status())))
			}
			xml = Str.from_utf8(res.body()) ? |_| Storage(InvalidResponse)
			page = S3.list_page(xml) ? |_| Storage(InvalidResponse)
			for listed in page.keys {
				visit!(S3.trusted_key(listed)) ? |e| Visit(e)
			}
			match page.next {
				Done => {
					break
				}
				More(next) => {
					if $seen.contains(next) {
						return Err(Storage(InvalidResponse))
					}
					$seen = $seen.insert(next)
					$after = After(next)
				}
			}
		}
		Ok({})
	}

	## Decide how to write `key` without destroying a good object. A missing object may
	## be created, an empty one replaced only while it is still that empty object, and
	## one with bytes is kept.
	condition! : Io, S3, S3.Key => Try([Keep(U64), Write(Condition)], Error)
	condition! = |io, store, object| {
		head = send!(io, store, object_call(HEAD, object))?
		match head.status() {
			404 => Ok(Write(Condition.{ header: IfNoneMatch("*") }))
			200 => {
				length = content_length(head)?
				if length > 0 {
					Ok(Keep(length))
				} else {
					etag = header(head, "etag") ? |_| InvalidResponse
					Ok(Write(Condition.{ header: IfMatch(etag) }))
				}
			}
			status => Err(Rejected(status))
		}
	}

	## Write `bytes` under the precondition from `condition!`, then read them back.
	## Success means the store now returns exactly these bytes, whatever the PUT
	## answered.
	restore! : Io, S3, Write => Try({}, Error)
	restore! = |io, store, write| {
		if write.bytes.is_empty() {
			return Err(Empty)
		}
		put = send!(io, store, put_call(write))
		get = send!(io, store, object_call(GET, write.key))?
		if get.status() == 200 and get.body() == write.bytes {
			return Ok({})
		}
		match put {
			Ok(res) => Err(ReadBack(res.status()))
			Err(_) => Err(Transport)
		}
	}

	## Copy an object on the store's side under the precondition from `condition!`, then
	## check it. Success means `to` now has the length and ETag of `from`, whatever the
	## store answered.
	copy! : Io, S3, { from : S3.Key, to : S3.Key, condition : Condition } => Try({}, Error)
	copy! = |io, store, { from, to, condition }| {
		source = send!(io, store, object_call(HEAD, from))?
		if source.status() != 200 {
			return Err(Rejected(source.status()))
		}
		expected = stored(source) ? |_| InvalidResponse
		if expected.length == 0 {
			return Err(Empty)
		}
		put = send!(io, store, copy_call({ from, to, condition }))
		copied = send!(io, store, object_call(HEAD, to))?
		if copied.status() == 200 and stored(copied) == Ok(expected) {
			return Ok({})
		}
		match put {
			Ok(res) => Err(ReadBack(res.status()))
			Err(_) => Err(Transport)
		}
	}

	header : Response, Str -> Try(Str, [Missing])
	header = |res, name| {
		found = res.headers().find_first(|h| h.name.caseless_ascii_equals(name))
		found.map_ok(|h| h.value).map_err(|_| Missing)
	}

	content_length : Response -> Try(U64, [InvalidResponse])
	content_length = |res| {
		text = header(res, "content-length") ? |_| InvalidResponse
		Decimal.u64(text).map_err(|_| InvalidResponse)
	}

	object_call : Method, S3.Key -> S3.Call
	object_call = |method, object| { method, target: Object(object), headers: [], body: [] }

	describe : Error -> Str
	describe = |error| match error {
		Transport => "Storage transport failed"
		Rejected(status) => "Storage answered HTTP ${status.to_str()}"
		InvalidResponse => "Invalid storage response"
		Empty => "Empty upload"
		ReadBack(status) => "Object read-back failed after PUT HTTP ${status.to_str()}"
	}
}

put_call : Bucket.Write -> S3.Call
put_call = |{ key, condition, bytes, content_type }| {
	{ method: PUT, target: Object(key), headers: [condition.header, ContentType(content_type)], body: bytes }
}

stored : Response -> Try({ length : U64, etag : Str }, [InvalidResponse])
stored = |res| {
	length = Bucket.content_length(res)?
	etag = Bucket.header(res, "etag") ? |_| InvalidResponse
	Ok({ length, etag })
}

copy_call : { from : S3.Key, to : S3.Key, condition : Condition } -> S3.Call
copy_call = |{ from, to, condition }| {
	{ method: PUT, target: Object(to), headers: [condition.header, CopySource(from)], body: [] }
}

expect copy_call({ from: "_staging/r/1.png", to: "series/0001/001.png", condition: Condition.{ header: IfNoneMatch("*") } }).headers == [IfNoneMatch("*"), CopySource("_staging/r/1.png")]

expect {
	call = put_call({ key: "series/0001/001.png", condition: Condition.{ header: IfNoneMatch("*") }, bytes: [1, 2], content_type: "image/png" })
	call.target == Object("series/0001/001.png") and call.headers == [IfNoneMatch("*"), ContentType("image/png")] and call.body == [1, 2]
}

expect Bucket.describe(InvalidResponse) == "Invalid storage response" and Bucket.describe(Rejected(403)) == "Storage answered HTTP 403"
