app [main!] {
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	rook: "../../rook/main.roc",
	stripe: "../main.roc",
}

import pf.Path
import pf.Stderr
import pf.Stdout
import http.Request
import http.Response
import rook.Codec
import stripe.Stripe
import stripe.Customers
import stripe.Charges
import stripe.CheckoutSessions
import stripe.Disputes
import stripe.Event
import stripe.ThinEvent
import stripe.Webhook

## Checks the Stripe package as a built app: every call goes through a
## fake `send!` that answers with Stripe's fixtures only when the request
## is exactly the expected one, so these checks cover the generated form
## encoding, the headers and the response readers. No network, no keys.
## Run from the repository's root: `zig build stripe/test`.
main! = |_args| {
	customer = fixture!("customer.json")?
	session = fixture!("checkout_session.json")?
	charge = fixture!("charge.json")?
	dispute = fixture!("dispute.json")?
	results = [
		create_customer!(customer),
		update_customer!(customer),
		get_deleted_customer!({}),
		list_customers!(customer),
		create_checkout_session!(session),
		card_error!({}),
		server_error!({}),
		get_charge!(charge),
		get_dispute!(dispute),
		create_account!({}),
		webhook_event!(session),
		thin_event!({}),
	]
	failures = results.keep_oks(
		|result|
			match result {
				Ok(_) => Err(Passed)
				Err(problem) => Ok(problem)
			},
	)
	for problem in failures {
		_ = Stderr.line!("FAIL ${problem}")
	}
	if failures.is_empty() {
		Stdout.line!("All ${results.len().to_str()} Stripe checks passed.") ? |_| Exit(1)
		Ok({})
	} else {
		Err(Exit(1))
	}
}

fixture! : Str => Try(Str, [Exit(I32)])
fixture! = |name| {
	path = "libraries/stripe/tests/fixtures/${name}"
	match Path.read_utf8!(Path.utf8(path)) {
		Ok(text) => Ok(text)
		Err(_) => {
			_ = Stderr.line!("cannot read ${path}; run from the repository's root")
			Err(Exit(1))
		}
	}
}

client : Stripe
client = match Stripe.SecretKey.parse("sk_test_FAKEKEY0123456789") {
	Ok(key) => Stripe.client(key)
	Err(_) => crash "the test key parses: it has the sk_test_ prefix and only letters and digits"
}

idempotency : Stripe.IdempotencyKey
idempotency = match Stripe.IdempotencyKey.parse("test-key-1") {
	Ok(key) => key
	Err(_) => crash "the test idempotency key parses: it is short visible ASCII"
}

## What a request must be for the fake Stripe to answer it.
Expected : { method : Str, uri : Str, body : Str }

## A send function that answers `status` and `body` to the expected
## request, and 400 with what differed to any other.
fake : Expected, U16, Str, List((Str, Str)) -> (Request => Try(Response, [Unreachable]))
fake = |expected, status, body, headers| |request| {
	got = { method: request.method_str(), uri: request.uri(), body: Str.from_utf8_lossy(request.body()) }
	auth = request.headers().any(|h| h.name == "authorization" and h.value == "Bearer sk_test_FAKEKEY0123456789")
	version = request.headers().any(|h| h.name == "stripe-version" and !h.value.is_empty())
	if got == expected and auth and version {
		Ok(headers.fold(Response.from_status(status).with_body(body.to_utf8()), |response, (name, value)| response.add_header(name, value)))
	} else {
		Ok(Response.from_status(400).with_body("{\"error\":{\"type\":\"invalid_request_error\",\"message\":\"unexpected request ${Str.inspect(got)}, auth ${Str.inspect(auth)}, version ${Str.inspect(version)}\"}}".to_utf8()))
	}
}

## A call's failure as a test failure.
failed : Str, Stripe.Error(e) -> Try({}, Str)
failed = |name, error| Err("${name}: ${Stripe.describe(error)}")

create_customer! : Str => Try({}, Str)
create_customer! = |fixture| {
	params = { ..Customers.create_params, email: Some("ada@example.com"), metadata: Some([("user", "42")]), expand: [Tax] }
	send! = fake({ method: "POST", uri: "https://api.stripe.com/v1/customers", body: "email=ada%40example.com&metadata%5Buser%5D=42&expand%5B0%5D=tax" }, 200, fixture, [])
	match Customers.create!(client, params, idempotency, send!) {
		Ok(customer) if customer.id.to_str() == "cus_QXg1o8vcGmoR32" and customer.balance == Some(0) and customer.livemode == False => Ok({})
		Ok(customer) => Err("create_customer: read ${customer.id.to_str()}")
		Err(error) => failed("create_customer", error)
	}
}

## `Keep` sends nothing and `Clear` sends an empty value.
update_customer! : Str => Try({}, Str)
update_customer! = |fixture| {
	id = Stripe.Id.parse("cus_QXg1o8vcGmoR32") ? |_| "update_customer: the id parses"
	params = { ..Customers.update_params, name: Set("Ada Lovelace"), business_name: Clear }
	send! = fake({ method: "POST", uri: "https://api.stripe.com/v1/customers/cus_QXg1o8vcGmoR32", body: "business_name=&name=Ada%20Lovelace" }, 200, fixture, [])
	match Customers.update!(client, id, params, idempotency, send!) {
		Ok(_) => Ok({})
		Err(error) => failed("update_customer", error)
	}
}

