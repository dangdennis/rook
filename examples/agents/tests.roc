app [Context, program] {
	auth: "../../libraries/rook-auth/main.roc",
	authdb: "../../libraries/rook-auth-sqlite/main.roc",
	mcp: "../../libraries/rook-mcp/main.roc",
	pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-f469251/7rhu4DkuMb9V6ToFvQfHM9cpXhQQuXz9EKGkdC8qZGKo.tar.zst",
	roc: "nightly-2026-12-26-fe36e5c",
	rook: "../../libraries/rook/main.roc",
	serve: "../../libraries/rook-server/main.roc",
	sql: "../../libraries/rook-sql/main.roc",
}

import pf.Env
import pf.Path
import pf.UnixTime
import rook.ClientAddress
import rook.Instant
import rook.JsonValue
import rook.KeyRing
import rook.Password
import rook.Req
import rook.Res
import rook.Testing
import rook.Uri
import rook.Url
import serve.Serve
import Web

Context : Serve.Running(Web.Context)

program = Serve.test_program({
	web: || Web.web,
	init!: || {
		file = "${Path.display(Env.temp_dir!())}/rook-agents-test-${UnixTime.now!().nanos_since_epoch().to_str()}.sqlite"
		users = ["ann", "ben"].map(|name| { name, password: Password.new("the password of ${name}") })
		Web.init!({ file, origin: "http://localhost", keys: KeyRing.single("a test secret that is at least thirty-two bytes"), users }).map_err(|_| Exit(1))
	},
	tests: [
		Testing.test("an agent finds out where to sign in", discovery!),
		Testing.test("a person connects an agent, which then uses the same routes as the page", connect!),
		Testing.test("an agent sees and calls only the tools it was granted", scopes!),
		Testing.test("an agent reaches only the account that approved it", owners!),
		Testing.test("wrong arguments and refusals are answers that the model can read", arguments!),
		Testing.test("a code needs its verifier, its address and its first minute", codes!),
		Testing.test("a refresh token works once, and reuse ends the connection", refresh!),
		Testing.test("a person or an agent can end the connection", ending!),
		Testing.test("a bad link shows a page and never redirects", links!),
		Testing.test("approval needs a login and the page's form token", approval!),
		Testing.test("registration refuses unsafe addresses", registration!),
		Testing.test("one address cannot register agents without end", registrations!),
	],
})

start : Instant
start = Instant.from_unix_seconds(1_800_000_000)

after : I64 -> Instant
after = |seconds| Instant.from_unix_seconds(1_800_000_000 + seconds)

callback : Str
callback = "https://agent.example/callback"

# The pair in RFC 7636, appendix B.
verifier : Str
verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"

challenge : Str
challenge = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"

field : Res, Str -> Try(Str, Str)
field = |res, name| match JsonValue.parse(res.body_text()) {
	Ok(value) => match value.get(name) {
		Ok(String(text)) => Ok(text)
		_ => Err("no ${name} in ${res.body_text()}")
	}
	Err(_) => Err("not JSON: ${res.body_text()}")
}

between : Str, Str, Str -> Try(Str, Str)
between = |text, before, end| {
	rest = text.split_first(before) ? |_| "no ${before} in ${text}"
	found = rest.after.split_first(end) ? |_| "no ${end} in ${text}"
	Ok(found.before)
}

## A page's session cookie and its form token.
Form : { cookie : Str, token : Str }

form_of : Res -> Try(Form, Str)
form_of = |res| Ok({ cookie: Testing.set_cookie(res, "session")?, token: between(res.body_text(), "name=\"_csrf\" value=\"", "\"")? })

submit : Form, Str, List((Str, Str)) -> Req
submit = |form, target, fields| Req.post(target).with_form(fields.append(("_csrf", form.token))).with_cookie("session", form.cookie).with_time(start)

sign_in! = |client, name| {
	form = form_of(client.send!(Req.get("/login").with_time(start)))?
	res = client.send!(submit(form, "/login", [("username", name), ("password", "the password of ${name}")]))
	Testing.redirects_to(res, "/")?
	Testing.set_cookie(res, "session")
}

