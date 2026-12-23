import rook.Codec
import rook.Duration
import rook.Instant
import rook.MediaType
import rook.Origin
import rook.Res
import rook.Uri
import http.Request
import http.Method

## An S3-compatible bucket and the pure half of its protocol: presigned URLs, signed
## requests and listing pages (AWS Signature V4, path-style addressing). `Bucket` adds
## the calls.
S3 :: {
	origin : Str,
	host : Str,
	bucket : Str,
	region : Str,
	credentials : Credentials,
}.{
	Credentials :: { access : Str, key : List(U8) }.{
		to_inspect : Credentials -> Str
		to_inspect = |_| "S3.Credentials(<redacted>)"
	}

	Settings : {
		endpoint : Origin,
		bucket : Str,
		region : Str,
		access_key : Str,
		secret_key : Str,
	}

	## `endpoint` is the store's origin: HTTPS, except for a numeric loopback emulator.
	## The other settings must not be empty.
	new : Settings -> Try(S3, [InvalidStorage])
	new = |{ endpoint, bucket, region, access_key, secret_key }| {
		base = endpoint.to_str()
		local = endpoint.host() == "127.0.0.1" or endpoint.host() == "[::1]"
		if endpoint.scheme() != "https" and !(local and endpoint.scheme() == "http") {
			return Err(InvalidStorage)
		}
		host = base.drop_prefix("https://").drop_prefix("http://")
		names_missing = bucket.is_empty() or region.is_empty()
		keys_missing = access_key.trim().is_empty() or secret_key.trim().is_empty()
		if host == base or names_missing or keys_missing {
			return Err(InvalidStorage)
		}
		# SigV4 derives every signing key from "AWS4" and the secret.
		signing = "AWS4".concat(secret_key).to_utf8()
		Ok(S3.{ origin: base, host, bucket, region, credentials: Credentials.{ access: access_key, key: signing } })
	}

	## Reads `PREFIX_ACCESS_KEY` and `PREFIX_SECRET_KEY`, and optionally
	## `PREFIX_ENDPOINT`, `PREFIX_BUCKET` and `PREFIX_REGION`, which default to these
	## values.
	Defaults : { env_prefix : Str, endpoint : Origin, bucket : Str, region : Str }

	## A bucket from the environment, read with the platform's `read!`. Values are
	## trimmed, because a pasted newline breaks every signature, and an empty value
	## counts as not set. The error is a sentence that names the variable.
	from_settings! : Defaults, (Str => Try(Str, _)) => Try(S3, Str)
	from_settings! = |defaults, read!| {
		prefix = defaults.env_prefix
		setting! = |name| match read!("${prefix}_${name}") {
			Ok(value) if !value.trim().is_empty() => Ok(value.trim())
			_ => Err(Missing)
		}
		access_key = setting!("ACCESS_KEY") ? |_| "${prefix}_ACCESS_KEY is not set"
		secret_key = setting!("SECRET_KEY") ? |_| "${prefix}_SECRET_KEY is not set"
		invalid = "${prefix}_ENDPOINT must be an origin such as ${defaults.endpoint.to_str()}"
		endpoint = match setting!("ENDPOINT") {
			Ok(text) => Origin.parse(text) ? |_| invalid
			Err(Missing) => defaults.endpoint
		}
		bucket = setting!("BUCKET") ?? defaults.bucket
		region = setting!("REGION") ?? defaults.region
		S3.new({ endpoint, bucket, region, access_key, secret_key }).map_err(|_| invalid)
	}

	## The store's origin, for example for a content security policy.
	origin : S3 -> Str
	origin = |store| store.origin

	## An object key: `/`-separated parts, none empty, `.` or `..`, with no control
	## bytes. Literals are checked at compile time. Use `key` for a value from a
	## request, and `trusted_key` for one that the program wrote.
	Key :: Str.{
		from_quote : Str -> Try(Key, [BadQuotedBytes(Str)])
		from_quote = |raw|
			if safe(raw, raw.split_on("/").len()) {
				Ok(Key.(raw))
			} else {
				Err(BadQuotedBytes(unsafe_key_message))
			}

		to_str : Key -> Str
		to_str = |Key.(raw)| raw

		is_eq : Key, Key -> Bool
		is_eq = |Key.(a), Key.(b)| a == b

		to_inspect : Key -> Str
		to_inspect = |Key.(raw)| "Key(${Str.inspect(raw)})"
	}

	## A key from a source the program does not control, with exactly `depth` parts.
	key : Str, U64 -> Try(Key, [UnsafeKey])
	key = |raw, depth| if (safe(raw, depth)) Ok(Key.(raw)) else Err(UnsafeKey)

	## A key with no check, for a value from the program or the bucket's own listing.
	## Never give it a value from a request.
	trusted_key : Str -> Key
	trusted_key = |raw| Key.(raw)

	## A signer of GET URLs issued `at` and valid for `expires`, from 1 second to 7
	## days. Use one signer for many keys. Round `at` down, to the hour, say, so that
	## repeated page views give the same URL and the browser cache works.
	presign_get : S3, GetUrls -> Try(Signer, [InvalidExpiry])
	presign_get = |store, { at, expires, response_cache_control }| {
		cache = match response_cache_control {
			AsStored => []
			Override(value) => [("response-cache-control", value)]
		}
		p = presigning(store, at, expires, cache)?
		Ok(Signer.{ origin: store.origin, host: store.host, presigning: p })
	}

	## `Override(value)` makes the store answer with that `Cache-Control`; `AsStored`
	## keeps the object's own.
	GetUrls : {
		at : Instant,
		expires : Duration,
		response_cache_control : [AsStored, Override(Str)],
	}

	## A URL that lets whoever holds it PUT one object until it expires, with no other
	## credentials. The uploader picks the body and its `Content-Type`.
	presign_put : S3, Key, { at : Instant, expires : Duration } -> Try(Str, [InvalidExpiry])
	presign_put = |store, object, { at, expires }| {
		p = presigning(store, at, expires, [])?
		Ok(presigned_url(store, "PUT", p, object))
	}

	## Signs GET URLs for one time and lifetime. `Str.inspect` hides the signing key.
	Signer :: { origin : Str, host : Str, presigning : Presigning }.{

		## The signed GET URL of `object`.
		url : Signer, Key -> Str
		url = |signer, object| {
			store = { origin: signer.origin, host: signer.host }
			presigned_url(store, "GET", signer.presigning, object)
		}

		## Redirect to the signed URL with `Referrer-Policy: no-referrer`, so the store
		## does not learn the address of the page. Prefer it to `Res.redirect_external`.
		redirect : Signer, Key -> Res
		redirect = |signer, object| {
			Res.redirect_external(url(signer, object)).set_header("Referrer-Policy", "no-referrer")
		}

		to_inspect : Signer -> Str
		to_inspect = |_| "S3.Signer(<redacted>)"
	}

	## What one call sends to the bucket, a page of its listing or an object. Pass each
	## header name once.
	Call : {
		method : Method,
		target : [Bucket, Listing(Listing), Object(Key)],
		headers : List(Header),
		body : List(U8),
	}

	## One page of the keys that start with `prefix`.
	Listing : { prefix : Str, after : [Start, After(Str)] }

	## A header that the signature covers. A `ContentType` has no parameters.
	## `CopySource` makes a PUT copy another object of the same bucket.
	Header : [
		ContentType(MediaType),
		IfMatch(Str),
		IfNoneMatch(Str),
		Range(Str),
		CopySource(Key),
	]

	request : S3, Call, Instant -> Request
	request = |store, call, at| {
		{ day, stamp } = timestamp(at)
		scope = "${day}/${store.region}/s3/aws4_request"
		bucket_path = "/".concat(Uri.percent_encode(store.bucket))
		(path, query) = match call.target {
			Bucket => (bucket_path, "")
			Listing(listing) => (bucket_path, list_query(listing))
			Object(object) => (bucket_path.concat("/").concat(encode_key(object.to_str())), "")
		}
		hash = Codec.sha256_hex(call.body)
		fixed = [("host", store.host), ("x-amz-content-sha256", hash), ("x-amz-date", stamp)]
		headers = call.headers.map(|header| header_field(store.bucket, header)).concat(fixed)
		pairs = Dict.from_list(headers)
		# SigV4 signs the headers sorted by name; this list is that order.
		names = signable_headers.keep_if(|name| pairs.contains(name))
		canonical_headers = Str.join_with(names.map(|name| "${name}:${pairs.get(name) ?? ""}\n"), "")
		signed = Str.join_with(names, ";")
		canonical = "${call.method.to_str()}\n${path}\n${query}\n${canonical_headers}\n${signed}\n${hash}"
		sig = signature(signing_key(store.credentials.key, day, store.region), stamp, scope, canonical)
		suffix = if (query.is_empty()) "" else "?${query}"
		start = Request.from_method(call.method).with_uri("${store.origin}${path}${suffix}").with_body(call.body)
		credential = "Credential=${store.credentials.access}/${scope}, SignedHeaders=${signed}, Signature=${sig}"
		headers
			.fold(start, |req, (name, v)| req.add_header(name, v))
			.add_header("authorization", "AWS4-HMAC-SHA256 ${credential}")
	}

	Page : { keys : List(Str), next : [More(Str), Done] }

	## Read a ListObjectsV2 page. With `encoding-type=url`, S3 and MinIO encode keys as
	## form data: a space is `+`, and `+` is `%2B`.
	list_page : Str -> Try(Page, [MalformedListing])
	list_page = |xml| {
		if !xml.contains("<ListBucketResult") {
			return Err(MalformedListing)
		}
		var $keys = []
		for part in xml.split_on("<Key>").drop_first(1) {
			tag = part.split_first("</Key>") ? |_| MalformedListing
			listed = Uri.decode_component(tag.before) ? |_| MalformedListing
			$keys = $keys.append(listed)
		}
		if xml.contains("<IsTruncated>false</IsTruncated>") {
			return Ok({ keys: $keys, next: Done })
		}
		start = xml.split_first("<NextContinuationToken>") ? |_| MalformedListing
		token = start.after.split_first("</NextContinuationToken>") ? |_| MalformedListing
		next = token.before.replace_each("&amp;", "&")
		if next.is_empty() {
			return Err(MalformedListing)
		}
		Ok({ keys: $keys, next: More(next) })
	}
}

