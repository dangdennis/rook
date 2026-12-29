app [Context, program] {
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "./package/main.roc",
	roc: "nightly-2026-12-26-fe36e5c",
}

import pf.Aead
import pf.Http
import pf.WebAuthn
import pf.Password
import pf.Pg
import pf.Server
import pf.Stdout
import http.Request
import http.Response

Context : {}

program = { init!, respond!, shutdown! }

init! : () => Try({ config : Server.Config, context : Context }, [Exit(I64)])
init! = || {
	key : Aead.Key
	key = Aead.Key.from_hex(Str.repeat("00", 32)) ? |_| Exit(17.I64)
	associated_data = "sid".to_utf8()
	plaintext = [0.U8, 255, 128]
	sealed = key.seal!({ plaintext, associated_data }) ? |_| Exit(17.I64)
	ciphertext = Aead.Ciphertext.from_base64(sealed.to_base64()) ? |_| Exit(17.I64)
	if key.open!({ ciphertext, associated_data }) != Ok(plaintext) or key.open!({ ciphertext, associated_data: "other".to_utf8() }) != Err(InvalidCiphertext) {
		return Err(Exit(18))
	}
	if key.seal!({ plaintext: List.repeat(0.U8, 12001), associated_data }).is_ok() {
		return Err(Exit(21))
	}
	client : Http.Client
	client = Http.public_https().with_timeout_millis(500).with_max_request_bytes(1).with_max_response_bytes(1024)
	request = Request.from_method(GET).with_uri("https://127.0.0.1/test")
	match client.send!(request) {
		Err(InvalidDestination) => {}
		_ => return Err(Exit(19))
	}
	match client.send!(request.with_body([1, 2])) {
		Err(InvalidRequest) => {}
		_ => return Err(Exit(22))
	}
	rp : WebAuthn.RelyingParty
	rp = { origin: "https://reader.example.org", name: "Fixture" }
	registration = WebAuthn.start_registration!(rp, "account", "reader", []) ? |_| Exit(11.I64)
	login = WebAuthn.start_authentication!(rp) ? |_| Exit(12.I64)
	if registration.challenge == login.challenge or registration.state.is_empty() or login.state.is_empty() {
		return Err(Exit(13))
	}
	if WebAuthn.finish_registration!(rp, registration.state, "{}") != Err(Rejected) or WebAuthn.finish_authentication!(rp, login.state, "{}", "account", "{}") != Err(Rejected) {
		return Err(Exit(14))
	}
	password = "fixture-password-at-least-16"
	stored = Password.hash!(password) ? |_| Exit(4.I64)
	if !stored.starts_with("$argon2id$v=19$m=65536,t=2,p=1$") {
		return Err(Exit(5))
	}
	if !(Password.verify!(stored, password) ? |_| Exit(6.I64)) or (Password.verify!(stored, "different") ? |_| Exit(7.I64)) {
		return Err(Exit(8))
	}
	previous = "$argon2id$v=19$m=19456,t=2,p=1$wmppRQMiRaEyT2EjBfSvyA$yfkv9jnkinbF+gCxB+y5g8sQzlA57RVGt6kmkDeeEtg"
	if !(Password.verify!(previous, password) ? |_| Exit(9.I64)) {
		return Err(Exit(10))
	}
	rows = Pg.run!(
		Transaction([
			{ sql: "CREATE TEMP TABLE probe(value text)", params: [] },
			{ sql: "INSERT INTO probe(value) VALUES ($1)", params: ["package's transaction"] },
			{ sql: "SELECT value FROM probe", params: [] },
		]),
		5000,
	) ? |err| {
		_ = Stdout.line!(Str.inspect(err))
		Exit(1.I64)
	}
	if rows.columns != ["value"] or rows.rows != [[Text("package's transaction")]] {
		return Err(Exit(2))
	}
	note = "reader's note|\n".concat(Str.repeat("界", 50))
	values = Pg.run!(Single({ sql: "SELECT $1::text AS note, NULL::text AS empty, false AS flag", params: [note] }), 5000) ? |_| Exit(15.I64)
	if values.rows != [[Text(note), Null, Boolean(False)]] {
		return Err(Exit(16))
	}
	Stdout.line!("native password and PostgreSQL checks passed") ? |_| Exit(3)
	Err(Exit(0))
}

respond! : Server.Request, Context => Try(Server.Outcome, [ServerErr(Str)])
respond! = |_, _| Ok(Server.respond(Response.from_status(404)))

shutdown! : Server.ShutdownReason, Context => Try({}, [Exit(I64)])
shutdown! = |_, _| Ok({})
