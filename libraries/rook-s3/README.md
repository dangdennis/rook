# Rook S3

S3-compatible object storage (AWS Signature V4, path-style addressing) for Tigris, MinIO, R2 and S3. The package has no platform. The caller passes its effects in, so the same code runs on the Rook web host, on basic-cli and against a fake in a test. The effects are one `rook.Io` record, the same type that `rook-mail` takes.

| Module | Contract |
| --- | --- |
| S3 | A validated bucket. `presign_get` returns an `S3.Signer` for browser-facing GET URLs and redirects; `presign_put` returns a link that lets another program upload one object. `request` signs one call, a page of the bucket's listing included, and `list_page` reads that page. The signers take an `S3.Key`, not a `Str`, for the object. Pure. |
| Bucket | `send!` with three bounded attempts, `each_key!` over a prefix, and `condition!` with `restore!` or `copy!` for writes that never replace a healthy object and are confirmed by reading them back. |

```roc
io = Io.{
    send!: |request| Http.send!(request).map_err(|_| Transport),
    sleep!: |pause| Sleep.millis!(pause.to_millis().to_u64_try() ?? 0),
    now!: || Instant.from_unix_nanos(UnixTime.now!().nanos_since_epoch()),
}
store = S3.new({ endpoint: "https://t3.storage.dev", bucket, region: "auto", access_key, secret_key })?
key = S3.key("series/${chapter}/${page}.png", 3)?
match Bucket.condition!(io, store, key)? {
    Keep(_) => {}
    Write(condition) => Bucket.restore!(io, store, { key, condition, bytes, content_type: "image/png" })?
}
```

`endpoint` is a `Origin` from `rook`, using HTTPS. HTTP is restricted to 127.0.0.1 or [::1] for local emulators with test keys. For both schemes, the compiler checks a quoted endpoint, and `Origin.parse` checks one read from the environment. `S3.new` gives `Err(InvalidStorage)` for another scheme or for an empty bucket, region or key. `Instant`, `Duration` and `MediaType` also come from `rook`. On basic-cli, `send!` is `|request| Http.send!(request, {}).map_err(|_| Transport)` and `now!` is `|| Instant.from_unix_nanos(Utc.now!().to_nanos_since_epoch())`. Give `send!` a transport that returns redirects instead of following them, since a signed request is meant for one host.

`S3.from_settings!(defaults, read!)` reads a bucket from `PREFIX_ACCESS_KEY` and `PREFIX_SECRET_KEY`, and optionally `PREFIX_ENDPOINT`, `PREFIX_BUCKET` and `PREFIX_REGION`, falling back to `defaults`. Values are trimmed, an empty value counts as not set, and an error names the variable. `store.origin()` gives the endpoint for a content security policy.

## Keys

The signers take an `S3.Key`, so a value from a request cannot reach them without a check:

- `S3.key(text, depth)` checks a key that a request or another outside source supplied: exactly `depth` non-empty parts between `/`, none of them `.` or `..`, and no control bytes. It gives `Err(UnsafeKey)` otherwise.
- `S3.trusted_key(text)` takes a key with no check. Use it only for a key the program wrote itself or read from its own catalog or the bucket's listing.
- A quoted key, such as `"series/0001/001.png"`, is checked when the program compiles.

A call names its target: `target: Bucket` for the bucket itself, `target: Object(key)` for one object, or `target: Listing({ prefix, after })` for one page of ListObjectsV2. `after` is `Start` for the first page, or `After(token)` with the continuation token that `list_page` gave for the page before. `request` builds the listing's query and signs it, so a call cannot send a query that the signature does not cover.

```roc
first = { method: GET, target: Listing({ prefix: "series/", after: Start }), headers: [], body: [] }
page = S3.list_page(xml)?   # { keys, next: More(token) or Done }
next = { ..first, target: Listing({ prefix: "series/", after: After(token) }) }
```

`Bucket.each_key!` reads all the pages, one after the other.

A `Bucket.Error` uses the tags of Rook's other HTTP clients: `Transport` for a call that `send!` could not make, `Rejected(status)` for an answer that the call cannot use, and `InvalidResponse` for an answer that cannot be read (a listing that is not XML, a missing `Content-Length` or `ETag`, a repeated continuation token). `Empty` refuses an upload with no bytes, and `ReadBack(status)` a write whose bytes did not read back. `Bucket.describe` gives a short text for a log line.

## Writes that keep good objects

`condition!` reads the object's state with a HEAD and gives `Keep(size)` for an object with bytes, or `Write(condition)`. The `Condition` is opaque: only `condition!` makes one, and `restore!` sends it with its PUT (`If-None-Match: *` for a missing object, or `If-Match` with the ETag of an empty one). Thus the store refuses the write if a good object appeared after the check, and a caller cannot write without the check. `copy!` takes the same `Condition` and copies another object of the bucket on the store's side (`x-amz-copy-source`), so the bytes never pass through the program; it succeeds when the target then answers a HEAD with the source's length and ETag. Check that a store honours `If-None-Match` on a copy before relying on it.

A call's headers are `S3.Header` values: `ContentType(media_type)`, `IfMatch(etag)`, `IfNoneMatch(etag)`, `Range(bytes)` and `CopySource(key)`, which names an object of the same bucket, so a copy from another bucket cannot be written. The signature covers each of them, `host`, the payload hash and the date. A `ContentType` is a `MediaType`, which has no parameters such as `; charset=utf-8`. Mangaka's tests, in the rocky repository, check the requests against an independent signer from both platforms.

## Signed URLs for browsers

`presign_get` gives an `S3.Signer`. It signs for the second of the `Instant` given in `at`, for the `Duration` given in `expires`. SigV4 allows 1 second to 7 days, in whole seconds; another `expires` gives `Err(InvalidExpiry)`. Round `at` down so repeated page views produce the same URL and the browser cache keeps working.

```roc
signer = S3.presign_get(store, { at: hour_start, expires: Duration.hours(6), response_cache_control: Override("private, max-age=3600, immutable") })?
Html.img([Attr.src(signer.url(key))])    # a signed URL in a page
signer.redirect(key)                      # a route that sends the browser to the object
```

`signer.redirect(key)` is a 303 to the signed URL with `Referrer-Policy: no-referrer`, so the browser sends no `Referer` to the store and the store does not get the address of the page that showed the object. Use it in place of `Res.redirect_external`, which does not add the header. Only `presign_get` makes a `Signer`, so a redirect goes only to a URL that this bucket signed, for an `S3.Key` and not for text from the request. `Str.inspect` of a `Signer` does not show its signing key.