## Getting a deleted customer answers its id, not a half-read customer.
get_deleted_customer! : {} => Try({}, Str)
get_deleted_customer! = |{}| {
	id = Stripe.Id.parse("cus_gone") ? |_| "get_deleted_customer: the id parses"
	send! = fake({ method: "GET", uri: "https://api.stripe.com/v1/customers/cus_gone", body: "" }, 200, "{\"deleted\":true,\"id\":\"cus_gone\",\"object\":\"customer\"}", [])
	match Customers.get!(client, id, Customers.get_params, send!) {
		Ok(Deleted(gone)) if gone.to_str() == "cus_gone" => Ok({})
		Ok(_) => Err("get_deleted_customer: not read as deleted")
		Err(error) => failed("get_deleted_customer", error)
	}
}

list_customers! : Str => Try({}, Str)
list_customers! = |fixture| {
	after = Stripe.Id.parse("cus_before") ? |_| "list_customers: the id parses"
	limit = Stripe.Limit.from_u64(2) ? |_| "list_customers: 2 is a limit"
	page = "{\"object\":\"list\",\"url\":\"/v1/customers\",\"has_more\":true,\"data\":[${fixture}]}"
	send! = fake({ method: "GET", uri: "https://api.stripe.com/v1/customers?email=ada%40example.com&limit=2&expand%5B0%5D=data.tax&starting_after=cus_before", body: "" }, 200, page, [])
	params = { ..Customers.list_params, email: Some("ada@example.com"), limit: Some(limit), expand: [Tax] }
	match Customers.list!(client, params, After(after), send!) {
		Ok({ items: [only], next: After(next) }) if next.to_str() == only.id.to_str() => Ok({})
		Ok(_) => Err("list_customers: wrong page")
		Err(error) => failed("list_customers", error)
	}
}

create_checkout_session! : Str => Try({}, Str)
create_checkout_session! = |fixture| {
	item = { ..CheckoutSessions.create_line_items_params, price: Some("price_123"), quantity: Some(2) }
	params = {
		..CheckoutSessions.create_params,
		mode: Some(Subscription),
		line_items: Some([item]),
		success_url: Some("https://example.com/done?session={CHECKOUT_SESSION_ID}"),
		extra: [("payment_method_options[card][request_three_d_secure]", "any")],
	}
	body = "line_items%5B0%5D%5Bprice%5D=price_123&line_items%5B0%5D%5Bquantity%5D=2&mode=subscription&success_url=https%3A%2F%2Fexample.com%2Fdone%3Fsession%3D%7BCHECKOUT_SESSION_ID%7D&payment_method_options%5Bcard%5D%5Brequest_three_d_secure%5D=any"
	send! = fake({ method: "POST", uri: "https://api.stripe.com/v1/checkout/sessions", body }, 200, fixture, [])
	match CheckoutSessions.create!(client, params, idempotency, send!) {
		Ok(session) =>
			match (session.mode, session.status, session.url) {
				(Payment, Some(Open), Some(url)) if url.starts_with("https://checkout.stripe.com/") => Ok({})
				_ => Err("create_checkout_session: fields read wrong")
			}
		Err(error) => failed("create_checkout_session", error)
	}
}

card_error! : {} => Try({}, Str)
card_error! = |{}| {
	body = "{\"error\":{\"type\":\"card_error\",\"code\":\"card_declined\",\"decline_code\":\"insufficient_funds\",\"message\":\"Your card has insufficient funds.\"}}"
	send! = fake({ method: "POST", uri: "https://api.stripe.com/v1/customers", body: "" }, 402, body, [("Request-Id", "req_123"), ("Stripe-Should-Retry", "false")])
	result = Customers.create!(client, Customers.create_params, idempotency, send!)
	match result {
		Err(Rejected(api)) => {
			described = Stripe.describe(Rejected(api))
			retry = Stripe.retry_delay_ms(Rejected(api), 0)
			if api.kind == Card and api.decline_code == Some("insufficient_funds") and retry == GiveUp and described.contains("req_123") and !described.contains("FAKEKEY") {
				Ok({})
			} else {
				Err("card_error: read as ${described}")
			}
		}
		_ => Err("card_error: not rejected")
	}
}

server_error! : {} => Try({}, Str)
server_error! = |{}| {
	id = Stripe.Id.parse("cs_1") ? |_| "server_error: the id parses"
	send! = fake({ method: "GET", uri: "https://api.stripe.com/v1/checkout/sessions/cs_1", body: "" }, 500, "upstream failed", [])
	match CheckoutSessions.get!(client, id, CheckoutSessions.get_params, send!) {
		Err(failure) if Stripe.retry_delay_ms(failure, 1) == Retry(1_000) => Ok({})
		_ => Err("server_error: not retried")
	}
}

