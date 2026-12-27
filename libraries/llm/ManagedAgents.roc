import http.Method
import http.Request
import http.Response
import rook.Uri
import rook.Url
import rook.JsonValue
import Llm
import Webhook
import Wire

## A client for Claude Managed Agents, where Anthropic runs the agent loop and its
## sandbox. It covers sessions, events and vaults, and the calls that set up agents and
## environments. Your platform sends the requests:
##
## ```roc
## client = ManagedAgents.anthropic(key)?
## session = client.create_session!({ ..ManagedAgents.session(agent, environment), budget: Limit(ManagedAgents.Budget.from_cents(500)?) }, send!)?
## client.send_events!(session.id, [Message("Start.")], send!)?
## page = client.list_events!(session.id, FirstPage, send!)?
## ```
##
## Every kind of id has its own type, so one cannot be passed where another is expected,
## and no id can add a `/` or `?` to a URL. `Llm.retry_delay_ms` decides retries here
## too.
ManagedAgents :: { api_key : Wire.ApiKey, base_url : Wire.BaseUrl, timeout_ms : U64 }.{
	to_inspect : ManagedAgents -> Str
	to_inspect = |_| "ManagedAgents(<redacted>)"

	## An id that the API gave out: 1 to 200 ASCII letters, digits, `_` and `-`.
	Id(kind) :: { text : Str }.{

		parse : Str -> Try(Id(kind), [InvalidId])
		parse = |text| {
			bytes = text.to_utf8()
			if !bytes.is_empty() and bytes.len() <= 200 and bytes.all(id_byte) {
				Ok(Id.{ text })
			} else {
				Err(InvalidId)
			}
		}

		to_str : Id(kind) -> Str
		to_str = |id| id.text

		# No annotation: Roc 0.1.0 crashes lowering an annotated `is_eq` on a type with
		# a phantom parameter.
		is_eq = |a, b| a.text == b.text
	}

	AgentId : Id([Agent])

	## The sandbox a session runs in.
	EnvironmentId : Id([Environment])

	SessionId : Id([Session])

	## A vault holds credentials for a session.
	VaultId : Id([Vault])

	CredentialId : Id([Credential])

	EventId : Id([Event])

	## Where a list continues.
	Page :: { text : Str }.{

		## Read a page that `to_str` gave: 1 to 1024 bytes with no control characters.
		parse : Str -> Try(Page, [InvalidPage])
		parse = |text| {
			bytes = text.to_utf8()
			if !bytes.is_empty() and bytes.len() <= 1024 and bytes.all(|b| b >= 0x20 and b != 0x7f) {
				Ok(Page.{ text })
			} else {
				Err(InvalidPage)
			}
		}

		to_str : Page -> Str
		to_str = |page| page.text
	}

	## A session's spending cap, from 1 cent to $10,000. At the cap the session pauses.
	Budget :: { cents : U64 }.{

		from_cents : U64 -> Try(Budget, [InvalidBudget])
		from_cents = |amount| if (amount >= 1 and amount <= 1_000_000) Ok(Budget.{ cents: amount }) else Err(InvalidBudget)

		to_cents : Budget -> U64
		to_cents = |budget| budget.cents
	}

	## What `create_session!` sends. `metadata` is up to 16 pairs of your own text.
	NewSession : { agent : AgentId, environment : EnvironmentId, vaults : List(VaultId), budget : [Unlimited, Limit(Budget)], title : Str, metadata : List((Str, Str)) }

	## `Idle` waits for your next event, `Rescheduling` waits to retry, and `Terminated`
	## has ended for good. A state this client does not know is `Other`.
	Status : [Idle, Running, Rescheduling, Terminated, Other(Str)]

	## `raw` holds every field.
	Session : { id : SessionId, status : Status, metadata : List((Str, Str)), raw : JsonValue }

	## An event your app sends. A `ToolConfirmation` or `CustomToolResult` answers the
	## event that asked for it.
	UserEvent : [
		Message(Str),
		Interrupt,
		ToolConfirmation({ tool_use : EventId, allow : Bool, deny_message : Str }),
		CustomToolResult({ tool_use : EventId, text : Str, is_error : Bool }),
	]

	## What the agent's configuration says about a tool call. Answer `Ask` with
	## `ToolConfirmation`.
	Permission : [Allow, Ask, Deny, Other(Str)]

	## Why a session stopped. `RequiresAction` lists the events waiting for your answer.
	## `BudgetReached` resumes only when the budget changes.
	Stop : [EndTurn, RequiresAction(List(EventId)), RetriesExhausted, BudgetReached, Other(Str)]

	## What an event says. For `Other`, including types this client does not know, read
	## `type` and `raw`.
	Kind : [
		AgentMessage(Str),
		AgentToolUse({ name : Str, permission : Permission }),
		AgentMcpToolUse({ server : Str, name : Str, permission : Permission }),
		AgentCustomToolUse({ name : Str, input : JsonValue }),
		SessionRunning,
		SessionIdle(Stop),
		SessionTerminated,
		SessionError(Str),
		SessionUsage({ list_cost_cents : Try(U64, [Unreadable]) }),
		Other,
	]

	## One event of a session. An interrupt can have no id. `processed` is false while
	## the event waits in the queue.
	Event : { id : Try(EventId, [NoId]), type : Str, processed : Bool, kind : Kind, raw : JsonValue }

	## One page of a session's events, oldest first.
	EventPage : { events : List(Event), next : Try(Page, [LastPage]) }

	SessionPage : { sessions : List(Session), next : Try(Page, [LastPage]) }

	## A webhook notification: what changed and the resource's id. Read the resource for
	## its state, because notifications can arrive late, twice or out of order.
	Notification : { id : Str, type : Str, resource_id : Str }

	Error(e) : Llm.Error(e)

	## A client for `https://api.anthropic.com/v1`. A key with a control character is
	## `InvalidKey`.
	anthropic : Str -> Try(ManagedAgents, [InvalidKey])
	anthropic = |api_key| {
		key = Wire.ApiKey.parse(api_key)?
		Ok(ManagedAgents.{ api_key: key, base_url: Wire.BaseUrl.anthropic, timeout_ms: 30_000 })
	}

	## Send requests to another HTTPS URL, such as a test server, with no query or
	## fragment.
	with_base_url : ManagedAgents, Str -> Try(ManagedAgents, [InvalidBaseUrl])
	with_base_url = |client, base_url| {
		url = Wire.BaseUrl.parse(base_url, RequireTls)?
		Ok(ManagedAgents.{ api_key: client.api_key, base_url: url, timeout_ms: client.timeout_ms })
	}

	## The default is 30 seconds: every call here returns quickly, and long work happens
	## inside the session.
	with_timeout_ms : ManagedAgents, U64 -> ManagedAgents
	with_timeout_ms = |client, timeout_ms| ManagedAgents.{ api_key: client.api_key, base_url: client.base_url, timeout_ms }

	## A session with no vaults, budget, title or metadata.
	session : AgentId, EnvironmentId -> NewSession
	session = |agent, environment| { agent, environment, vaults: [], budget: Unlimited, title: "", metadata: [] }

	## Start a session. It is idle until you send it a `Message`.
	create_session! : ManagedAgents, NewSession, (Request => Try(Response, e)) => Try(Session, Error(e))
	create_session! = |client, new, send!| {
		body = session_body(new) ? |problem| InvalidInput(problem)
		doc = call!(client, POST, "/sessions", Body(body), send!)?
		read_session(doc).map_err(|problem| InvalidResponse(problem))
	}

	get_session! : ManagedAgents, SessionId, (Request => Try(Response, e)) => Try(Session, Error(e))
	get_session! = |client, id, send!| {
		doc = call!(client, GET, "/sessions/${id.to_str()}", NoBody, send!)?
		read_session(doc).map_err(|problem| InvalidResponse(problem))
	}

	## List sessions, newest first, up to 100 a page.
	list_sessions! : ManagedAgents, [FirstPage, Next(Page)], (Request => Try(Response, e)) => Try(SessionPage, Error(e))
	list_sessions! = |client, page, send!| {
		doc = call!(client, GET, "/sessions${page_query(page)}", NoBody, send!)?
		items = (doc.get("data") ?? Array([])).as_list() ? |_| InvalidResponse("the session list has no data")
		var $sessions = []
		for item in items {
			$sessions = $sessions.append(read_session(item) ? InvalidResponse)
		}
		Ok({ sessions: $sessions, next: next_page(doc) })
	}

	## Change a session's spending cap. A paused session resumes when the new cap is
	## above what it has spent.
	set_budget! : ManagedAgents, SessionId, Budget, (Request => Try(Response, e)) => Try(Session, Error(e))
	set_budget! = |client, id, budget, send!| {
		doc = call!(client, POST, "/sessions/${id.to_str()}", Body(Object([("budget", budget_json(budget))])), send!)?
		read_session(doc).map_err(|problem| InvalidResponse(problem))
	}

	## Send events in order. Messages queue behind work the session is doing.
	send_events! : ManagedAgents, SessionId, List(UserEvent), (Request => Try(Response, e)) => Try({}, Error(e))
	send_events! = |client, id, events, send!| {
		if events.is_empty() {
			return Err(InvalidInput("there are no events to send"))
		}
		_ = call!(client, POST, "/sessions/${id.to_str()}/events", Body(Object([("events", Array(events.map(user_event_json)))])), send!)?
		Ok({})
	}

	## Read one page of events, oldest first, up to 100.
	list_events! : ManagedAgents, SessionId, [FirstPage, Next(Page)], (Request => Try(Response, e)) => Try(EventPage, Error(e))
	list_events! = |client, id, page, send!| {
		doc = call!(client, GET, "/sessions/${id.to_str()}/events${page_query(page)}", NoBody, send!)?
		read_event_page(doc).map_err(|problem| InvalidResponse(problem))
	}

	## The request that opens a session's event stream, for a host that can read a
	## response as it arrives. Read the body with `Sse`, and give each message's `data`
	## to `read_event`.
	stream_request : ManagedAgents, SessionId -> Request
	stream_request = |client, id|
		request(client, GET, "/sessions/${id.to_str()}/events/stream", NoBody)
			.add_header("accept", "text/event-stream")
			.with_timeout(NoTimeout)

	## Read one streamed event from its JSON.
	read_event : Str -> Try(Event, [InvalidEvent(Str)])
	read_event = |text| {
		doc = JsonValue.parse(text) ? |InvalidJson(problem)| InvalidEvent(problem)
		Ok(event_of(doc))
	}

	## Create an agent from the JSON body that the API documents.
	create_agent! : ManagedAgents, JsonValue, (Request => Try(Response, e)) => Try({ id : AgentId, version : U64 }, Error(e))
	create_agent! = |client, definition, send!| {
		doc = call!(client, POST, "/agents", Body(definition), send!)?
		read_versioned(doc).map_err(|problem| InvalidResponse(problem))
	}

	## Update an agent and return its new version. If `version` is not the current one,
	## the API refuses with status 409.
	update_agent! : ManagedAgents, AgentId, U64, JsonValue, (Request => Try(Response, e)) => Try({ id : AgentId, version : U64 }, Error(e))
	update_agent! = |client, id, version, definition, send!| {
		body = definition.with_field("version", Number(version.to_str()))
		doc = call!(client, POST, "/agents/${id.to_str()}", Body(body), send!)?
		read_versioned(doc).map_err(|problem| InvalidResponse(problem))
	}

	## Read an agent. `update_agent!` needs its version.
	get_agent! : ManagedAgents, AgentId, (Request => Try(Response, e)) => Try({ id : AgentId, version : U64, raw : JsonValue }, Error(e))
	get_agent! = |client, id, send!| {
		doc = call!(client, GET, "/agents/${id.to_str()}", NoBody, send!)?
		agent = read_versioned(doc) ? |problem| InvalidResponse(problem)
		Ok({ id: agent.id, version: agent.version, raw: doc })
	}

	## Create an environment from the JSON body that the API documents.
	create_environment! : ManagedAgents, JsonValue, (Request => Try(Response, e)) => Try(EnvironmentId, Error(e))
	create_environment! = |client, definition, send!| {
		doc = call!(client, POST, "/environments", Body(definition), send!)?
		id_field(doc).map_err(|problem| InvalidResponse(problem))
	}

	update_environment! : ManagedAgents, EnvironmentId, JsonValue, (Request => Try(Response, e)) => Try({}, Error(e))
	update_environment! = |client, id, definition, send!| {
		_ = call!(client, POST, "/environments/${id.to_str()}", Body(definition), send!)?
		Ok({})
	}

	## Create an empty vault. Add credentials with `add_bearer_credential!`, and pass it
	## to `create_session!`.
	create_vault! : ManagedAgents, Str, (Request => Try(Response, e)) => Try(VaultId, Error(e))
	create_vault! = |client, display_name, send!| {
		doc = call!(client, POST, "/vaults", Body(Object([("display_name", String(display_name))])), send!)?
		id_field(doc).map_err(|problem| InvalidResponse(problem))
	}

	## Store a bearer token for one MCP server, whose URL must be HTTPS without a
	## fragment. The agent's calls to it carry the token; the sandbox never sees it.
	add_bearer_credential! : ManagedAgents, VaultId, { mcp_server_url : Str, token : Str, display_name : Str }, (Request => Try(Response, e)) => Try(CredentialId, Error(e))
	add_bearer_credential! = |client, vault, { mcp_server_url, token, display_name }, send!| {
		parsed = Url.parse(mcp_server_url) ? |_| InvalidInput("invalid MCP server URL")
		if parsed.origin().scheme() != "https" or mcp_server_url.contains("#") {
			return Err(InvalidInput("an MCP server URL must use HTTPS and have no fragment"))
		}
		if token.is_empty() {
			return Err(InvalidInput("the token is empty"))
		}
		auth = Object([("type", String("static_bearer")), ("mcp_server_url", String(mcp_server_url)), ("token", String(token))])
		doc = call!(client, POST, "/vaults/${vault.to_str()}/credentials", Body(Object([("display_name", String(display_name)), ("auth", auth)])), send!)?
		id_field(doc).map_err(|problem| InvalidResponse(problem))
	}

	## Delete a credential's secret. Sessions using the vault lose it.
	archive_credential! : ManagedAgents, VaultId, CredentialId, (Request => Try(Response, e)) => Try({}, Error(e))
	archive_credential! = |client, vault, credential, send!| {
		_ = call!(client, POST, "/vaults/${vault.to_str()}/credentials/${credential.to_str()}/archive", Body(Object([])), send!)?
		Ok({})
	}

	read_notification : Webhook.Verified -> Try(Notification, [InvalidNotification])
	read_notification = |verified| {
		doc = JsonValue.parse(Str.from_utf8_lossy(verified.body())) ? |_| InvalidNotification
		data = doc.get("data") ? |_| InvalidNotification
		type = Wire.str_field(data, "type")
		resource_id = Wire.str_field(data, "id")
		if type.is_empty() or resource_id.is_empty() {
			Err(InvalidNotification)
		} else {
			Ok({ id: verified.id(), type, resource_id })
		}
	}

	## The session a notification is about, for the `session.*` types.
	notification_session : Notification -> Try(SessionId, [NotASession])
	notification_session = |notification|
		if notification.type.starts_with("session.") {
			Id.parse(notification.resource_id).map_err(|_| NotASession)
		} else {
			Err(NotASession)
		}
}

