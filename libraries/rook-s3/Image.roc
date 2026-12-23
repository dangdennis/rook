import rook.Codec
import rook.Io
import Bucket
import S3

## Private top-aligned WebP covers. The app chooses the sizes and supplies the encoder.
Image :: [].{

	## A size in pixels and a WebP quality from 0 to 100.
	Cover : { width : U64, height : U64, quality : U64 }

	url : Str, Cover -> Str
	url = |path, cover| "${path}?w=${cover.width.to_str()}&h=${cover.height.to_str()}&format=webp"

	## Whether a request's query asks for `cover`: exactly `w`, `h` and `format=webp`.
	## Quality is server policy, so it is not a field.
	matches : Cover, List((Str, Str)) -> Bool
	matches = |cover, fields| {
		wanted = [("w", cover.width.to_str()), ("h", cover.height.to_str()), ("format", "webp")]
		fields.len() == 3 and wanted.all(|field| fields.contains(field))
	}

	## `Changed`: the source changed while it was read. `InvalidImage`: it is empty,
	## larger than 32 MiB or has no ETag. `Unavailable`: the encoder failed.
	Error : [Storage(Bucket.Error), Changed, InvalidImage, Unavailable]

	Encoder : List(U8), Cover => Try(List(U8), [Unavailable])

	## The key of a cover, made if it is missing. A hit costs two HEAD requests.
	## Concurrent misses may encode the same cover.
	resolve! : Io, S3, S3.Key, Cover, Encoder => Try(S3.Key, Error)
	resolve! = |io, store, source, cover, encode!| {
		head = Bucket.send!(io, store, Bucket.object_call(HEAD, source)) ? |_| Storage(Transport)
		if head.status() != 200 {
			return Err(Storage(Rejected(head.status())))
		}
		etag = Bucket.header(head, "etag") ? |_| Storage(InvalidResponse)
		length = Bucket.content_length(head) ? Storage
		if etag.is_empty() or length == 0 or length > max_source_bytes {
			return Err(InvalidImage)
		}
		key = variant(source, etag, cover)
		match Bucket.condition!(io, store, key) ? Storage {
			Keep(_) => Ok(key)
			Write(condition) => {
				page = Bucket.send!(io, store, Bucket.object_call(GET, source)) ? |_| Storage(Transport)
				if page.status() != 200 {
					return Err(Storage(Rejected(page.status())))
				}
				if Bucket.header(page, "etag") != Ok(etag) or page.body().len() != length {
					return Err(Changed)
				}
				bytes = encode!(page.body(), cover)?
				Bucket.restore!(io, store, { key, condition, bytes, content_type: "image/webp" }) ? Storage
				Ok(key)
			}
		}
	}
}

max_source_bytes : U64
max_source_bytes = 32 * 1024 * 1024

## Named by a hash of the source key and its ETag, so a changed source gets new covers.
variant : S3.Key, Str, Image.Cover -> S3.Key
variant = |source, etag, cover| {
	hash = Codec.sha256_hex(Json.to_str([source.to_str(), etag]).to_utf8())
	size = "${cover.width.to_str()}x${cover.height.to_str()}"
	S3.trusted_key("_variants/v1/${hash}/${size}-cover-q${cover.quality.to_str()}.webp")
}

expect {
	spec : Image.Cover
	spec = { width: 320, height: 480, quality: 80 }
	a = variant("series/1/1.png", "a", spec)
	a == variant("series/1/1.png", "a", spec) and a != variant("series/1/1.png", "b", spec) and a != variant("series/1/2.png", "a", spec) and a != variant("series/1/1.png", "a", { ..spec, quality: 70 })
}