register! : Testing.Client(Web.Context, _), Str => Try(Str, Str)
register! = |client, name| {
	res = client.send!(Req.post("/oauth/register").with_json({ client_name: name, redirect_uris: [callback], token_endpoint_auth_method: "none" }).with_time(start))
	Testing.status(res, 201)?
	field(res, "client_id")
}

link : Str, List((Str, Str)) -> Str
link = |client_id, changes| {
	usual = [
		("response_type", "code"),
		("client_id", client_id),
		("redirect_uri", callback),
		("code_challenge", challenge),
		("code_challenge_method", "S256"),
		("resource", "http://localhost/mcp"),
		("state", "a state & more"),
	]
	kept = usual.drop_if(|(name, _)| changes.any(|(other, _)| other == name))
	"/oauth/authorize?${Uri.build_query(kept.concat(changes))}"
}

## Approve the scopes and give the code that the agent receives.
approve! = |client, name, client_id, scopes| {
	cookie = sign_in!(client, name)?
	target = link(client_id, [])
	form = form_of(client.send!(Req.get(target).with_cookie("session", cookie).with_time(start)))?
	res = client.send!(submit(form, target, [("answer", "approve")].concat(scopes.map(|scope| ("scope", scope)))))
	Testing.status(res, 200)?
	returned = answer_of(res)?
	Testing.that(returned.starts_with("${callback}?"), "the answer went to ${returned}")?
	url = Url.parse(returned) ? |_| "a bad address"
	sent = Uri.parse_query(url.query())
	Testing.that(sent.contains(("state", "a state & more")) and sent.contains(("iss", "http://localhost")), "the answer lacks the state or the issuer: ${returned}")?
	sent.find_first(|(key, _)| key == "code").map_ok(|(_, code)| code).map_err(|_| "no code in ${returned}")
}

answer_of : Res -> Try(Str, Str)
answer_of = |res| between(res.body_text(), "content=\"0;url=", "\"").map_ok(|text| text.replace_each("&amp;", "&"))

token! = |client, fields, at| client.send!(Req.post("/oauth/token").with_form(fields).with_time(at))

exchange : Str, Str -> List((Str, Str))
exchange = |client_id, code| [
	("grant_type", "authorization_code"),
	("client_id", client_id),
	("code", code),
	("redirect_uri", callback),
	("code_verifier", verifier),
	("resource", "http://localhost/mcp"),
]

renew : Str, Str -> List((Str, Str))
renew = |client_id, refresh| [("grant_type", "refresh_token"), ("client_id", client_id), ("refresh_token", refresh)]

Agent : { id : Str, access : Str, refresh : Str }

agent! = |client, name, scopes| {
	id = register!(client, "Agent of ${name}")?
	code = approve!(client, name, id, scopes)?
	res = token!(client, exchange(id, code), start)
	Testing.status(res, 200)?
	Testing.header(res, "Cache-Control", "no-store")?
	agent : Agent
	agent = { id, access: field(res, "access_token")?, refresh: field(res, "refresh_token")? }
	Ok(agent)
}

mcp : Str, Str, Str, Instant -> Req
mcp = |access, method, params, at| Req.post("/mcp").with_text("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"${method}\",\"params\":{${params}}}").with_header("Content-Type", "application/json").with_header("Authorization", "Bearer ${access}").with_time(at)

call! = |client, access, name, arguments| client.send!(mcp(access, "tools/call", "\"name\":\"${name}\",\"arguments\":${arguments}", start))

list! = |client, access, at| client.send!(mcp(access, "tools/list", "", at))