Presigning : { prefix : Str, query : Str, signing : List(U8), stamp : Str, scope : Str }

presigning : S3, Instant, Duration, List((Str, Str)) -> Try(Presigning, [InvalidExpiry])
presigning = |store, at, expires, extra| {
	lifetime = expires.to_seconds()
	if lifetime < 1 or lifetime > max_expiry_seconds {
		return Err(InvalidExpiry)
	}
	{ day, stamp } = timestamp(at)
	scope = "${day}/${store.region}/s3/aws4_request"
	signed = [
		("X-Amz-Algorithm", "AWS4-HMAC-SHA256"),
		("X-Amz-Credential", "${store.credentials.access}/${scope}"),
		("X-Amz-Date", stamp),
		("X-Amz-Expires", lifetime.to_str()),
		("X-Amz-SignedHeaders", "host"),
	]
	Ok({
		prefix: "/".concat(Uri.percent_encode(store.bucket)).concat("/"),
		query: Uri.build_query(signed.concat(extra)),
		signing: signing_key(store.credentials.key, day, store.region),
		stamp,
		scope,
	})
}

presigned_url : { origin : Str, host : Str, .. }, Str, Presigning, S3.Key -> Str
presigned_url = |store, method, p, object| {
	path = p.prefix.concat(encode_key(object.to_str()))
	canonical = "${method}\n${path}\n${p.query}\nhost:${store.host}\n\nhost\nUNSIGNED-PAYLOAD"
	sig = signature(p.signing, p.stamp, p.scope, canonical)
	"${store.origin}${path}?${p.query}&X-Amz-Signature=${sig}"
}

