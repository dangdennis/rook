import rook.Attr
import rook.Codec
import rook.Duration
import rook.Html
import rook.Instant
import rook.JsonValue
import rook.Layer
import rook.LocalUrl
import rook.Origin
import rook.PathPrefix
import rook.Req
import rook.Res
import rook.Route
import rook.Scope
import rook.Text
import rook.Uri
import rook.Url
import Logins
import Throttle
import Token

## Let people connect agents to their account. The app is the OAuth 2.1 authorization
## server for one of its own endpoints, usually `/mcp`, as the Model Context Protocol
## asks (2026-07-28): discovery, authorization codes with PKCE, access tokens bound to
## the endpoint, and refresh tokens that work once.
##
## ```roc
## # At startup:
## agents = OAuth.new({
##     origin,
##     endpoint: "/mcp",
##     scopes: [{ scope: "books:read", description: "See your books" }],
##     storage: SqliteAuth.oauth(db),
##     throttle: SqliteAuth.throttle(db),
## })
##
## # The routes that agents use to connect, then the endpoint behind its guard:
## Layer.public(OAuth.routes(|state| state.agents))
##     .concat(OAuth.require(|state| state.agents, member!).routes([mcp]))
## ```
##
## The app writes the consent page at `OAuth.authorize_path`, behind its own login:
## `consent!` reads the request, and `approve!` or `deny` answers it. An app with
## `Csrf.middleware` adds `OAuth.csrf_exempt` and its endpoint to the exempt paths,
## since agents send tokens and never cookies. The consent page stays protected.
OAuth :: { issuer : Str, endpoint : Str, scopes : List(Offered), storage : Storage, throttle : Throttle.Storage }.{

	## A permission to offer, and what the consent page calls it.
	Offered : { scope : Scope, description : Str }

	Settings : { origin : Origin, endpoint : LocalUrl, scopes : List(Offered), storage : Storage, throttle : Throttle.Storage }

	## `origin` is the app's public one. It must be `https`, except on this machine, so
	## that tokens never cross a network in the clear.
	##
	## Anyone can register an agent, so `throttle` holds each `req.client_address()` to 60
	## an hour. A request without an address is not limited: behind a proxy, set the edge's
	## `proxy`.
	new : Settings -> Try(OAuth, [InsecureOrigin])
	new = |{ origin, endpoint, scopes, storage, throttle }|
		if is_safe(origin) {
			Ok(OAuth.{ issuer: origin.to_str(), endpoint: endpoint.to_str(), scopes, storage, throttle })
		} else {
			Err(InsecureOrigin)
		}

	## An agent program. `redirects` are the only places its codes are sent.
	Client : { id : Str, name : Str, redirects : List(Str) }

	## Where clients, codes and connections are kept. It gets SHA-256 digests of codes
	## and tokens, never the secrets. Times are Unix seconds, `scope` is a
	## space-separated list and `resource` the endpoint's URL. Each operation is one
	## transaction.
	##
	## - `add_client!`: delete expired codes and connections, then clients made by
	##   `stale` that have none left. If `capacity` are left, delete the oldest that has
	##   none, so that agents nobody connected cannot shut out a new one. Then add this
	##   one, or give `Full` if every client is in use.
	## - `add_code!`: delete expired codes, then add this one.
	## - `redeem!`: end the connection that came from this code, if any, since a second
	##   use means the code leaked. Then, if the code is unexpired and every other field
	##   matches, delete it and start the connection. Take concurrent uses in turn.
	## - `refresh!`: if `refresh` was already replaced, end its connection. Otherwise, if
	##   it belongs to a live connection of this client and resource, replace both
	##   tokens and remember the old one. The access token never outlives the
	##   connection. Take concurrent uses in turn.
	## - `find!`: the live connection with this unexpired access token.
	## - `list!`: the owner's live connections, newest first.
	## - `revoke!`: end the connections that `Which` names.
	Storage := {
		add_client! : { client : Client, now : I64, stale : I64, capacity : I64 } => Try([Added, Full], [Unavailable]),
		client! : Str => Try([Some(Client), None], [Unavailable]),
		add_code! : NewCode => Try({}, [Unavailable]),
		redeem! : Redemption => Try([Granted(Str), Refused], [Unavailable]),
		refresh! : Refresh => Try([Granted({ scope : Str, access_expires : I64 }), Refused], [Unavailable]),
		find! : { access : Str, resource : Str, now : I64 } => Try([Some({ id : Str, owner : Str, scope : Str }), None], [Unavailable]),
		list! : { owner : Str, now : I64 } => Try(List(Connection), [Unavailable]),
		revoke! : Which => Try({}, [Unavailable]),
	}

	NewCode : {
		code : Str,
		client : Str,
		owner : Str,
		redirect : Str,
		challenge : Str,
		resource : Str,
		scope : Str,
		now : I64,
		expires : I64,
	}

	Redemption : {
		code : Str,
		client : Str,
		redirect : Str,
		challenge : Str,
		resource : Str,
		now : I64,
		id : Str,
		access : Str,
		access_expires : I64,
		refresh : Str,
		expires : I64,
	}

	Refresh : {
		refresh : Str,
		client : Str,
		resource : Str,
		now : I64,
		access : Str,
		access_expires : I64,
		next : Str,
	}

	## Connections to end: one that the owner chose, the one with this access or refresh
	## token digest, or all of an account.
	Which : [One({ owner : Str, id : Str }), Token({ client : Str, digest : Str }), All(Str)]

	## An agent that a person has connected.
	Connection : { id : Str, client : Str, scope : Str, created : I64, expires : I64 }

	## Proof that a request carries a live access token for this endpoint. Only
	## `active!` makes one.
	Access :: { id : Str, owner : Str, scopes : List(Scope) }.{

		## The account that approved the connection.
		owner : Access -> Str
		owner = |access| access.owner

		scopes : Access -> List(Scope)
		scopes = |access| access.scopes

		## The connection, as `connections!` lists it.
		id : Access -> Str
		id = |access| access.id
	}

	authorize_path : LocalUrl
	authorize_path = "/oauth/authorize"

	csrf_exempt : List(PathPrefix)
	csrf_exempt = ["/oauth/register", "/oauth/token", "/oauth/revoke"]

	## Discovery, registration, tokens and revocation. The consent page is the app's.
	routes : (ctx -> OAuth) -> List(Route.Action(ctx, Res, Route.Errors(err)))
	routes = |select| [
		Route.get("/.well-known/oauth-protected-resource").handle(|i| Ok(protected_resource(select(i.context)))),
		Route.get("/.well-known/oauth-protected-resource").wildcard("endpoint").handle(
			|i| {
				server = select(i.context)
				if ("/${i.params.to_str()}" == server.endpoint) Ok(protected_resource(server)) else Err(NotFound)
			},
		),
		Route.get("/.well-known/oauth-authorization-server").handle(|i| Ok(metadata(select(i.context)))),
		Route.post("/oauth/register").handle(|i| answered(register!(select(i.context), i.request))),
		Route.post("/oauth/token").handle(|i| answered(token!(select(i.context), i.request))),
		Route.post("/oauth/revoke").handle(|i| answered(revoke_token!(select(i.context), i.request))),
	]

	## Admit only requests with a live access token. `authorize!` makes the handlers'
	## context: load the account there, and refuse one that is closed or suspended. A
	## refusal tells the agent where to sign in.
	require : (outer -> OAuth), (outer, Access => Try(inner, [Unauthorized, Unavailable])) -> Layer(outer, inner)
	require = |select, authorize!| {
		missing = Layer.denial(Res.unauthorized("Bearer"))
		invalid = Layer.denial(Res.unauthorized("Bearer error=\"invalid_token\""))
		down = Layer.denial(Res.unavailable())
		guide = Layer.new(|next!| |req, ctx| point_to_metadata(next!(req, ctx), select(ctx)))
		guard = Layer.guard(
			[missing, invalid, down],
			|req, ctx| {
				if req.bearer_token().is_err() {
					return Err(missing)
				}
				access = match OAuth.active!(select(ctx), req) {
					Ok(proof) => proof
					Err(Unauthorized) => return Err(invalid)
					Err(Unavailable) => return Err(down)
				}
				match authorize!(ctx, access) {
					Ok(inner) => Ok(inner)
					Err(Unauthorized) => Err(invalid)
					Err(Unavailable) => Err(down)
				}
			},
		)
		guide.then(guard)
	}

	active! : OAuth, Req => Try(Access, [Unauthorized, Unavailable])
	active! = |server, req| {
		text = req.bearer_token() ? |_| Unauthorized
		token = Token.parse(text) ? |_| Unauthorized
		find! = server.storage.find!
		match find!({ access: token.digest(), resource: resource(server), now: clock(req)? })? {
			Some({ id, owner, scope }) => Ok(Access.{ id, owner, scopes: Scope.parse_list(scope) })
			None => Err(Unauthorized)
		}
	}

	## An agent's checked request for access. Only `consent!` makes one.
	Consent :: { client : Client, redirect : Url, scopes : List(Offered), challenge : Str, state : Str }.{

		## The name the agent gave itself. Anyone can register any name, so show `host`
		## beside it.
		client_name : Consent -> Str
		client_name = |consent| consent.client.name

		## Where the code goes if the person approves. The page must show it.
		host : Consent -> Str
		host = |consent| consent.redirect.host()

		## Whether the code goes to a program on the person's own computer, which any
		## program there could claim to be.
		is_local : Consent -> Bool
		is_local = |consent| is_loopback(consent.redirect.origin())

		## What the agent asks for, of what the app offers.
		scopes : Consent -> List(Offered)
		scopes = |consent| consent.scopes
	}

	## Read the request at `authorize_path`. Its parameters are in the query, also for
	## the form that approves it, so give that form the URL of the page. `Refused` has a
	## message for the person: a bad request never redirects, so it cannot send anyone
	## to an address nobody checked.
	consent! : OAuth, Req => Try(Consent, [Refused(Str), Unavailable])
	consent! = |server, req| {
		sent = req.query_params()
		for (name, _) in sent {
			if sent.count_if(|(other, _)| other == name) > 1 {
				return Err(Refused("This link repeats ${Text.truncate(name, 40)}."))
			}
		}
		value = |name| req.query(name) ?? ""
		client! = server.storage.client!
		client = match client!(value("client_id"))? {
			Some(found) => found
			None => return Err(Refused("This app does not know that agent. Remove the connection in the agent and add it again."))
		}
		if !client.redirects.contains(value("redirect_uri")) {
			return Err(Refused("That agent did not register the address this link sends you to."))
		}
		redirect = callback(value("redirect_uri")) ? |_| Refused("The address this link sends you to is not safe.")
		if value("response_type") != "code" or value("code_challenge_method") != "S256" or !is_challenge(value("code_challenge")) {
			return Err(Refused("That agent does not sign in securely enough. It must use PKCE with S256."))
		}
		if !names_endpoint(server, value("resource")) {
			return Err(Refused("This link asks for access to something else."))
		}
		wanted = Scope.parse_list(value("scope"))
		scopes = if (value("scope").trim().is_empty()) server.scopes else server.scopes.keep_if(|offered| wanted.contains(offered.scope))
		if scopes.is_empty() {
			return Err(Refused("That agent asks for no permission that this app has."))
		}
		Ok(Consent.{ client, redirect, scopes, challenge: value("code_challenge"), state: value("state") })
	}

	## Approve the scopes the person chose and send a code to the agent. Scopes that the
	## request did not ask for are ignored. Check the form's CSRF token first.
	approve! : OAuth, Consent, Logins.Login, List(Scope), Req => Try(Res, [NoScopes, Unavailable])
	approve! = |server, consent, login, chosen, req| {
		granted = consent.scopes.map(|offered| offered.scope).keep_if(|scope| chosen.contains(scope))
		if granted.is_empty() {
			return Err(NoScopes)
		}
		now = clock(req)?
		code = Token.new!()?
		add_code! = server.storage.add_code!
		add_code!({
			code: code.digest(),
			client: consent.client.id,
			owner: login.owner(),
			redirect: consent.redirect.to_str(),
			challenge: consent.challenge,
			resource: resource(server),
			scope: Scope.join(granted),
			now,
			expires: now + code_seconds,
		})?
		Ok(send_back(server, consent, [("code", code.to_str())]))
	}

	deny : OAuth, Consent -> Res
	deny = |server, consent| send_back(server, consent, [("error", "access_denied")])

	## The agents that an account has connected, for its settings page.
	connections! : OAuth, Logins.Login, Instant => Try(List(Connection), [Unavailable])
	connections! = |server, login, now| {
		list! = server.storage.list!
		list!({ owner: login.owner(), now: now.to_unix_seconds() })
	}

	## End one connection of this account.
	disconnect! : OAuth, Logins.Login, Str => Try({}, [Unavailable])
	disconnect! = |server, login, id| {
		revoke! = server.storage.revoke!
		revoke!(One({ owner: login.owner(), id }))
	}

	## End every connection of an account, as after a password reset.
	disconnect_all! : OAuth, Str => Try({}, [Unavailable])
	disconnect_all! = |server, owner| {
		revoke! = server.storage.revoke!
		revoke!(All(owner))
	}
}

