# Sign a link that lets another program upload an object.
# Prints: https://t3.storage.dev/photos/cat.png?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=key%2F19700101%2Fauto%2Fs3%2Faws4_request&X-Amz-Date=19700101T000000Z&X-Amz-Expires=3600&X-Amz-SignedHeaders=host&X-Amz-Signature=a5470eea873dd336ee7f4d20664366f79f84a120ea1650c0566abe35ee3824fd
app [main!] {
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	rook: "../../libraries/rook/main.roc",
	s3: "../../libraries/rook-s3/main.roc",
}

import pf.Stdout
import rook.Duration
import rook.Instant
import s3.S3

main! = |_| {
	store = S3.new({ endpoint: "https://t3.storage.dev", bucket: "photos", region: "auto", access_key: "key", secret_key: "secret" }) ? |_| Exit(1)
	url = S3.presign_put(store, "cat.png", { at: Instant.from_unix_nanos(0), expires: Duration.hours(1) }) ? |_| Exit(1)
	Stdout.line!(url)
}