## In the sorted order that SigV4 wants.
signable_headers : List(Str)
signable_headers = [
	"content-type",
	"host",
	"if-match",
	"if-none-match",
	"range",
	"x-amz-content-sha256",
	"x-amz-copy-source",
	"x-amz-date",
]

unsafe_key_message = "an object key has parts between / that are not empty, . or .., and no control bytes"

max_expiry_seconds : I64
max_expiry_seconds = 604_800

header_field : Str, S3.Header -> (Str, Str)
header_field = |bucket, header|
	match header {
		ContentType(media) => ("content-type", media.to_str())
		IfMatch(value) => ("if-match", value)
		IfNoneMatch(value) => ("if-none-match", value)
		Range(value) => ("range", value)
		CopySource(source) => {
			("x-amz-copy-source", "/${Uri.percent_encode(bucket)}/${encode_key(source.to_str())}")
		}
	}

list_query : S3.Listing -> Str
list_query = |{ prefix, after }| {
	first = match after {
		Start => []
		After(token) => [("continuation-token", token)]
	}
	last = if prefix.is_empty() {
		[]
	} else {
		[("prefix", prefix)]
	}
	Uri.build_query(first.concat([("encoding-type", "url"), ("list-type", "2")]).concat(last))
}

safe : Str, U64 -> Bool
safe = |raw, depth| {
	parts = raw.split_on("/")
	bad_part = parts.any(|p| p.is_empty() or p == "." or p == "..")
	parts.len() == depth and !bad_part and raw.to_utf8().all(|b| b >= 32 and b != 127)
}

