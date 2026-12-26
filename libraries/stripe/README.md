# Stripe

A client for [Stripe's API](https://docs.stripe.com/api), generated from Stripe's OpenAPI spec. Each resource is a module with typed records and one function per call; the client, keys, ids, errors, retries and webhooks are written by hand.

```roc
import stripe.Stripe
import stripe.Customers

key = Stripe.SecretKey.parse(env_key) ? |_| Fail("STRIPE_SECRET_KEY is not a Stripe key")
client = Stripe.client(key)
idempotency = Stripe.IdempotencyKey.random!(|| Random.seed_u64!())?
params = { ..Customers.create_params, email: Some("ada@example.com"), metadata: Some([("user", "42")]) }
customer = Customers.create!(client, params, idempotency, send!)?
```

`send!` is your platform's HTTP function (`Request => Try(Response, e)`, from [roc-lang/http](https://github.com/roc-lang/http)), so the package runs under basic-cli and the Rook web host, and tests pass a fake one.

Add the URL from a [`stripe` release](https://github.com/dangdennis/rook/releases) to your app's packages as `stripe`, or `libraries/stripe/main.roc` in a Rook checkout.

## Modules

| Module | What it does |
| --- | --- |
| Stripe | `client(key)`, `with_base_url`, `for_account` (Connect), `with_timeout_ms`. `SecretKey` (`sk_`/`rk_`, test or live; `Str.inspect` prints only its prefix), `Id(kind)`, `IdempotencyKey`, `Currency`, `Limit`, `Page`, `Expandable`. `Error(e)` and `describe`, `retry_delay_ms`, and `call!` for an endpoint no module covers yet. |
| Customers | Generated: `create!`, `get!` (a deleted customer is `Deleted(id)`), `update!`, `delete!`, `list!`, and `read` for an expanded or webhook object. |
| CheckoutSessions | Generated: `create!`, `get!`, `list!`, `expire!` and `read`. |
| Charges, Disputes | Generated: `get!`, `list!` and `read`. A refund or dispute event names one of these. |
| Webhook | `from_secret("whsec_...")` and `verify(hook, headers, body, now)`, which checks the `Stripe-Signature` header (HMAC-SHA256, only `v1`, 5 minutes either way) and gives a `Verified` body. |
| Event | `read(verified)`: a snapshot event's id, `type`, `created` and its `data.object`, which you read with the resource's `read`. |
| ThinEvent | `read(verified)`: a thin event's id, `type`, `created`, `context` (the connected account) and `related_object`, the id and API path of the object to look up. |
| Api | Generated: `version`, the API version every request sends as `Stripe-Version`. |

## What the types say

- Each call has a params record and a default to start from (`Customers.create_params`). A request field Stripe requires is an argument of the default, which becomes a function; the rest are `[None, Some(a)]`.
- An update field Stripe can erase is `[Keep, Set(a), Clear]`.
- An id of one resource cannot go where another's is expected, and cannot add `/` or `?` to a URL.
- Enums Stripe sends are open (`Other(Str)`), so a value added in a later API version still reads.
- Every `POST` takes an `IdempotencyKey`. Retry a failed write with the same key: `retry_delay_ms` says if and when.
- Request fields the config does not type (listed in each module's doc) go in `extra`, as form pairs such as `("payment_method_types[0]", "card")`.

## Webhooks

```roc
hook = Webhook.from_secret(env_secret) ? |_| Fail("STRIPE_WEBHOOK_SECRET is not a whsec_ secret")
verified = Webhook.verify(hook, headers, body, now_unix_seconds)?
event = Event.read(verified)?
match event.type {
    "checkout.session.completed" => CheckoutSessions.read(event.object)
    _ => ...
}
```

This reads snapshot events, which carry the object. Pin your webhook endpoint to `Api.version` in the Stripe dashboard: an event sent with another version gives `VersionMismatch`, because the generated readers describe exactly one version.

A destination with thin payloads sends only what changed, and never depends on a version. Read those with `ThinEvent`, then ask for the object's current state:

```roc
event = ThinEvent.read(verified)?
match (event.type, event.related_object) {
    ("v1.charge.refunded", Some(object)) => Charges.get!(client, Stripe.Id.parse(object.id)?, Charges.get_params, send!)
    _ => ...
}
```

Each reader refuses the other kind of event with `InvalidEvent`.

## Calls without a module

`Stripe.call!` reaches any endpoint. A v1 `Post` sends a form. A v2 `PostJson` sends JSON, as the [Accounts v2 API](https://docs.stripe.com/api/v2/core/accounts) needs:

```roc
body = Object([("display_name", String("Studio")), ("dashboard", String("full"))])
account = client.call!({ method: PostJson(idempotency, body), path: "/v2/core/accounts", form: [] }, send!)?
```

Both give the response as a `rook.JsonValue`.

## Generating

The resource modules come from [`generate/main.roc`](generate/main.roc), a Roc app that holds the config (which resources, which methods under which names, which nested objects get types) and the pinned spec's URL and SHA-256. The generator itself is the [`sdkgen`](https://github.com/dangdennis/rook/blob/main/libraries/sdkgen/README.md) package.

```sh
mise exec -- zig build stripe/generate   # rewrite Api.roc and the resource modules
mise exec -- zig build stripe/check      # fail if they differ from what the spec and config make
mise exec -- zig build stripe/test       # the calls against Stripe's fixtures, through a fake send!
```

The spec (10 MB) is not committed: the generator downloads it once with curl into `.cache/stripe/` and refuses it unless its SHA-256 matches. To move to a new API version, change the URL and hash in `generate/main.roc`, run `stripe/generate`, and read the diff.

## Tests

`tests/main.roc` sends every call through a fake `send!` that answers with Stripe's own fixtures (`tests/fixtures/`, from `fixtures3.json` in the pinned spec commit) only when the method, URL, body and headers are exactly the expected ones. No test uses a Stripe key or the network.

## License

Rook's [license](https://github.com/dangdennis/rook/blob/main/LICENSE) covers this package. The generated modules and test fixtures take text and examples from [stripe/openapi](https://github.com/stripe/openapi), under this license:

```text
The MIT License

Copyright (c) 2011- Stripe, Inc. (https://stripe.com)

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
```
