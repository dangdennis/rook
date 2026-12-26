import rook.JsonValue
import Read
import Stripe
import Webhook

## A thin event from a verified webhook delivery. It says what happened and
## to which object, without the object itself, so ask the API for the
## object's current state:
##
## ```roc
## event = ThinEvent.read(hook.verify(headers, body, now)?)?
## match (event.type, event.related_object) {
##     ("v1.charge.refunded", Some(object)) => Charges.get!(client, Stripe.Id.parse(object.id)?, Charges.get_params, send!)
##     _ => ...
## }
## ```
##
## An event destination sends these when its payload style is thin. They
## have no API version, so an upgrade of this package cannot stop them from
## being read. A snapshot event gives `InvalidEvent`: read it with `Event`.
##
## - `type` stays text, because Stripe adds types over time. The thin form
##   of a v1 event starts with `v1.`, such as
##   `v1.checkout.session.completed`.
## - `created` is the time as Stripe writes it, in RFC 3339:
##   `2026-12-16T09:30:00.000Z`.
## - `context` is the account the event happened in, such as the connected
##   account's `acct_` id with Stripe Connect.
## - `related_object` is what the event is about. `url` is its API path.
ThinEvent := {
	id : Stripe.Id([Event]),
	type : Str,
	created : Str,
	livemode : Bool,
	context : [None, Some(Str)],
	related_object : [None, Some({ id : Str, type : Str, url : Str })],
}.{

	read : Webhook.Verified -> Try(ThinEvent, [InvalidEvent(Str)])
	read = |verified| {
		doc = JsonValue.parse(Str.from_utf8_lossy(verified.body())) ? |InvalidJson(problem)| InvalidEvent("the body is not JSON: ${problem}")
		from_json(doc)
	}

	## Reads an event from JSON you already trust, such as one returned by
	## the v2 events API. Prefer `read` for a webhook delivery.
	from_json : JsonValue -> Try(ThinEvent, [InvalidEvent(Str)])
	from_json = |doc| {
		object_kind = Read.required(doc, "object", Read.str) ? InvalidEvent
		if object_kind != "v2.core.event" {
			return Err(InvalidEvent("the object is ${object_kind}, not v2.core.event"))
		}
		id = Read.required(doc, "id", Read.id) ? InvalidEvent
		type = Read.required(doc, "type", Read.str) ? InvalidEvent
		created = Read.required(doc, "created", Read.str) ? InvalidEvent
		livemode = Read.required(doc, "livemode", Read.bool) ? InvalidEvent
		context = Read.optional(doc, "context", Read.str) ? InvalidEvent
		related_object = Read.optional(doc, "related_object", read_related) ? InvalidEvent
		Ok(ThinEvent.{ id, type, created, livemode, context, related_object })
	}
}

read_related : JsonValue -> Try({ id : Str, type : Str, url : Str }, Str)
read_related = |doc|
	Ok({
		id: Read.required(doc, "id", Read.str)?,
		type: Read.required(doc, "type", Read.str)?,
		url: Read.required(doc, "url", Read.str)?,
	})

parsed : Str -> Try(ThinEvent, [InvalidEvent(Str)])
parsed = |text|
	match JsonValue.parse(text) {
		Ok(doc) => ThinEvent.from_json(doc)
		Err(_) => Err(InvalidEvent("not JSON"))
	}

expect
	match parsed("{\"id\":\"evt_1\",\"object\":\"v2.core.event\",\"type\":\"v1.charge.refunded\",\"created\":\"2026-12-16T09:30:00.000Z\",\"livemode\":false,\"context\":\"acct_1\",\"related_object\":{\"id\":\"ch_1\",\"type\":\"charge\",\"url\":\"/v1/charges/ch_1\"}}") {
		Ok(event) =>
			event.id.to_str() == "evt_1"
				and event.type == "v1.charge.refunded"
				and event.created == "2026-12-16T09:30:00.000Z"
				and !event.livemode
				and event.context == Some("acct_1")
				and event.related_object == Some({ id: "ch_1", type: "charge", url: "/v1/charges/ch_1" })
		Err(_) => False
	}

# An event about the platform itself can have no context and no object.
expect
	match parsed("{\"id\":\"evt_1\",\"object\":\"v2.core.event\",\"type\":\"v2.core.example\",\"created\":\"2026-12-16T09:30:00.000Z\",\"livemode\":true,\"context\":null}") {
		Ok(event) => event.livemode and event.context == None and event.related_object == None
		Err(_) => False
	}

# A snapshot event is refused, not half read.
expect
	match parsed("{\"id\":\"evt_1\",\"object\":\"event\",\"type\":\"charge.refunded\",\"created\":1798765432,\"livemode\":false}") {
		Err(InvalidEvent(problem)) => problem == "the object is event, not v2.core.event"
		_ => False
	}

expect
	match parsed("{\"id\":\"evt_1\",\"object\":\"v2.core.event\",\"type\":\"v1.charge.refunded\",\"created\":\"2026-12-16T09:30:00.000Z\",\"livemode\":false,\"related_object\":{\"id\":\"ch_1\"}}") {
		Err(InvalidEvent(problem)) => problem == "related_object: type is missing"
		_ => False
	}
