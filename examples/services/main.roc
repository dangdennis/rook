app [Context, program] {
	auth: "../../libraries/rook-auth/main.roc",
	host: "../../libraries/rook-server/main.roc",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	jobs: "../../libraries/rook-jobs/main.roc",
	mail: "../../libraries/rook-mail/main.roc",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-6969628/8ebn7wDj6rXGL2K5JKSVKrzzy1h5VNMAj94YECNjKfHu.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
	sql: "../../libraries/rook-sql/main.roc",
	trace: "../../libraries/rook-trace/main.roc",
}

import pf.Env
import pf.Server
import sql.Cache
import sql.Migrate
import sql.SQLite
import jobs.Jobs
import jobs.Runner
import auth.Channels
import trace.Trace
import mail.Mail
import mail.Postmark
import mail.Resend
import rook.Duration
import rook.Identity
import rook.Io
import rook.Instant
import rook.Req
import rook.Res
import http.Request
import http.Response

Context : {}

program = { init!, respond!, shutdown! }

init! = || {
	db = SQLite.open!(Env.var_str!("ROOK_DB") ?? "services.sqlite", Wal) ? |_| Exit(1.I64)
	Migrate.apply!(db, [{ version: 1.I64, statements: Cache.schema.concat(Jobs.schema) }]) ? |_| Exit(2.I64)
	expires = Instant.from_unix_seconds(1_700_000_000)
	Cache.put!(db, { name: "banner", value: "hello", expires }) ? |_| Exit(3.I64)
	hit = Cache.get!(db, "banner", expires.minus(Duration.millis(1))) ? |_| Exit(4.I64)
	expired = Cache.get!(db, "banner", expires) ? |_| Exit(5.I64)
	Cache.sweep!(db, expires) ? |_| Exit(6.I64)
	if hit != Found("hello") or expired != Missing {
		return Err(Exit(7.I64))
	}
	Cache.delete!(db, "banner") ? |_| Exit(7.I64)
	registry = Identity.registry([{ owner: "one", token: "one-demo-credential-for-ci" }, { owner: "two", token: "two-demo-credential-for-ci" }]) ? |_| Exit(8.I64)
	one = Identity.authenticate(registry, Req.get("/").with_header("Authorization", "Bearer one-demo-credential-for-ci")) ? |_| Exit(9.I64)
	two = Identity.authenticate(registry, Req.get("/").with_header("Authorization", "Bearer two-demo-credential-for-ci")) ? |_| Exit(10.I64)
	digest = { ..Runner.defaults, schedules: [{ name: "digest", every: Duration.minutes(1), stage: "deliver", input: "" }] }
	first = Runner.schedule!(digest, db, Instant.from_unix_millis(120_000)) ? |_| Exit(15.I64)
	again = Runner.schedule!(digest, db, Instant.from_unix_millis(179_999)) ? |_| Exit(16.I64)
	next = Runner.schedule!(digest, db, Instant.from_unix_millis(180_000)) ? |_| Exit(17.I64)
	if first != 1 or again != 0 or next != 1 {
		return Err(Exit(18.I64))
	}
	due = Jobs.list!(db, Only(Pending), 10) ? |_| Exit(19.I64)
	if due.map(|j| j.id) != ["schedule/digest/3", "schedule/digest/2"] {
		return Err(Exit(21.I64))
	}
	resend = Resend.provider("test") ? |_| Exit(20.I64)
	postmark = Postmark.provider("test") ? |_| Exit(20.I64)
	mail_io = Io.{
		send!: |req|
			if Request.uri(req) == "https://api.resend.com/emails" and req.headers().any(|h| h.name == "Idempotency-Key" and h.value == "run-1") {
				Ok(Response.from_status(200).with_body("{\"id\":\"fixture\"}".to_utf8()))
			} else {
				Err(Transport)
			},
		sleep!: |_| {},
		now!: || Instant.from_unix_millis(0),
	}
	message : Mail.Message
	message = { from: "Orders <orders@example.org>", to: "test@example.org", subject: "Receipt", body: Text("Ready") }
	if Mail.send!(mail_io, resend, { key: "run-1", message }) != Ok("fixture") {
		return Err(Exit(22.I64))
	}
	# The fixture drops every other request, as a network that loses the response does.
	if Mail.send!(mail_io, resend, { key: "run-2", message }) != Err(Retry(Duration.seconds(30))) {
		return Err(Exit(23.I64))
	}
	if Mail.send!(mail_io, postmark, { key: "run-1", message }) != Err(Unconfirmed) {
		return Err(Exit(28.I64))
	}
	channels = Channels.App.new({ key: "app", secret: "fixture" }) ? |_| Exit(24.I64)
	channel = Channels.private_name(one)
	authorized = Channels.authorize(channels, one, { socket_id: "12.34", channel: channel }) ? |_| Exit(24.I64)
	if authorized.auth != "app:3f30ad9dc7b329402242bab17aec5fa862c571bdb9f330ab9e62ca710792efa4" or Channels.authorize(channels, two, { socket_id: "12.34", channel: channel }).is_ok() {
		return Err(Exit(25.I64))
	}
	span = { name: "orders.read", trace_id: "11111111111111111111111111111111", span_id: "2222222222222222", start: Instant.from_unix_millis(10), end: Instant.from_unix_millis(11) }
	trace = Trace.request({ collector: "http://127.0.0.1:4318/v1/traces", service: "shop", spans: [span] }) ? |_| Exit(26.I64)
	if trace.body().is_empty() or Trace.request({ collector: "http://localhost", service: "shop", spans: [{ ..span, end: Instant.from_unix_millis(9) }] }).is_ok() {
		return Err(Exit(27.I64))
	}
	Err(Exit(0.I64))
}

respond! = |_req, _ctx| Ok(Server.respond(Res.not_found().to_response()))

shutdown! = |_reason, _ctx| Ok({})