discovery! = |client| {
	refused = client.send!(Req.post("/mcp").with_text("{}").with_time(start))
	Testing.status(refused, 401)?
	Testing.header(refused, "WWW-Authenticate", "Bearer resource_metadata=\"http://localhost/.well-known/oauth-protected-resource/mcp\"")?
	wrong = client.send!(mcp("rook_nope", "tools/list", "", start))
	Testing.status(wrong, 401)?
	Testing.header(wrong, "WWW-Authenticate", "Bearer error=\"invalid_token\", resource_metadata=\"http://localhost/.well-known/oauth-protected-resource/mcp\"")?
	for path in ["/.well-known/oauth-protected-resource/mcp", "/.well-known/oauth-protected-resource"] {
		Testing.body(client.get!(path), "{\"resource\":\"http://localhost/mcp\",\"authorization_servers\":[\"http://localhost\"],\"scopes_supported\":[\"books:read\",\"books:write\"],\"bearer_methods_supported\":[\"header\"]}")?
	}
	Testing.status(client.get!("/.well-known/oauth-protected-resource/other"), 404)?
	metadata = client.get!("/.well-known/oauth-authorization-server")
	Testing.equal(field(metadata, "issuer")?, "http://localhost")?
	Testing.equal(field(metadata, "authorization_endpoint")?, "http://localhost/oauth/authorize")?
	Testing.body_contains(metadata, "\"code_challenge_methods_supported\":[\"S256\"]")
}

connect! = |client| {
	agent = agent!(client, "ann", ["books:read", "books:write"])?
	tools = list!(client, agent.access, start)
	Testing.status(tools, 200)?
	for name in ["list_books", "add_book", "finish_book"] {
		Testing.body_contains(tools, "\"name\":\"${name}\"")?
	}
	Testing.body_lacks(tools, "remove")?
	Testing.body_contains(tools, "\"inputSchema\":{\"type\":\"object\",\"properties\":{\"title\":{")?
	Testing.body_contains(tools, "\"required\":[\"title\"],\"additionalProperties\":false")?
	added = call!(client, agent.access, "add_book", "{\"title\":\" Kokoro \"}")
	Testing.status(added, 200)?
	Testing.body_contains(added, "\"structuredContent\":{\"finished\":false,\"id\":1,\"title\":\"Kokoro\"},\"isError\":false")?
	Testing.body_contains(call!(client, agent.access, "finish_book", "{\"id\":1}"), "\"finished\":true")?
	Testing.body_contains(call!(client, agent.access, "list_books", "{}"), "\"structuredContent\":{\"result\":[{\"finished\":true,\"id\":1,\"title\":\"Kokoro\"}]}")?
	cookie = sign_in!(client, "ann")?
	page = client.send!(Req.get("/").with_cookie("session", cookie).with_time(start))
	Testing.body_contains(page, "Kokoro (finished)")?
	Testing.body_contains(page, "Agent of ann: books:read books:write")
}

scopes! = |client| {
	agent = agent!(client, "ann", ["books:read", "books:admin"])?
	tools = list!(client, agent.access, start)
	Testing.body_contains(tools, "list_books")?
	Testing.body_lacks(tools, "add_book")?
	refused = call!(client, agent.access, "add_book", "{\"title\":\"Sneaky\"}")
	Testing.status(refused, 403)?
	Testing.header(refused, "WWW-Authenticate", "Bearer error=\"insufficient_scope\", scope=\"books:write\", resource_metadata=\"http://localhost/.well-known/oauth-protected-resource/mcp\"")?
	Testing.body_lacks(call!(client, agent.access, "list_books", "{}"), "Sneaky")?
	Testing.body_contains(call!(client, agent.access, "remove_book", "{\"id\":1}"), "Unknown tool")
}

owners! = |client| {
	ann = agent!(client, "ann", ["books:read", "books:write"])?
	ben = agent!(client, "ben", ["books:read", "books:write"])?
	added = call!(client, ann.access, "add_book", "{\"title\":\"Snow Country\"}")
	id = between(added.body_text(), "\"structuredContent\":{\"finished\":false,\"id\":", ",")?
	Testing.body_contains(call!(client, ben.access, "list_books", "{}"), "\"result\":[]")?
	refused = call!(client, ben.access, "finish_book", "{\"id\":${id}}")
	Testing.body_contains(refused, "\"isError\":true")?
	Testing.body_contains(refused, "not found")?
	Testing.body_contains(call!(client, ann.access, "list_books", "{}"), "{\"finished\":false,\"id\":${id},\"title\":\"Snow Country\"}")
}

