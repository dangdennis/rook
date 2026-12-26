import rook.Instant
import rook.JsonValue
import Api
import Read
import Stripe
import Webhook

## An event from a verified webhook delivery with a snapshot payload. For a
## destination that sends thin payloads, use `ThinEvent`.
##
## `object` is the object the event is about, as it was when the event
## happened; read it with its resource's `read`, such as
## `CheckoutSessions.read(event.object)`.
##
## ```roc
## event = Event.read(hook.verify(headers, body, now)?)?
## match event.type {
##     "checkout.session.completed" => fulfil!(CheckoutSessions.read(event.object)?)
##     _ => Ok({})
## }
## ```
##
## Stripe shapes an event by the API version of the webhook endpoint, not
## by this package's. An event of another version gives
## `VersionMismatch`, so it is never half read: pin the endpoint to
## `Api.version` when you create it.
##
## `type` is the event's type, such as `customer.updated`. Stripe adds
## types over time, so it stays text.
Event := { id : Stripe.Id([Event]), type : Str, created : Instant, livemode : Bool, object : JsonValue }.{

	read : Webhook.Verified -> Try(Event, [InvalidEvent(Str), VersionMismatch({ expected : Str, got : Str })])
	read = |verified| {
		doc = JsonValue.parse(Str.from_utf8_lossy(verified.body())) ? |InvalidJson(problem)| InvalidEvent("the body is not JSON: ${problem}")
		from_json(doc)
	}

	## Reads an event from JSON you already trust, such as one returned by
	## the events API. Prefer `read` for a webhook delivery.
	from_json : JsonValue -> Try(Event, [InvalidEvent(Str), VersionMismatch({ expected : Str, got : Str })])
	from_json = |doc| {
		object_kind = Read.required(doc, "object", Read.str) ? InvalidEvent
		if object_kind != "event" {
			return Err(InvalidEvent("the object is a ${object_kind}, not an event"))
		}
		version = Read.optional(doc, "api_version", Read.str) ? InvalidEvent
		match version {
			Some(got) if got != Api.version => return Err(VersionMismatch({ expected: Api.version, got }))
			_ => {}
		}
		id = Read.required(doc, "id", Read.id) ? InvalidEvent
		type = Read.required(doc, "type", Read.str) ? InvalidEvent
		created = Read.required(doc, "created", Read.instant) ? InvalidEvent
		livemode = Read.required(doc, "livemode", Read.bool) ? InvalidEvent
		data = Read.required(doc, "data", Read.json) ? InvalidEvent
		object = Read.required(data, "object", Read.json) ? InvalidEvent
		Ok(Event.{ id, type, created, livemode, object })
	}
}

event_json : Str -> Str
event_json = |version| "{\"id\":\"evt_1\",\"object\":\"event\",\"api_version\":\"${version}\",\"type\":\"customer.created\",\"created\":1798765432,\"livemode\":false,\"data\":{\"object\":{\"id\":\"cus_1\",\"object\":\"customer\"}}}"

parsed : Str -> Try(Event, [InvalidEvent(Str), VersionMismatch({ expected : Str, got : Str })])
parsed = |text|
	match JsonValue.parse(text) {
		Ok(doc) => Event.from_json(doc)
		Err(_) => Err(InvalidEvent("not JSON"))
	}

expect
	match parsed(event_json(Api.version)) {
		Ok(event) => event.type == "customer.created" and event.id.to_str() == "evt_1" and event.object.get("id") == Ok(String("cus_1"))
		Err(_) => False
	}

expect
	match parsed(event_json("2024-06-20")) {
		Err(VersionMismatch({ expected, got })) => expected == Api.version and got == "2024-06-20"
		_ => False
	}

expect
	match parsed("{\"id\":\"cus_1\",\"object\":\"customer\"}") {
		Err(InvalidEvent(_)) => True
		_ => False
	}

expect
	match parsed("{\"id\":\"evt_1\",\"object\":\"event\",\"type\":\"customer.created\",\"created\":1,\"livemode\":false}") {
		Err(InvalidEvent(problem)) => problem == "data is missing"
		_ => False
	}