## A charge on a connected account, with the payment behind it in full.
get_charge! : Str => Try({}, Str)
get_charge! = |fixture| {
	id = Stripe.Id.parse("ch_1PgafuB7WZ01zgkWXYmPNZs8") ? |_| "get_charge: the id parses"
	send! = fake({ method: "GET", uri: "https://api.stripe.com/v1/charges/ch_1PgafuB7WZ01zgkWXYmPNZs8?expand%5B0%5D=payment_intent", body: "" }, 200, fixture, [])
	match Charges.get!(client, id, { ..Charges.get_params, expand: [PaymentIntent] }, send!) {
		Ok(charge) if charge.id.to_str() == id.to_str() and charge.amount_refunded == 0 and !charge.disputed and charge.payment_intent == None => Ok({})
		Ok(_) => Err("get_charge: read wrong")
		Err(error) => failed("get_charge", error)
	}
}

## A dispute names the charge it is about.
get_dispute! : Str => Try({}, Str)
get_dispute! = |fixture| {
	id = Stripe.Id.parse("dp_1Pgc71B7WZ01zgkWMevJiAUx") ? |_| "get_dispute: the id parses"
	send! = fake({ method: "GET", uri: "https://api.stripe.com/v1/disputes/dp_1Pgc71B7WZ01zgkWMevJiAUx", body: "" }, 200, fixture, [])
	match Disputes.get!(client, id, Disputes.get_params, send!) {
		Ok(dispute) =>
			match dispute.charge {
				Id(charge) if charge.to_str() == "ch_1PgafuB7WZ01zgkWXYmPNZs8" => Ok({})
				_ => Err("get_dispute: read wrong")
			}
		Err(error) => failed("get_dispute", error)
	}
}

## A v2 call sends JSON through `call!`.
create_account! : {} => Try({}, Str)
create_account! = |{}| {
	body = Object([("display_name", String("Studio")), ("dashboard", String("full"))])
	send! = fake({ method: "POST", uri: "https://api.stripe.com/v2/core/accounts", body: "{\"display_name\":\"Studio\",\"dashboard\":\"full\"}" }, 200, "{\"id\":\"acct_1\",\"object\":\"v2.core.account\"}", [])
	match client.call!({ method: PostJson(idempotency, body), path: "/v2/core/accounts", form: [] }, send!) {
		Ok(account) if account.get("id") == Ok(String("acct_1")) => Ok({})
		Ok(_) => Err("create_account: read wrong")
		Err(error) => failed("create_account", error)
	}
}

## A signed thin delivery reads as the object to look up.
thin_event! : {} => Try({}, Str)
thin_event! = |{}| {
	secret = "whsec_test_0123456789abcdefghijklmnop"
	body = "{\"id\":\"evt_1\",\"object\":\"v2.core.event\",\"type\":\"v1.charge.refunded\",\"created\":\"2026-12-16T09:30:00.000Z\",\"livemode\":false,\"context\":\"acct_1\",\"related_object\":{\"id\":\"ch_1\",\"type\":\"charge\",\"url\":\"/v1/charges/ch_1\"}}".to_utf8()
	signature = Codec.hex_encode(Codec.hmac_sha256(secret.to_utf8(), "1798765432.".to_utf8().concat(body)))
	hook = Webhook.from_secret(secret) ? |_| "thin_event: the secret parses"
	verified = hook.verify([{ name: "Stripe-Signature", value: "t=1798765432,v1=${signature}" }], body, 1_798_765_440) ? |_| "thin_event: the signature checks out"
	event = ThinEvent.read(verified) ? |_| "thin_event: the event reads"
	match event.related_object {
		Some(object) if object.id == "ch_1" and event.type == "v1.charge.refunded" and event.context == Some("acct_1") => Ok({})
		_ => Err("thin_event: read wrong")
	}
}

## A delivery signed like Stripe signs one reads as an event whose object
## is a checkout session.
webhook_event! : Str => Try({}, Str)
webhook_event! = |fixture| {
	secret = "whsec_test_0123456789abcdefghijklmnop"
	stamp = 1_798_765_432
	body = "{\"id\":\"evt_1\",\"object\":\"event\",\"api_version\":\"2026-12-16.endive\",\"type\":\"checkout.session.completed\",\"created\":${stamp.to_str()},\"livemode\":false,\"data\":{\"object\":${fixture}}}".to_utf8()
	signature = Codec.hex_encode(Codec.hmac_sha256(secret.to_utf8(), "${stamp.to_str()}.".to_utf8().concat(body)))
	headers = [{ name: "Stripe-Signature", value: "t=${stamp.to_str()},v1=${signature}" }]
	hook = Webhook.from_secret(secret) ? |_| "webhook_event: the secret parses"
	verified = hook.verify(headers, body, stamp + 10) ? |_| "webhook_event: the signature checks out"
	event = Event.read(verified) ? |_| "webhook_event: the event reads"
	session = CheckoutSessions.read(event.object) ? |InvalidResponse(problem)| "webhook_event: ${problem}"
	if event.type == "checkout.session.completed" and session.id.to_str().starts_with("cs_test_") {
		Ok({})
	} else {
		Err("webhook_event: read wrong")
	}
}