arguments! = |client| {
	agent = agent!(client, "ben", ["books:write"])?
	for (name, sent, problem) in [
		("add_book", "{\"title\":\"  \"}", "must have 1 to 200 characters"),
		("add_book", "{}", "title"),
		("add_book", "{\"title\":\"A\",\"owner\":\"ann\"}", "Unknown argument: owner"),
		("finish_book", "{}", "Missing argument: id"),
		("finish_book", "{\"id\":\"1/../2\"}", "isError\":true"),
		("finish_book", "{\"id\":[1]}", "id must be text, a number or true or false"),
	] {
		res = call!(client, agent.access, name, sent)
		Testing.status(res, 200)?
		Testing.body_contains(res, "\"isError\":true")?
		Testing.body_contains(res, problem)?
	}
	browser = mcp(agent.access, "tools/list", "", start).with_header("Origin", "https://evil.example")
	Testing.status(client.send!(browser), 403)
}

codes! = |client| {
	id = register!(client, "Careful")?
	other = register!(client, "Other")?
	code = approve!(client, "ann", id, ["books:read"])?
	good = exchange(id, code)
	change = |name, value| good.map(|(key, old)| if (key == name) (key, value) else (key, old))
	for (fields, at) in [
		(change("code_verifier", Str.repeat("a", 43)), start),
		(change("code_verifier", ""), start),
		(change("client_id", other), start),
		(change("redirect_uri", "https://evil.example/"), start),
		(change("resource", "https://evil.example/mcp"), start),
		(good.append(("code", code)), start),
		(good, after(60)),
	] {
		Testing.status(token!(client, fields, at), 400)?
	}
	first = token!(client, good, after(59))
	Testing.status(first, 200)?
	access = field(first, "access_token")?
	Testing.status(list!(client, access, after(60)), 200)?
	again = token!(client, good, after(59))
	Testing.status(again, 400)?
	Testing.body(again, "{\"error\":\"invalid_grant\"}")?
	Testing.status(list!(client, access, after(60)), 401)
}

refresh! = |client| {
	agent = agent!(client, "ann", ["books:read"])?
	Testing.status(list!(client, agent.access, after(3_599)), 200)?
	Testing.status(list!(client, agent.access, after(3_600)), 401)?
	next = token!(client, renew(agent.id, agent.refresh), after(3_600))
	Testing.status(next, 200)?
	Testing.equal(field(next, "scope")?, "books:read")?
	access = field(next, "access_token")?
	Testing.status(list!(client, access, after(3_700)), 200)?
	Testing.status(token!(client, renew(agent.id, agent.refresh), after(3_700)), 400)?
	Testing.status(list!(client, access, after(3_700)), 401)?
	Testing.status(token!(client, renew(agent.id, field(next, "refresh_token")?), after(3_700)), 400)?
	long = agent!(client, "ann", ["books:read"])?
	Testing.status(token!(client, renew(long.id, long.refresh), after(2_592_000)), 400)
}

ending! = |client| {
	mine = agent!(client, "ann", ["books:read"])?
	other = agent!(client, "ben", ["books:read"])?
	ann = sign_in!(client, "ann")?
	ben = sign_in!(client, "ben")?
	page_of! = |cookie| client.send!(Req.get("/").with_cookie("session", cookie).with_time(start))
	bens = page_of!(ben)
	id = between(bens.body_text(), "name=\"id\" value=\"", "\"")?
	Testing.redirects_to(client.send!(submit(form_of(page_of!(ann))?, "/agents/disconnect", [("id", id)])), "/")?
	Testing.body_contains(page_of!(ben), id)?
	Testing.redirects_to(client.send!(submit(form_of(bens)?, "/agents/disconnect", [("id", id)])), "/")?
	Testing.body_lacks(page_of!(ben), id)?
	Testing.status(client.send!(Req.post("/oauth/revoke").with_form([("client_id", other.id), ("token", mine.refresh)]).with_time(start)), 200)?
	Testing.status(list!(client, mine.access, start), 200)?
	Testing.status(client.send!(Req.post("/oauth/revoke").with_form([("client_id", mine.id), ("token", mine.refresh)]).with_time(start)), 200)?
	Testing.status(list!(client, mine.access, start), 401)
}