id_byte : U8 -> Bool
id_byte = |c| (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_' or c == '-'

request : ManagedAgents, Method, Str, [NoBody, Body(JsonValue)] -> Request
request = |client, method, path, body| {
	headers = [
		{ name: "x-api-key", value: client.api_key.header_value() },
		{ name: "anthropic-version", value: "2026-10-21" },
		{ name: "anthropic-beta", value: "managed-agents-2026-04-01" },
	]
	base = Request.from_method(method)
		.with_uri("${client.base_url.to_str()}${path}")
		.with_timeout(TimeoutMilliseconds(client.timeout_ms))
	match body {
		NoBody => base.with_headers(headers)
		Body(document) => base.with_headers(headers.append({ name: "content-type", value: "application/json" })).with_body(document.to_str().to_utf8())
	}
}

read_response : Response -> Try(JsonValue, [Rejected(Llm.ApiError), InvalidResponse(Str)])
read_response = |response| {
	status = response.status()
	body = Str.from_utf8_lossy(response.body())
	if status < 200 or status >= 300 {
		return Err(Rejected(Wire.api_error(status, body, response.headers())))
	}
	if body.trim().is_empty() {
		Ok(Object([]))
	} else {
		JsonValue.parse(body).map_err(|InvalidJson(problem)| InvalidResponse("the body is not JSON: ${problem}"))
	}
}

call! : ManagedAgents, Method, Str, [NoBody, Body(JsonValue)], (Request => Try(Response, e)) => Try(JsonValue, Llm.Error(e))
call! = |client, method, path, body, send!| {
	response = send!(request(client, method, path, body)) ? Transport
	match read_response(response) {
		Ok(doc) => Ok(doc)
		Err(Rejected(failure)) => Err(Rejected(failure))
		Err(InvalidResponse(problem)) => Err(InvalidResponse(problem))
	}
}

page_query : [FirstPage, Next(ManagedAgents.Page)] -> Str
page_query = |page|
	match page {
		FirstPage => "?${Uri.build_query([("limit", "100")])}"
		Next(cursor) => "?${Uri.build_query([("limit", "100"), ("page", cursor.to_str())])}"
	}

next_page : JsonValue -> Try(ManagedAgents.Page, [LastPage])
next_page = |doc|
	match doc.get("next_page") {
		Ok(String(text)) if !text.is_empty() => Ok(ManagedAgents.Page.{ text })
		_ => Err(LastPage)
	}

budget_json : ManagedAgents.Budget -> JsonValue
budget_json = |budget| Object([("type", String("limit")), ("max_list_cost", Object([("amount", String(budget.to_cents().to_str())), ("currency", String("USD"))]))])

session_body : ManagedAgents.NewSession -> Try(JsonValue, Str)
session_body = |new| {
	if new.metadata.len() > 16 {
		return Err("a session takes at most 16 metadata pairs")
	}
	var $fields = [("agent", String(new.agent.to_str())), ("environment_id", String(new.environment.to_str()))]
	if !new.vaults.is_empty() {
		$fields = $fields.append(("vault_ids", Array(new.vaults.map(|v| String(v.to_str())))))
	}
	match new.budget {
		Unlimited => {}
		Limit(budget) => {
			$fields = $fields.append(("budget", budget_json(budget)))
		}
	}
	if !new.title.is_empty() {
		$fields = $fields.append(("title", String(new.title)))
	}
	if !new.metadata.is_empty() {
		$fields = $fields.append(("metadata", Object(new.metadata.map(|(k, v)| (k, String(v))))))
	}
	Ok(Object($fields))
}

user_event_json : ManagedAgents.UserEvent -> JsonValue
user_event_json = |event|
	match event {
		Message(text) => Object([("type", String("user.message")), ("content", Array([Object([("type", String("text")), ("text", String(text))])]))])
		Interrupt => Object([("type", String("user.interrupt"))])
		ToolConfirmation({ tool_use, allow, deny_message }) => {
			base = Object([("type", String("user.tool_confirmation")), ("tool_use_id", String(tool_use.to_str())), ("result", String(if (allow) "allow" else "deny"))])
			if (!allow and !deny_message.is_empty()) base.with_field("deny_message", String(deny_message)) else base
		}
		CustomToolResult({ tool_use, text, is_error }) => {
			base = Object([("type", String("user.custom_tool_result")), ("custom_tool_use_id", String(tool_use.to_str())), ("content", Array([Object([("type", String("text")), ("text", String(text))])]))])
			if (is_error) base.with_field("is_error", Bool(True)) else base
		}
	}

id_field : JsonValue -> Try(ManagedAgents.Id(kind), Str)
id_field = |doc| ManagedAgents.Id.parse(Wire.str_field(doc, "id")).map_err(|_| "the response has no valid id")

read_versioned : JsonValue -> Try({ id : ManagedAgents.AgentId, version : U64 }, Str)
read_versioned = |doc| {
	id = id_field(doc)?
	version = (doc.get("version") ?? Null).as_u64() ? |_| "the agent has no version"
	Ok({ id, version })
}

read_session : JsonValue -> Try(ManagedAgents.Session, Str)
read_session = |doc| {
	id = id_field(doc)?
	status = match Wire.str_field(doc, "status") {
		"idle" => Idle
		"running" => Running
		"rescheduling" => Rescheduling
		"terminated" => Terminated
		other => Other(other)
	}
	metadata = match doc.get("metadata") {
		Ok(Object(fields)) =>
			fields.keep_oks(
				|(key, value)|
					match value {
						String(text) => Ok((key, text))
						_ => Err(NotText)
					},
			)
		_ => []
	}
	Ok({ id, status, metadata, raw: doc })
}

read_event_page : JsonValue -> Try(ManagedAgents.EventPage, Str)
read_event_page = |doc| {
	items = (doc.get("data") ?? Null).as_list() ? |_| "the event list has no data"
	Ok({ events: items.map(event_of), next: next_page(doc) })
}

permission_of : JsonValue -> ManagedAgents.Permission
permission_of = |doc|
	match Wire.str_field(doc, "evaluated_permission") {
		"allow" => Allow
		"ask" => Ask
		"deny" => Deny
		other => Other(other)
	}

stop_of : JsonValue -> ManagedAgents.Stop
stop_of = |doc| {
	stop = doc.get("stop_reason") ?? Object([])
	match Wire.str_field(stop, "type") {
		"end_turn" => EndTurn
		"requires_action" => {
			ids = ((stop.get("event_ids") ?? Array([])).as_list() ?? []).keep_oks(|v| ManagedAgents.Id.parse(v.as_str() ?? ""))
			RequiresAction(ids)
		}
		"retries_exhausted" => RetriesExhausted
		"budget_reached" => BudgetReached
		other => Other(other)
	}
}

content_text : JsonValue -> Str
content_text = |doc| {
	blocks = (doc.get("content") ?? Array([])).as_list() ?? []
	Str.join_with(blocks.keep_oks(|b| if (Wire.str_field(b, "type") == "text") Ok(Wire.str_field(b, "text")) else Err(NotText)), "")
}

## The API gives a cost as whole cents in text.
cents_of : JsonValue -> Try(U64, [Unreadable])
cents_of = |doc| {
	cost = (doc.get("list_cost") ?? Null)
	match cost.get("amount") {
		Ok(String(text)) => U64.from_str(text).map_err(|_| Unreadable)
		Ok(Number(text)) => U64.from_str(text).map_err(|_| Unreadable)
		_ => Err(Unreadable)
	}
}

event_of : JsonValue -> ManagedAgents.Event
event_of = |doc| {
	type = Wire.str_field(doc, "type")
	kind = match type {
		"agent.message" => AgentMessage(content_text(doc))
		"agent.tool_use" => AgentToolUse({ name: Wire.str_field(doc, "name"), permission: permission_of(doc) })
		"agent.mcp_tool_use" => AgentMcpToolUse({ server: Wire.str_field(doc, "mcp_server_name"), name: Wire.str_field(doc, "name"), permission: permission_of(doc) })
		"agent.custom_tool_use" => AgentCustomToolUse({ name: Wire.str_field(doc, "name"), input: doc.get("input") ?? Object([]) })
		"session.status_running" => SessionRunning
		"session.status_idle" => SessionIdle(stop_of(doc))
		"session.status_terminated" => SessionTerminated
		"session.error" => {
			error = doc.get("error") ?? Object([])
			message = Wire.str_field(error, "message")
			SessionError(if (message.is_empty()) Wire.str_field(doc, "message") else message)
		}
		"session.usage" => SessionUsage({ list_cost_cents: cents_of(doc) })
		_ => Other
	}
	processed = match doc.get("processed_at") {
		Ok(String(_)) => True
		_ => False
	}
	{ id: ManagedAgents.Id.parse(Wire.str_field(doc, "id")).map_err(|_| NoId), type, processed, kind, raw: doc }
}

made : Try(a, e) -> a
made = |result|
	match result {
		Ok(value) => value
		Err(_) => crash "ManagedAgents tests: the value is valid"
	}

test_client : ManagedAgents
test_client = made(ManagedAgents.anthropic("sk-test"))

agent_id : ManagedAgents.AgentId
agent_id = made(ManagedAgents.Id.parse("agent_01"))

environment_id : ManagedAgents.EnvironmentId
environment_id = made(ManagedAgents.Id.parse("env_01"))

json : Str -> JsonValue
json = |text| made(JsonValue.parse(text))

expect
	["", "sesn/../x", "sesn_1?x=1", "sesn 1", "s%2F", List.repeat("a", 201) |> Str.join_with("")].all(
		|text|
			match ManagedAgents.Id.parse(text) {
				Ok(id) => id.to_str() == "never"
				Err(InvalidId) => True
			},
	)

expect
	match ManagedAgents.Id.parse("sesn_01AbC-9") {
		Ok(id) => id.to_str() == "sesn_01AbC-9"
		Err(_) => False
	}

expect
	match (ManagedAgents.Budget.from_cents(0), ManagedAgents.Budget.from_cents(1_000_001), ManagedAgents.Budget.from_cents(500)) {
		(Err(InvalidBudget), Err(InvalidBudget), Ok(budget)) => budget.to_cents() == 500
		_ => False
	}

expect {
	req = request(test_client, GET, "/sessions/sesn_1", NoBody)
	names = req.headers().map(|h| "${h.name}=${h.value}")
	req.uri() == "https://api.anthropic.com/v1/sessions/sesn_1"
		and names == ["x-api-key=sk-test", "anthropic-version=2026-10-21", "anthropic-beta=managed-agents-2026-04-01"]
		and req.body() == []
		and req.timeout() == TimeoutMilliseconds(30_000)
}

expect {
	req = request(test_client, POST, "/sessions", Body(Object([("a", Number("1"))])))
	req.headers().any(|h| h.name == "content-type" and h.value == "application/json") and req.body() == "{\"a\":1}".to_utf8()
}

expect {
	new = {
		..ManagedAgents.session(agent_id, environment_id),
		vaults: [made(ManagedAgents.Id.parse("vlt_1"))],
		budget: Limit(made(ManagedAgents.Budget.from_cents(500))),
		title: "run 7",
		metadata: [("run_id", "7")],
	}
	session_body(new) == Ok(json("{\"agent\":\"agent_01\",\"environment_id\":\"env_01\",\"vault_ids\":[\"vlt_1\"],\"budget\":{\"type\":\"limit\",\"max_list_cost\":{\"amount\":\"500\",\"currency\":\"USD\"}},\"title\":\"run 7\",\"metadata\":{\"run_id\":\"7\"}}"))
}

expect session_body(ManagedAgents.session(agent_id, environment_id)) == Ok(json("{\"agent\":\"agent_01\",\"environment_id\":\"env_01\"}"))

expect {
	tool : ManagedAgents.EventId
	tool = made(ManagedAgents.Id.parse("sevt_9"))
	[
		user_event_json(Message("go")),
		user_event_json(Interrupt),
		user_event_json(ToolConfirmation({ tool_use: tool, allow: False, deny_message: "not now" })),
		user_event_json(ToolConfirmation({ tool_use: tool, allow: True, deny_message: "ignored" })),
		user_event_json(CustomToolResult({ tool_use: tool, text: "done", is_error: True })),
	]
		== [
			json("{\"type\":\"user.message\",\"content\":[{\"type\":\"text\",\"text\":\"go\"}]}"),
			json("{\"type\":\"user.interrupt\"}"),
			json("{\"type\":\"user.tool_confirmation\",\"tool_use_id\":\"sevt_9\",\"result\":\"deny\",\"deny_message\":\"not now\"}"),
			json("{\"type\":\"user.tool_confirmation\",\"tool_use_id\":\"sevt_9\",\"result\":\"allow\"}"),
			json("{\"type\":\"user.custom_tool_result\",\"custom_tool_use_id\":\"sevt_9\",\"content\":[{\"type\":\"text\",\"text\":\"done\"}],\"is_error\":true}"),
		]
}

expect page_query(FirstPage) == "?limit=100"
expect ManagedAgents.Page.parse("").is_err() and ManagedAgents.Page.parse("a\nb").is_err() and ManagedAgents.Page.parse("page_2").map_ok(|page| page.to_str()) == Ok("page_2")

expect page_query(Next(ManagedAgents.Page.{ text: "page_a b&c" })) == "?limit=100&page=page_a%20b%26c"

# A page of events in the documented shapes, plus a type this client does not know.
expect {
	body = "{\"data\":[{\"type\":\"session.status_running\",\"id\":\"sevt_1\",\"processed_at\":\"2026-04-07T04:11:30Z\"},{\"type\":\"agent.message\",\"id\":\"sevt_2\",\"content\":[{\"type\":\"text\",\"text\":\"I'll \"},{\"type\":\"text\",\"text\":\"look.\"}],\"processed_at\":\"t\"},{\"type\":\"agent.mcp_tool_use\",\"id\":\"sevt_3\",\"mcp_server_name\":\"reader\",\"name\":\"fetch_page\",\"evaluated_permission\":\"ask\",\"processed_at\":\"t\"},{\"type\":\"session.status_idle\",\"id\":\"sevt_4\",\"stop_reason\":{\"type\":\"requires_action\",\"event_ids\":[\"sevt_3\"]},\"processed_at\":\"t\"},{\"type\":\"user.interrupt\",\"id\":\"\",\"processed_at\":null},{\"type\":\"session.usage\",\"id\":\"sevt_5\",\"list_cost\":{\"amount\":\"123\",\"currency\":\"USD\"},\"processed_at\":\"t\"},{\"type\":\"span.model_request_end\",\"id\":\"sevt_6\",\"processed_at\":\"t\"}],\"next_page\":\"page_2\"}"
	match read_response(Response.from_status(200).with_body(body.to_utf8())) {
		Ok(doc) =>
			match read_event_page(doc) {
				Ok(page) => {
					kinds = page.events.map(|e| e.kind)
					ids = page.events.map(|e| e.id.map_ok(|id| id.to_str()) ?? "-")
					ids == ["sevt_1", "sevt_2", "sevt_3", "sevt_4", "-", "sevt_5", "sevt_6"]
						and page.events.map(|e| e.processed) == [True, True, True, True, False, True, True]
						and (
							match kinds {
								[SessionRunning, AgentMessage("I'll look."), AgentMcpToolUse({ server: "reader", name: "fetch_page", permission: Ask }), SessionIdle(RequiresAction([waiting])), Other, SessionUsage({ list_cost_cents: Ok(123) }), Other] => waiting.to_str() == "sevt_3"
								_ => False
							}
						)
						and page.next.map_ok(|p| p.to_str()) == Ok("page_2")
				}
				Err(_) => False
			}
		Err(_) => False
	}
}

expect {
	stops = ["end_turn", "retries_exhausted", "budget_reached", "new_reason"].map(|t| stop_of(json("{\"stop_reason\":{\"type\":\"${t}\"}}")))
	match stops {
		[EndTurn, RetriesExhausted, BudgetReached, Other("new_reason")] => True
		_ => False
	}
}

expect
	match ManagedAgents.read_event("{\"type\":\"session.error\",\"id\":\"sevt_1\",\"error\":{\"message\":\"MCP server unreachable\"}}") {
		Ok(event) => event.kind == SessionError("MCP server unreachable") and event.type == "session.error" and !event.processed
		Err(_) => False
	}

expect
	match read_event_page(json("{\"data\":[]}")) {
		Ok(page) =>
			page.events.is_empty()
				and (
					match page.next {
						Err(LastPage) => True
						Ok(_) => False
					}
				)
		Err(_) => False
	}

expect
	match read_session(json("{\"id\":\"sesn_1\",\"status\":\"idle\",\"metadata\":{\"run_id\":\"7\",\"n\":1}}")) {
		Ok(s) => s.id.to_str() == "sesn_1" and s.status == Idle and s.metadata == [("run_id", "7")]
		Err(_) => False
	}

expect read_session(json("{\"id\":\"../x\",\"status\":\"idle\"}")) == Err("the response has no valid id")

expect {
	limited = Response.from_status(429).with_body("{\"type\":\"error\",\"error\":{\"type\":\"rate_limit_error\",\"message\":\"Slow down.\"}}".to_utf8()).add_header("retry-after", "3")
	failure = read_response(limited)
	failure == Err(Rejected({ status: 429, kind: "rate_limit_error", message: "Slow down.", retry_after_seconds: Some(3) }))
}

expect read_response(Response.from_status(204)) == Ok(Object([]))

expect
	match ManagedAgents.anthropic("k\nx") {
		Err(InvalidKey) => True
		Ok(_) => False
	}

expect {
	client = made(test_client.with_base_url(" https://gateway.invalid/v1/ "))
	request(client, GET, "/agents", NoBody).uri() == "https://gateway.invalid/v1/agents"
		and test_client.with_base_url("http://127.0.0.1:9/v1").is_err()
		and test_client.with_base_url("http://gateway.invalid/v1").is_err()
		and test_client.with_base_url("https://gateway.invalid/v1?query").is_err()
}

expect {
	req = ManagedAgents.stream_request(test_client, made(ManagedAgents.Id.parse("sesn_1")))
	req.uri() == "https://api.anthropic.com/v1/sessions/sesn_1/events/stream" and req.timeout() == NoTimeout and req.headers().any(|h| h.name == "accept" and h.value == "text/event-stream")
}

expect Str.inspect({ value: test_client }) == "{ value: ManagedAgents(<redacted>) }"