code_seconds : I64
code_seconds = 60

access_seconds : I64
access_seconds = 3_600

connection_seconds : I64
connection_seconds = 2_592_000

client_capacity : I64
client_capacity = 10_000

registration_rule : Throttle.Rule
registration_rule = { max_failures: 60, window: Duration.hours(1) }

resource : OAuth -> Str
resource = |server| server.issuer.concat(server.endpoint)

is_loopback : Origin -> Bool
is_loopback = |origin| ["localhost", "127.0.0.1", "[::1]"].contains(origin.host())

is_safe : Origin -> Bool
is_safe = |origin| origin.scheme() == "https" or (origin.scheme() == "http" and is_loopback(origin))

## A redirect address in its normal form, so the text that was registered is the text
## that is compared, stored and used.
callback : Str -> Try(Url, [Unsafe])
callback = |text| {
	url = Url.parse(text) ? |_| Unsafe
	if (text.count_utf8_bytes() <= 2_048 and url.to_str() == text and is_safe(url.origin())) Ok(url) else Err(Unsafe)
}

## Agents that predate the `resource` parameter leave it out, and some send only the
## origin. The token is bound to the endpoint either way.
names_endpoint : OAuth, Str -> Bool
names_endpoint = |server, text| ["", server.issuer, "${server.issuer}/", resource(server)].contains(text)

