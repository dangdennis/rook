# Send one email through Resend. `send!` answers with a fixed response here.
# On basic-cli a real one is `|request| Http.send!(request, {}).map_err(|_| Transport)`.
# Prints: sent-1
app [main!] {
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	mail: "../../libraries/rook-mail/main.roc",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	rook: "../../libraries/rook/main.roc",
}

import pf.Stdout
import http.Response
import rook.Instant
import rook.Io
import mail.Mail
import mail.Resend

io : Io
io = Io.{
	send!: |_| Ok(Response.from_status(200).with_body("{\"id\":\"sent-1\"}".to_utf8())),
	sleep!: |_| {},
	now!: || Instant.from_unix_nanos(0),
}

main! = |_| {
	provider = Resend.provider("re_test") ? |_| Exit(1)
	message = { from: "Shop <shop@example.com>", to: "you@example.com", subject: "Receipt", body: Text("Thanks.") }
	id = Mail.send!(io, provider, { key: "order-1", message }) ? |_| Exit(1)
	Stdout.line!(id)
}