encode_key : Str -> Str
encode_key = |raw| Str.join_with(raw.split_on("/").map(Uri.percent_encode), "/")

timestamp : Instant -> { day : Str, stamp : Str }
timestamp = |at| {
	# A time before 1970 signs as 1970, which the store refuses as skewed.
	seconds = at.to_unix_seconds().to_u64_try() ?? 0
	# The inverse of Howard Hinnant's days_from_civil: eras of 400 years, and years that
	# start on March 1.
	days = seconds // 86400 + 719468
	era = days // 146097
	doe = days % 146097
	yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
	doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
	mp = (5 * doy + 2) // 153
	day = doy - (153 * mp + 2) // 5 + 1
	month = if mp < 10 {
		mp + 3
	} else {
		mp - 9
	}
	year = era * 400 + yoe + (
		if month <= 2 {
			1
		} else {
			0
		}
	)
	date = year.to_str().concat(two(month)).concat(two(day))
	time = "${two(seconds // 3600 % 24)}${two(seconds // 60 % 60)}${two(seconds % 60)}"
	{ day: date, stamp: "${date}T${time}Z" }
}

two : U64 -> Str
two = |n| if n < 10 {
	"0".concat(n.to_str())
} else {
	n.to_str()
}

signing_key = |secret, day, region| {
	[day, region, "s3", "aws4_request"].fold(secret, |k, part| Codec.hmac_sha256(k, part.to_utf8()))
}

signature : List(U8), Str, Str, Str -> Str
signature = |signing, stamp, scope, canonical| {
	digest = Codec.sha256_hex(canonical.to_utf8())
	text = "AWS4-HMAC-SHA256\n${stamp}\n${scope}\n${digest}"
	Codec.hex_encode(Codec.hmac_sha256(signing, text.to_utf8()))
}

expect timestamp(Instant.from_unix_seconds(0)) == { day: "19700101", stamp: "19700101T000000Z" }
expect timestamp(Instant.from_unix_seconds(1709251199)) == { day: "20240229", stamp: "20240229T235959Z" }
expect timestamp(Instant.from_unix_millis(1709251200999)) == { day: "20240301", stamp: "20240301T000000Z" }

expect ["https://user@host", "host", "https://host/path"].all(|text| Origin.parse(text).is_err())

expect {
	valid = { endpoint: "https://host", bucket: "b", region: "auto", access_key: "a", secret_key: "s" }
	refused = |settings|
		match S3.new(settings) {
			Err(InvalidStorage) => True
			Ok(_) => False
		}
	refused({ ..valid, endpoint: "ftp://host" })
		and refused({ ..valid, bucket: "" })
		and refused({ ..valid, region: "" })
		and refused({ ..valid, access_key: " " })
		and refused({ ..valid, secret_key: "" })
		and !refused(valid)
		and refused({ ..valid, endpoint: "http://storage.invalid" })
		and !refused({ ..valid, endpoint: "http://127.0.0.1:9000" })
}

