# Create a customer in Stripe. `send!` answers with a fixed response here.
# On basic-cli a real one is `|request| Http.send!(request, {})`.
# Prints: cus_1
app [main!] {
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	pf: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	stripe: "../../libraries/stripe/main.roc",
}

import pf.Stdout
import http.Request
import http.Response
import stripe.Customers
import stripe.Stripe

send! : Request => Try(Response, [Unreachable])
send! = |_| Ok(Response.from_status(200).with_body("{\"id\":\"cus_1\",\"object\":\"customer\",\"created\":1798765432,\"livemode\":false}".to_utf8()))

main! = |_| {
	key = Stripe.SecretKey.parse("sk_test_FAKEKEY0123456789") ? |_| Exit(1)
	idempotency = Stripe.IdempotencyKey.parse("signup-42") ? |_| Exit(1)
	params = { ..Customers.create_params, email: Some("ada@example.com") }
	customer = Customers.create!(Stripe.client(key), params, idempotency, send!) ? |_| Exit(1)
	Stdout.line!(customer.id.to_str())
}
