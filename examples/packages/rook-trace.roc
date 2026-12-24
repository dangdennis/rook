# Export one span. `send!` answers with a fixed response here.
# On basic-cli a real one is `|request| Http.send!(request, {}).map_err(|_| Transport)`.
# Prints: exported
app [main!] {
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	rook: "../../libraries/rook/main.roc",
	trace: "../../libraries/rook-trace/main.roc",
}

import pf.Stdout
import http.Response
import rook.Instant
import rook.Io
import trace.Trace

io : Io
io = Io.{
	send!: |_| Ok(Response.from_status(200).with_body("exported".to_utf8())),
	sleep!: |_| {},
	now!: || Instant.from_unix_nanos(0),
}

main! = |_| {
	span = { trace_id: "11111111111111111111111111111111", span_id: "2222222222222222", name: "orders.read", start: Instant.from_unix_millis(10), end: Instant.from_unix_millis(11) }
	body = Trace.export!(io, { collector: "http://127.0.0.1:4318/v1/traces", service: "shop", spans: [span] }) ? |_| Exit(1)
	Stdout.line!(Str.from_utf8_lossy(body))
}