links! = |client| {
	id = register!(client, "<b>Agent</b>")?
	cookie = sign_in!(client, "ann")?
	open! = |target| client.send!(Req.get(target).with_cookie("session", cookie).with_time(start))
	for changes in [
		[("client_id", "unknown")],
		[("redirect_uri", "https://evil.example/")],
		[("redirect_uri", "https://agent.example/callback?x")],
		[("response_type", "token")],
		[("code_challenge_method", "plain")],
		[("code_challenge", "short")],
		[("resource", "https://evil.example/mcp")],
		[("scope", "everything")],
		[("state", "1"), ("state", "2")],
	] {
		res = open!(link(id, changes))
		Testing.status(res, 400)?
		Testing.lacks_header(res, "Location")?
		Testing.body_lacks(res, "http-equiv")?
	}
	page = open!(link(id, [("scope", "books:read other")]))
	Testing.status(page, 200)?
	Testing.body_contains(page, "&lt;b&gt;Agent&lt;/b&gt;")?
	Testing.body_contains(page, "agent.example")?
	Testing.body_contains(page, "books:read")?
	Testing.body_lacks(page, "books:write")
}

approval! = |client| {
	id = register!(client, "Agent")?
	target = link(id, [])
	away = client.send!(Req.get(target).with_time(start))
	location = away.header("Location") ? |_| "no redirect to the login"
	Testing.that(location.starts_with("/login?next=%2Foauth%2Fauthorize%3F"), location)?
	form = form_of(client.send!(Req.get(location).with_time(start)))?
	back = client.send!(submit(form, location, [("username", "ann"), ("password", "the password of ann")]))
	Testing.redirects_to(back, target)?
	Testing.status(client.send!(submit(form, "/login", [("username", "ann"), ("password", "the password of ben")])), 422)?
	cookie = Testing.set_cookie(back, "session")?
	forged = Req.post(target).with_form([("answer", "approve"), ("scope", "books:read")]).with_cookie("session", cookie).with_time(start)
	Testing.status(client.send!(forged), 403)?
	consent = form_of(client.send!(Req.get(target).with_cookie("session", cookie).with_time(start)))?
	Testing.status(client.send!(submit(consent, target, [("answer", "approve")])), 422)?
	narrow = link(id, [("scope", "books:read")])
	Testing.status(client.send!(submit(consent, narrow, [("answer", "approve"), ("scope", "books:write")])), 422)?
	denied = answer_of(client.send!(submit(consent, target, [("answer", "deny"), ("scope", "books:read")])))?
	Testing.that(denied.starts_with("${callback}?error=access_denied&state="), denied)
}

registration! = |client| {
	for address in ["http://agent.example/callback", "javascript:alert(1)", "https://user@agent.example/", "https://agent.example/#x", "/callback"] {
		res = client.send!(Req.post("/oauth/register").with_json({ client_name: "Agent", redirect_uris: [address] }).with_time(start))
		Testing.status(res, 400)?
		Testing.body(res, "{\"error\":\"invalid_redirect_uri\"}")?
	}
	secret = client.send!(Req.post("/oauth/register").with_json({ redirect_uris: [callback], token_endpoint_auth_method: "client_secret_basic" }).with_time(start))
	Testing.status(secret, 400)?
	plain = client.send!(Req.post("/oauth/register").with_text("{\"redirect_uris\":[\"${callback}\"]}").with_time(start))
	Testing.status(plain, 400)
}

registrations! = |client| {
	request! = |address, at| client.send!(
		Req.post("/oauth/register").with_json({ client_name: "Agent", redirect_uris: [callback] }).with_client_address(address).with_time(at),
	)
	one = ClientAddress.parse("203.0.113.7") ? |_| "a bad address"
	other = ClientAddress.parse("203.0.113.8") ? |_| "a bad address"
	for _ in List.repeat({}, 60) {
		Testing.status(request!(one, start), 201)?
	}
	refused = request!(one, start)
	Testing.status(refused, 429)?
	Testing.body(refused, "{\"error\":\"temporarily_unavailable\"}")?
	Testing.that(refused.header("Retry-After").is_ok(), "no Retry-After")?
	Testing.status(request!(other, start), 201)?
	Testing.status(request!(one, after(3_600)), 201)
}