is_challenge : Str -> Bool
is_challenge = |text| match Codec.base64url_decode(text) {
	Ok(bytes) => bytes.len() == 32 and Codec.base64url_encode(bytes) == text
	Err(_) => False
}

is_verifier : Str -> Bool
is_verifier = |text| {
	bytes = text.to_utf8()
	bytes.len() >= 43 and bytes.len() <= 128 and bytes.all(|byte| (byte >= 'A' and byte <= 'Z') or (byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9') or ['-', '.', '_', '~'].contains(byte))
}

clock : Req -> Try(I64, [Unavailable, ..others])
clock = |req| match req.time() {
	Ok(at) if at.to_unix_seconds() > 0 => Ok(at.to_unix_seconds())
	_ => Err(Unavailable)
}

texts : List(Str) -> JsonValue
texts = |items| Array(items.map(|item| String(item)))

json : JsonValue -> Res
json = |value| Res.bytes("application/json", value.to_str().to_utf8()).no_store()

scope_names : OAuth -> List(Str)
scope_names = |server| server.scopes.map(|offered| offered.scope.to_str())

protected_resource : OAuth -> Res
protected_resource = |server| json(
	Object([
		("resource", String(resource(server))),
		("authorization_servers", texts([server.issuer])),
		("scopes_supported", texts(scope_names(server))),
		("bearer_methods_supported", texts(["header"])),
	]),
)

metadata : OAuth -> Res
metadata = |server| {
	at = |path| String(server.issuer.concat(path))
	json(
		Object([
			("issuer", String(server.issuer)),
			("authorization_endpoint", at(OAuth.authorize_path.to_str())),
			("token_endpoint", at("/oauth/token")),
			("registration_endpoint", at("/oauth/register")),
			("revocation_endpoint", at("/oauth/revoke")),
			("response_types_supported", texts(["code"])),
			("grant_types_supported", texts(["authorization_code", "refresh_token"])),
			("token_endpoint_auth_methods_supported", texts(["none"])),
			("revocation_endpoint_auth_methods_supported", texts(["none"])),
			("code_challenge_methods_supported", texts(["S256"])),
			("scopes_supported", texts(scope_names(server))),
			("authorization_response_iss_parameter_supported", Bool(Bool.True)),
		]),
	)
}

## Add where to sign in to a Bearer challenge, which the guard and `Mcp` leave out.
point_to_metadata : Res, OAuth -> Res
point_to_metadata = |res, server| match res.header("WWW-Authenticate") {
	Ok(challenge) if challenge.starts_with("Bearer") => {
		separator = if (challenge == "Bearer") " " else ", "
		url = "${server.issuer}/.well-known/oauth-protected-resource${server.endpoint}"
		res.set_header("WWW-Authenticate", "${challenge}${separator}resource_metadata=\"${url}\"")
	}
	_ => res
}

## Go back to the agent through a page instead of a redirect: browsers apply the
## consent page's `form-action` policy to a redirect after a form, and would block it.
send_back : OAuth, OAuth.Consent, List((Str, Str)) -> Res
send_back = |server, consent, answer| {
	state = if (consent.state.is_empty()) [] else [("state", consent.state)]
	query = Uri.build_query(answer.concat(state).append(("iss", server.issuer)))
	base = consent.redirect.to_str()
	target = "${base}${if (consent.redirect.query().is_empty()) "?" else "&"}${query}"
	page = Html.page({
		title: "Returning to ${consent.client.name}",
		head: [Html.void_element("meta", [Attr.attr("http-equiv", "refresh"), Attr.attr("content", "0;url=${target}")])],
		body: [Html.main([], [Html.p([], [Html.a([Attr.href(target)], [Html.text("Return to ${consent.client.name}")])])])],
	})
	Html.document_response(page).set_header("Referrer-Policy", "no-referrer").no_store()
}

Failure : [Rejected(Str), TooMany(Duration), Unavailable]

answered : Try(Res, Failure) -> Try(Res, Route.Errors(err))
answered = |result| match result {
	Ok(res) => Ok(res)
	Err(Rejected(code)) => Ok(json(Object([("error", String(code))])).with_status(400))
	Err(TooMany(wait)) => Ok(json(Object([("error", String("temporarily_unavailable"))])).with_status(429).retry_after(wait))
	Err(Unavailable) => Err(Unavailable)
}

register! : OAuth, Req => Try(Res, Failure)
register! = |server, req| {
	if !req.is_json() {
		return Err(Rejected("invalid_client_metadata"))
	}
	text = req.text() ? |_| Rejected("invalid_client_metadata")
	sent = JsonValue.parse(text) ? |_| Rejected("invalid_client_metadata")
	field = |name| match sent.get(name) {
		Ok(String(value)) => value
		_ => ""
	}
	if !["", "none"].contains(field("token_endpoint_auth_method")) {
		return Err(Rejected("invalid_client_metadata"))
	}
	redirects = match sent.get("redirect_uris") {
		Ok(Array(items)) => items.map(|item| item.as_str() ?? "")
		_ => []
	}
	if redirects.is_empty() or redirects.len() > 10 or !redirects.all(|item| callback(item).is_ok()) {
		return Err(Rejected("invalid_redirect_uri"))
	}
	given = Text.truncate(field("client_name").trim(), 100)
	name = if (given.is_empty() or given.to_utf8().any(|byte| byte < ' ' or byte == 0x7F)) "An agent" else given
	now = clock(req)?
	count_registration!(server, req)?
	id = Token.new!()?.to_str()
	add_client! = server.storage.add_client!
	match add_client!({ client: { id, name, redirects }, now, stale: now - connection_seconds, capacity: client_capacity })? {
		Full => Err(Rejected("temporarily_unavailable"))
		Added => Ok(
			json(
				Object([
					("client_id", String(id)),
					("client_name", String(name)),
					("redirect_uris", texts(redirects)),
					("token_endpoint_auth_method", String("none")),
					("grant_types", texts(["authorization_code", "refresh_token"])),
					("response_types", texts(["code"])),
				]),
			).with_status(201),
		)
	}
}

## Count one registration against the caller's address. The key is not
## `Throttle.per_client`, which failed sign-ins use: neither may use up the other's limit.
count_registration! : OAuth, Req => Try({}, Failure)
count_registration! = |server, req| match req.client_address() {
	Err(_) => Ok({})
	Ok(address) => {
		limits = Throttle.Limits.new(Throttle.per_account("oauth/register/${address.network()}", registration_rule), [])
		at = req.time() ? |_| Unavailable
		match Throttle.begin!(server.throttle, limits, at)? {
			Blocked(wait) => Err(TooMany(wait))
			Allowed(attempt) => {
				Throttle.finish!(server.throttle, attempt, Charged)?
				Ok({})
			}
		}
	}
}

## The form of a token or revocation request. OAuth forbids repeated parameters.
form : Req -> Try((Str -> Str), Failure)
form = |req| {
	if req.content_type() != Ok("application/x-www-form-urlencoded") {
		return Err(Rejected("invalid_request"))
	}
	fields = req.form_list() ? |_| Rejected("invalid_request")
	if fields.any(|(name, _)| fields.count_if(|(other, _)| other == name) > 1) {
		return Err(Rejected("invalid_request"))
	}
	Ok(|name| fields.find_first(|(key, _)| key == name).map_ok(|(_, value)| value) ?? "")
}

token! : OAuth, Req => Try(Res, Failure)
token! = |server, req| {
	field = form(req)?
	client = field("client_id")
	if client.is_empty() {
		return Err(Rejected("invalid_client"))
	}
	if !names_endpoint(server, field("resource")) {
		return Err(Rejected("invalid_target"))
	}
	now = clock(req)?
	match field("grant_type") {
		"authorization_code" => {
			if !is_verifier(field("code_verifier")) {
				return Err(Rejected("invalid_grant"))
			}
			code = Token.parse(field("code")) ? |_| Rejected("invalid_grant")
			access = Token.new!()?
			refresh = Token.new!()?
			id = Token.new!()?
			redeem! = server.storage.redeem!
			result = redeem!({
				code: code.digest(),
				client,
				redirect: field("redirect_uri"),
				challenge: Codec.sha256(field("code_verifier").to_utf8()).to_base64url(),
				resource: resource(server),
				now,
				id: id.digest(),
				access: access.digest(),
				access_expires: now + access_seconds,
				refresh: refresh.digest(),
				expires: now + connection_seconds,
			})?
			match result {
				Granted(scope) => Ok(tokens({ access, refresh, scope, seconds: access_seconds }))
				Refused => Err(Rejected("invalid_grant"))
			}
		}
		"refresh_token" => {
			old = Token.parse(field("refresh_token")) ? |_| Rejected("invalid_grant")
			access = Token.new!()?
			next = Token.new!()?
			refresh! = server.storage.refresh!
			result = refresh!({
				refresh: old.digest(),
				client,
				resource: resource(server),
				now,
				access: access.digest(),
				access_expires: now + access_seconds,
				next: next.digest(),
			})?
			match result {
				Granted({ scope, access_expires }) => Ok(tokens({ access, refresh: next, scope, seconds: access_expires - now }))
				Refused => Err(Rejected("invalid_grant"))
			}
		}
		_ => Err(Rejected("unsupported_grant_type"))
	}
}

tokens : { access : Token, refresh : Token, scope : Str, seconds : I64 } -> Res
tokens = |{ access, refresh, scope, seconds }| json(
	Object([
		("access_token", String(access.to_str())),
		("token_type", String("Bearer")),
		("expires_in", Number(seconds.to_str())),
		("refresh_token", String(refresh.to_str())),
		("scope", String(scope)),
	]),
)

## An unknown token is a success too (RFC 7009), so this cannot test tokens.
revoke_token! : OAuth, Req => Try(Res, Failure)
revoke_token! = |server, req| {
	field = form(req)?
	match Token.parse(field("token")) {
		Ok(token) => {
			revoke! = server.storage.revoke!
			revoke!(Token({ client: field("client_id"), digest: token.digest() }))?
		}
		Err(_) => {}
	}
	Ok(json(Object([])))
}

expect ["https://agent.example/callback", "http://127.0.0.1:8181/callback", "http://localhost/cb?x=1", "http://[::1]:9/cb"].all(|text| callback(text).is_ok())
expect
	[
		"",
		"/callback",
		"http://agent.example/callback",
		"https://agent.example/callback#x",
		"https://agent.example\\@evil.example/",
		"https://user@agent.example/callback",
		"https://agent.example/a/../b",
		"HTTPS://agent.example/callback",
		"http://localhost.evil.example/callback",
		"javascript:alert(1)",
		"cursor://callback",
	]
		.all(|text| callback(text).is_err())

expect is_challenge("E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM") and !is_challenge("") and !is_challenge("E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cN")
expect is_verifier("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") and !is_verifier("short") and !is_verifier(Str.repeat("a", 129)) and !is_verifier(Str.repeat("é", 43))
expect Codec.sha256("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk".to_utf8()).to_base64url() == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