test_store : S3
test_store = S3.new({ endpoint: "https://s3.amazonaws.com", bucket: "examplebucket", region: "us-east-1", access_key: "AKIAIOSFODNN7EXAMPLE", secret_key: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY" }) ?? crash "S3 tests: the store is valid"

test_at : Instant
test_at = Instant.from_unix_seconds(1369353600)

expect
	match S3.presign_get(test_store, { at: test_at, expires: Duration.days(1), response_cache_control: AsStored }) {
		Ok(signer) => signer.url("test.txt") == "https://s3.amazonaws.com/examplebucket/test.txt?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20130524%2Fus-east-1%2Fs3%2Faws4_request&X-Amz-Date=20130524T000000Z&X-Amz-Expires=86400&X-Amz-SignedHeaders=host&X-Amz-Signature=733255ef022bec3f2a8701cd61d4b371f3f28c9f193a1f02279211d48d5193d7"
		Err(_) => False
	}

# Checked against a SigV4 implementation written from the AWS documentation.
expect S3.presign_put(test_store, "test.txt", { at: test_at, expires: Duration.minutes(10) }) == Ok("https://s3.amazonaws.com/examplebucket/test.txt?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20130524%2Fus-east-1%2Fs3%2Faws4_request&X-Amz-Date=20130524T000000Z&X-Amz-Expires=600&X-Amz-SignedHeaders=host&X-Amz-Signature=1060d365ef802a8aa637ebe637bce1d472fb6a677e5df560ff601ed048269eb6")

expect S3.presign_put(test_store, "test.txt", { at: test_at, expires: Duration.days(8) }) == Err(InvalidExpiry)

expect {
	expiry = |length|
		match S3.presign_get(test_store, { at: test_at, expires: length, response_cache_control: AsStored }) {
			Ok(signer) => Ok(signer.url("test.txt").contains("&X-Amz-Expires=${length.to_seconds().to_str()}&"))
			Err(InvalidExpiry) => Err(InvalidExpiry)
		}
	expiry(Duration.seconds(1)) == Ok(True)
		and expiry(Duration.days(7)) == Ok(True)
		and expiry(Duration.zero) == Err(InvalidExpiry)
		and expiry(Duration.millis(999)) == Err(InvalidExpiry)
		and expiry(Duration.seconds(-60)) == Err(InvalidExpiry)
		and expiry(Duration.days(7).plus(Duration.seconds(1))) == Err(InvalidExpiry)
}

authorization : Request -> List(Str)
authorization = |req| req.headers().keep_if(|h| h.name == "authorization").map(|h| h.value)

expect {
	req = S3.request(test_store, { method: PUT, target: Object("a b/001.png"), headers: [ContentType("image/png")], body: "hello".to_utf8() }, test_at)
	req.uri() == "https://s3.amazonaws.com/examplebucket/a%20b/001.png"
		and authorization(req) == ["AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, SignedHeaders=content-type;host;x-amz-content-sha256;x-amz-date, Signature=f074aad6370721ddae34c00b6e005973fdb0702c00a4c5ca53b0ac1c6e925ba6"]
		and req.headers().any(|h| h.name == "content-type" and h.value == "image/png")
}

expect {
	req = S3.request(test_store, { method: GET, target: Listing({ prefix: "a/b", after: After("p+2") }), headers: [], body: [] }, test_at)
	req.uri() == "https://s3.amazonaws.com/examplebucket?continuation-token=p%2B2&encoding-type=url&list-type=2&prefix=a%2Fb"
		and authorization(req) == ["AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=2f629bf33e927b316aab19522de4f39e28bf9c96104e85295ffaeffd9f489405"]
}

expect S3.request(test_store, { method: GET, target: Listing({ prefix: "", after: Start }), headers: [], body: [] }, test_at).uri() == "https://s3.amazonaws.com/examplebucket?encoding-type=url&list-type=2"

expect S3.request(test_store, { method: HEAD, target: Bucket, headers: [], body: [] }, test_at).uri() == "https://s3.amazonaws.com/examplebucket"

expect {
	req = S3.request(test_store, { method: GET, target: Object("test.txt"), headers: [Range("bytes=0-9"), IfMatch("\"abc\"")], body: [] }, test_at)
	authorization(req) == ["AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, SignedHeaders=host;if-match;range;x-amz-content-sha256;x-amz-date, Signature=f1b8ac0cb49537407a6652cd1f7ee8c7576e2538187f22f1ebf3aae26bfd44cd"]
}

test_signer : S3.Signer
test_signer = S3.presign_get(test_store, { at: test_at, expires: Duration.days(1), response_cache_control: Override("private, max-age=3600") }) ?? crash "S3 tests: one day is a valid expiry"

expect {
	res = test_signer.redirect("a b/001.png")
	location = res.header("Location") ?? ""
	res.status() == 303 and location == test_signer.url("a b/001.png") and res.header_all("Referrer-Policy") == ["no-referrer"]
}

expect {
	location = test_signer.redirect("a b/001.png").header("Location") ?? ""
	location.starts_with("https://s3.amazonaws.com/examplebucket/a%20b/001.png?X-Amz-Algorithm=AWS4-HMAC-SHA256&") and location.contains("&response-cache-control=private%2C%20max-age%3D3600&X-Amz-Signature=")
}

expect test_signer.url("a/001.png") != test_signer.url("a/002.png")

expect Str.inspect(test_signer) == "S3.Signer(<redacted>)"

expect list_query({ prefix: "", after: Start }) == "encoding-type=url&list-type=2"
expect list_query({ prefix: "a/b", after: After("p+2") }) == "continuation-token=p%2B2&encoding-type=url&list-type=2&prefix=a%2Fb"

expect S3.list_page("<ListBucketResult><IsTruncated>true</IsTruncated><Contents><Key>a%2Fb.png</Key></Contents><NextContinuationToken>p&amp;2</NextContinuationToken></ListBucketResult>") == Ok({ keys: ["a/b.png"], next: More("p&2") })
expect S3.list_page("<ListBucketResult><IsTruncated>false</IsTruncated></ListBucketResult>") == Ok({ keys: [], next: Done })
expect S3.list_page("<ListBucketResult><IsTruncated>false</IsTruncated><Contents><Key>One+Piece/0001/001%2B1.png</Key></Contents><Contents><Key>a%20b/c.png</Key></Contents></ListBucketResult>") == Ok({ keys: ["One Piece/0001/001+1.png", "a b/c.png"], next: Done })
expect S3.list_page("<Error/>") == Err(MalformedListing)
expect S3.list_page("<ListBucketResult><IsTruncated>true</IsTruncated></ListBucketResult>") == Err(MalformedListing)

expect S3.key("series/0001/001.png", 3) == Ok("series/0001/001.png")
expect S3.key("series/../001.png", 3) == Err(UnsafeKey)
expect S3.key("series//001.png", 3) == Err(UnsafeKey)
expect S3.key("series/0001", 3) == Err(UnsafeKey)
expect S3.key("series/0001/a\nb", 3) == Err(UnsafeKey)
expect S3.trusted_key("series/0001/001.png").to_str() == "series/0001/001.png"

expect header_field("my bucket", CopySource("series/0001/a b.png")) == ("x-amz-copy-source", "/my%20bucket/series/0001/a%20b.png")

expect {
	req = S3.request(test_store, { method: PUT, target: Object("b/2.png"), headers: [IfNoneMatch("*"), CopySource("a/1.png")], body: [] }, test_at)
	auth = req.headers().find_first(|h| h.name == "authorization").map_ok(|h| h.value) ?? ""
	auth.contains("SignedHeaders=host;if-none-match;x-amz-content-sha256;x-amz-copy-source;x-amz-date") and req.headers().any(|h| h.name == "x-amz-copy-source" and h.value == "/examplebucket/a/1.png")
}

expect Str.inspect({ value: test_store.credentials }) == "{ value: S3.Credentials(<redacted>) }" and !Str.inspect(test_store).contains("AKIAIOSFODNN7EXAMPLE")
