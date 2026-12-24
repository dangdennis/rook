# Fetch a page and read its text. `send!` answers with a fixed page here.
# On basic-cli a real one is `|request| Http.send!(request, {}).map_err(|_| Transport)`.
# Prints: Fetched
app [main!] {
	crawl: "../../libraries/rook-crawl/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	rook: "../../libraries/rook/main.roc",
}

import pf.Stdout
import http.Response
import rook.Instant
import rook.Io
import crawl.Fetch
import crawl.Markup

io : Io
io = Io.{
	send!: |_| Ok(Response.from_status(200).with_body("<h1>Fetched</h1>".to_utf8())),
	sleep!: |_| {},
	now!: || Instant.from_unix_nanos(0),
}

main! = |_| {
	page = Fetch.get_text!(io, Fetch.policy(["https://example.com"]), { url: "https://example.com/", referer: NoReferer }) ? |_| Exit(1)
	Stdout.line!(Markup.text(page))
}
