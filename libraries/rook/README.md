# Rook

A web framework for Roc. Handlers are plain functions that return
`Try(Res, err)`, so `?` turns a bad request into a 400 and a missing record
into a 404. Routing, requests, responses, HTML, forms, cookies, sessions and
most middleware are pure, so `roc test` checks them without a server, and a
whole app is tested in-process with `Testing`, database included.

```roc
app [Context, program] {
    pf: platform "https://github.com/dangdennis/rook/releases/download/rook-web-0.1-8f3ba9a/2QhQNqXrK8wxEEnxsGZ4aeu8xvYHjy7nh3hKm6K61z5P.tar.zst",
    rook: "../../libraries/rook/main.roc",
    serve: "../../libraries/rook-server/main.roc",
}

import pf.Server
import rook.App
import rook.Edge
import rook.Html
import rook.Req
import rook.Res
import rook.Schema
import rook.Route
import serve.Serve

State : {}                      # what handlers get (a database, settings)
Context : Serve.Running(State)  # what the platform keeps: the app, built once, and the state

program = Serve.program({ app_name: "hello", web: || web, init!: || Ok({}), config!: || Ok(Server.default_config) })

times = { times: Schema.count({ min: 0, max: 100 }).default(1) }

hello : Route.Endpoint({ name : Str })
hello = Route.get("/hello/:name").params({ name: Schema.text({ trim: False, min_bytes: 1, max_bytes: 80 }) })

web =
    App.new([
        Route.get("/").handle(|_| Ok(Res.text("Hello from Rook"))),
        hello.query(times).handle(hello!),
    ])
        |> App.with_layer(Serve.edge(Edge.defaults))   # see "Security defaults"

hello! = |input| {
    params : { name : Str }
    params = input.params
    query : { times : U64 }
    query = input.query
    Ok(Res.json({ greeting: "Hello, ${params.name}!", times: query.times }))
}
```

`libraries/rook` is the framework and needs no platform. `libraries/rook-server`
runs a Rook app on Rook's [web platform](../../platforms/web/README.md) (Rust,
hyper, Tokio, built on basic-webserver), which also gives handlers SQLite,
PostgreSQL, an HTTP client, files and native static file serving.

```sh
zig build examples/todo    # the example app: http://127.0.0.1:8000
zig build test            # the framework's tests
zig build examples/test   # the example's in-process app tests
zig build examples/smoke  # the example on a real socket, 24 checks over HTTP
zig build examples/bench  # in-process costs and HTTP throughput (with wrk)
```

For Roc 0.1 applications, see [Build apps with Rook](../../tools/README.md) for the stable server manifest, SQL, workflow clients, benchmarks, and the self-hosted manual.

## Contents

- [The modules](#the-modules)
- [Routing](#routing)
- [Requests and responses](#requests-and-responses)
- [Errors become responses](#errors-become-responses)
- [HTML and htmx](#html-and-htmx)
- [Forms and validation](#forms-and-validation)
- [Cookies, sessions and CSRF](#cookies-sessions-and-csrf)
- [Middleware](#middleware)
- [Testing](#testing)
- [Serving](#serving)
- [The todo example](#the-todo-example)
- [Performance](#performance)
- [Security defaults](#security-defaults)
- [Security notes](#security-notes)
- [Design](#design)

## The modules

| Module | What it is |
| --- | --- |
| `Route`, `PathSegment`, `PathTail`, `Slug` | Typed path captures, wildcards, mounted groups, links and method matching; a `Slug` is 1 to 64 bytes of `a`-`z`, `0`-`9` and `-` |
| `RoutePath`, `RoutePattern`, `PathSuffix`, `CaptureName`, `LocalUrl`, `MediaType`, `MediaRange`, `JsonSchema` | Text types that the compiler checks when they are string literals: route paths, capture names, redirect targets, media types and JSON Schemas |
| `Req`, `Res` | The request handlers see (body read, parameters set) and responses with chainable builders |
| `HeaderName`, `CookieName`, `Status` | Response header names, cookie names and statuses; the compiler checks literals |
| `App` | Router + middleware + error handling; `App.handle!` answers a request |
| `Layer` | Compose typed context changes with `.then` and attach the stack to an app or a collection of routes |
| `Middleware` | Combinators (`before`, `after`, `under`) and the built-ins: CORS, security headers, ETag, request ids, logging, method override, auth, ... |
| `Html`, `Attr`, `Htmx` | A typed HTML DSL that escapes by default, attributes that block `javascript:` URLs, and htmx attributes and response headers |
| `AttrName`, `FormMethod`, `Script` | Attribute names, form methods and script text; the compiler checks literals |
| `JsonValue` | Decode external text with `parse_typed` for a known type or `parse` for a dynamic value. For HTTP requests, use `Req.json` to check the media type too. |
| `Body`, `Schema` | Bind form or JSON input to a domain validator and describe its fields in JSON Schema |
| `Output` | Return a domain value or typed failure from a JSON resource and document its HTTP responses |
| `Inertia` | Serve Inertia pages, partial visits and version reloads |
| `Identity` | Resolve application credentials to an authenticated principal, and the `401` that asks for them |
| `Password` | A password that a client sent: no `==`, redacted in `Str.inspect`, compared as a SHA-256 digest in constant time |
| `Schema`, `Body`, `Validate`, `Multipart` | One schema for a form and its JSON API with every field error at once, reusable validators, a linear-time multipart parser |
| `Cookie`, `Session`, `Csrf`, `Secret`, `KeyRing`, `Codec` | Strict cookies, signed cookie sessions with flash messages, CSRF tokens, validated secrets, hex/base64, and SHA-256 digests and MACs that compare in constant time |
| `PathPrefix` | A path prefix such as `/api`, checked when the app compiles |
| `Testing` | An in-process client and assertions for testing whole apps |
| `Uri` | Percent-encoding, query strings, paths |
| `Decimal` | Numbers from text in one spelling: ASCII digits and a `-`; `"0x10"`, `"+5"`, `"1_000"`, `"1e3"` and spaces are refused |
| `Serve` (rook-server) | `program`, `test_program`, `static_files`, `head` for Rook's web platform |

`zig build rook-docs` generates the API reference from the doc comments.

## Routing

Use `App.new(actions)` for a list of public actions. With protected groups or a static catalog, create `routes = Route.registry(entries)` from layered entries, declare `catalog = routes.entries()` at module scope to catch conflicts during compilation, and use `App.bind(routes)`.

The path template sets the order. Each `:name` must match exactly one field in `.params(...)`. Missing and extra fields fail when the catalog is evaluated. Use an explicit `Route.Endpoint(...)` annotation to fix the handler and link argument types.

Declare a route once. Its handler receives the decoded path values in `input.params`. Its `href` function accepts the same type to build a URL.

```roc
api = Route.mount("/api").mount("/v1")
Ids : { shop : ShopId, order : OrderId }
order : Route.Endpoint(Ids)
order = api.get("/shops/:shop/orders/:order").params({ shop: ShopId.codec, order: OrderId.codec })
files = api.get("/files").wildcard("tail")
web = App.new([order.handle(show_order!), files.handle(download!)])
```

For `GET /api/v1/shops/acme/orders/42`, the handler receives `{ shop, order }`. Each capture gives one field, with the same name as the capture. Two captures of the same type cannot change places, because a link names each field: `order.href({ shop: shop_id, order: order_id })`. `href` gives a `Str` for `Attr.href`. `url` gives a `LocalUrl` for `Res.redirect`. For named captures, both return a `Try`, because a value can fail its codec. A route with one capture can use `capture_with("id", Id.codec)`. Its handler receives the `Id` itself, and its `href` and `url` do not fail.

`Route.text` captures any segment as a `PathSegment`. `Route.slug` captures a `Slug` (1 to 64 bytes of `a`-`z`, `0`-`9` and `-`) and answers 400 for other text. `Route.u64` and `Route.i64` capture whole numbers: ASCII digits, with a `-` for a negative `I64`. Each number has one URL, so `/books/016`, `/books/+16`, `/books/0x10` and `/books/1_6` are a 400, not page 16. These four codecs work in `capture_with` and in `params({ page: Route.u64 })`.

For an id type, wrap one of these codecs with `map`. The codec type also needs `parser_for` and `encoder_for` for a named capture:

```roc
OrderId :: { value : Slug }.{
    codec : Route.PathCodec(OrderId)
    codec = Route.slug.map({ wrap: |value| OrderId.{ value }, unwrap: |id| id.value })
    parser_for = codec.parser()
    encoder_for = codec.encoder()
}
```

For other rules, make a codec with `Route.PathCodec.new({ parse, format, schema, example })`. `example` is one segment that `parse` accepts, and the compiler checks a literal one: `example: ".."` does not compile. `PathSegment.from_quote`, `from_slug`, `from_u64` and `from_i64` make segments without a `Try`.

The compiler checks route paths, path suffixes and capture names that are string literals. `Route.get("/users/:id/:id")`, `Route.get("/a/..")`, `.path("/")` and `capture_with("Bad Name", codec)` do not compile. For text that is known only at run time, use `RoutePattern.parse`.

A mount contributes its prefix to matching, links and documentation. It does not register a handler or confer authorization. Guard each protected action. A terminal wildcard consumes zero or more segments as a validated `PathTail`. After a capture, the handler receives the pair `(params, tail)`. A route that ends in a wildcard has no further `path`, `capture_with` or `wildcard`. An encoded slash within a wildcard segment is rejected. A literal segment takes precedence over a capture, then a wildcard. HEAD falls back to GET. App handles OPTIONS and reports allowed methods on a 405.

Each query field needs a default, used only when the parameter is absent. Invalid values return 400. For example, `.query({ page: Schema.count({ min: 1, max: 100 }).default(1) })`. A field without `default` does not compile. A body or response format has a `MediaType` and a `JsonSchema`: `Route.content("application/json", JsonSchema.of({ type: "object" }))`. The compiler rejects a media type that is not lower-case `type/subtype`, and the two arguments cannot change places. A path codec's schema is a `JsonSchema` too, and `JsonSchema.string` is the schema of any text.

A body has a `Body.Schema`: its `JsonSchema` and a `validate` function. `Body.form(post_schema)` and `Body.json(post_schema)` use the same schema for a form and for JSON. The handler reads the body when it needs it:

```roc
Post : { title : Str }
post_schema : Body.Schema(Post, Str)
post_schema = Body.from_field(Schema.object({ required: ["title"], properties: { title: title_field.json_schema() } }, |post| title_field.parse(post.title).map_err(|problem| [("title", problem)])))

api = Route.post("/api/posts").body(Body.json(post_schema)).handle(|input| {
    title = input.body.read()?           # 415, 400 or 422 with the problems by field
    Ok(Res.json({ title }).with_status(201))
})

form = Route.post("/posts").body(Body.form(post_schema)).handle(|input| {
    sent = input.body.input()?           # the form as the user typed it; 415 or 400
    match input.body.validate(sent) {
        Ok(title) => save!(title)
        Err(problems) => Ok(form_again(sent, problems).with_status(422))
    }
})
```

For a low-level service, the same declaration can return a command from its handler. The counter and order workflow use that command to perform platform-specific work.

## Requests and responses

| `Req` | Returns |
| --- | --- |
| `param("id")` | raw capture as `Try(Str, [BadRequest(Str)])`. Use `Route.u64` or `Route.i64` for numeric captures. |
| `query("q")`, `query_all`, `query_flag` | decoded values. Use `req.query("q") ?? ""` for a default. |
| `header("Accept")`, `header_all`, `accepts(type)`, `wants_json()` | case-insensitive headers and negotiation. `accepts` takes a concrete `MediaType` such as `"text/html"`. Use `MediaType.parse` for a runtime string. |
| `content_type()`, `is_json()` | `Try(MediaType, [Missing])` without parameters; compare it with `Ok("application/json")` |
| `cookie("sid")`, `cookies()` | the first cookie of each name |
| `json()` | any type, through Roc's builtin JSON parser: `input : { title : Str }` then `input = req.json()?`; a missing field is a 400 naming it, and so is a body not sent as `application/json` (or `+json`) |
| `form()`, `form_list()`, `text()`, `body()` | urlencoded fields (at most 1,000, else a 400), text, bytes |
| `is_htmx()`, `bearer_token()`, `client_address()`, `time()` | helpers (`client_address()` is the `ClientAddress` that the edge read from the proxy's header, an IP address without a port and with one text for each client, or `Err(Missing)`; `time()` is the `Instant` when the server got the request, or `Err(NoClock)` for a request made in a test without `with_time`) |
| `request_id()` | the ID chosen by the edge, or `Err(Missing)` |

```roc
Res.text("plain")       Res.html("<p>hi</p>")       Res.json(value)
Res.redirect("/login")  # 303, after a form POST; the target is a LocalUrl
Res.redirect(post.url(id))  Res.redirect_external(signed_url)
Res.created("/users/7") Res.no_content()            Res.bad_request("why")

Res.json(user).with_status(201).add_header("Location", "/users/7").cache_for(Duration.minutes(1))
Res.too_many_requests(Duration.seconds(30))   # 429, Retry-After: 30
Html.document_response(page).with_status(429).retry_after(wait).no_store()
```

Responses with `Set-Cookie` always carry `Cache-Control: no-store`, including imported responses and session deletion. Remove all cookies before enabling caching for a public representation.

Times are `Duration` values: `cache_for` sends whole seconds, a part of a
second dropped; `retry_after` rounds up, to at least 1 second, so the client
does not come back too early. Compare two `Duration` or two `Instant` values
with `<`, `>`, `<=` and `>=`.

Header values are stripped of control characters, so text from a request
cannot inject a header. Tests build requests the same way:
`Req.post("/todos").with_json({ title: "x" }).with_cookie("session", c)`.

Response header names are `HeaderName` values and statuses are `Status`
values. The compiler checks each literal, so `add_header("text/css", "x")`
and `with_status(4040)` do not compile. For a name or a status that you know
only at run time, use `HeaderName.parse` or `Status.from_u16`. `res.status()`,
`Route.response`, `Route.located` and `Testing.status` also use `Status`, so
`Testing.status(res, 2000)` does not compile. Compare a status with a literal
(`res.status() == 404`), or use `.to_u16()` for a range
(`res.status().to_u16() >= 500`). Send a cookie
with `res.with_cookie(Cookie.new("sid", id))`, which checks the cookie. A
`Set-Cookie` header name does not compile.

## Errors become responses

`App.error_response`, the default error handler, answers the tags of
`Route.Errors` (as JSON when the client prefers JSON):

| Error | Status |
| --- | --- |
| `NotFound` | 404 |
| `BadRequest(message)`, `InvalidQuery(fields)` | 400 |
| `Unauthorized` / `Forbidden` | 401 / 403 |
| `Conflict(message)` / `Gone` | 409 / 410 |
| `Invalid(List((field, problem)))` | 422 with the field errors |
| `TooLarge` / `TooManyRequests(wait)` / `Unavailable` | 413 / 429 with `Retry-After` / 503 |
| `UnsupportedMedia` | 415, for a body of another media type |
| anything else | 500; logged with the route, no detail sent to the client |

Each of these responses has `Cache-Control: no-store`. For JSON clients, `InvalidQuery` and `Invalid` share one format. A summary appears in `error`, and `errors` lists the affected fields.

```json
{"error":"title is required","errors":[{"field":"title","message":"is required"}]}
```

Use `Res.field_errors(422, errors, Json)` to return this format directly.

```roc
show_todo = Route.get("/todos").capture_with("id", Route.i64).handle(|input| {
    todo = Store.find!(input.context.db, input.params)?
    Ok(Res.json(todo))
})
```

Add your own tags with `App.with_error_handler(|req, err| match err { PaymentRequired => ..., other => App.error_response(req, other) })`.

The server adapter sends `http.error` JSON events to stderr for handler errors rendered as
5xx responses.

Inspection of `Req`, `Res`, `Session`, `Cookie` and `Testing.FormSession` is redacted. Values extracted from them, such as raw headers, URLs or request bodies, are ordinary data. Keep those out of logs.

The access and error loggers share the method, status, matched route
pattern and request ID. Unmatched paths, capture values, query strings, cookies and
application error payloads are omitted. Timed access events include `duration_micros`.

```roc
web
    |> App.with_error_event(|event, err| match err {
        CatalogUnavailable(_) => event.field("error_code", Text("catalog_unavailable"))
        _ => event
    })
    |> App.with_layer(Serve.edge(Edge.defaults))
```

`Serve.edge` writes the timed access event: JSON by default, or `key=value`
text with `log_format: Text` in the `Edge.Config`.

`App.with_logger(sink!)` sends handler errors to an application sink. Applications and
workers can also use the standalone [rook-log package](../rook-log) directly.

## HTML and htmx

```roc
page = Html.page({
    title: "Todos",
    head: [Html.link([Attr.rel("stylesheet"), Attr.href("/assets/app.css")]), Htmx.script],
    body: [
        Html.h1([], [Html.text("Todos for ${user.name}")]),     # text is escaped
        Html.ul([Attr.id("todos")], todos.map(row)),
        Html.when(todos.is_empty(), Html.p([], [Html.text("Nothing to do.")])),
    ],
})
Html.document_response(page)   # 200, text/html, <!DOCTYPE html>
```

A whole page is an `Html.Document`, made by `Html.page` or `Html.document`.
It is a different type from `Html`, so `Html.response(page)` does not
compile: send a page with `Html.document_response` and a fragment with
`Html.response`.

- Text and attribute values are always escaped; `Html.unsafe_raw` is the
  only way to insert markup, and its name says so.
- `Attr.href`, `src`, `action` and other URL attributes replace
  `javascript:`, `vbscript:` and `data:text/html` URLs with
  `about:invalid#blocked`, whatever their case or whitespace.
- Repeated `class` attributes merge; `Attr.classes([("done", todo.done)])`
  adds classes conditionally.
- `Attr.attr(name, value)` takes an `AttrName`. The compiler refuses a name
  that is not valid and a name whose value runs as script, such as
  `onclick`, `srcdoc`, `hx-on:click` or Alpine's `x-on:click`. Escaping
  cannot make interpolated text in a script safe, so script text is a
  `Script`: a string literal only. Use `Attr.script(name, code)`,
  `Htmx.on(event, code)` or `Htmx.trigger(spec)`; put dynamic data in
  `data-*` attributes and read it from the script.
- `Attr.method` takes a `FormMethod`: `"get"`, `"post"` or `"dialog"`. A
  browser sends any other form method as GET, so `Attr.method("delete")`
  does not compile.
- `Html.json_script(id, value)` embeds data safely for scripts.
- Rendering is linear: 100,000 elements in about 25 ms.
- `Htmx` has every `hx-*` attribute (`Htmx.post`, `target`, `swap(OuterHTML)`,
  `trigger`, `vals`, `headers`, `confirm`, ...), the response headers
  (`Htmx.redirect`, `trigger_event`, `retarget`, `reswap`, `vary`) and request
  checks (`req.is_htmx()`, `Htmx.is_boosted`). An htmx handler returns a
  fragment (`Html.response(row)`), a plain request the whole page.
- `Htmx.script` loads the htmx version that Rook pins from a CDN. Allow it in
  the page's policy with `Htmx.script_source`:
  `Csp.same_origin.script_src(["'self'", Htmx.script_source])`.

## Forms and validation

For flat records, `Schema.record` derives the required properties, field parsers and validation errors from one declaration.

```roc test
import rook.Body
import rook.Schema
import rook.Slug

create : Body.Schema({ id : Str, title : Str }, { id : Slug, title : Str })
create = Schema.record({
    id: Route.slug,
    title: Schema.text({ trim: True, min_bytes: 1, max_bytes: 160 }),
})

form = Route.post("/orders").body(Body.form(create))
api = Route.post("/api/orders").body(Body.json(create))

expect (create.validate)({ id: "one", title: "  First  " }) == Ok({ id: "one", title: "First" })
```

Form inputs are strings. For JSON, match raw scalar types to the wire schema. For nested records or cross-field rules use `Schema.object` and `Body.from_field`.

To show a form again with its errors, read the raw input first:

```roc
create! = |input| {
    raw = input.body.input()?
    match input.body.validate(raw) {
        Ok(order) => ...
        Err(errors) => ...                       # [("title", "Enter 1–160 UTF-8 bytes."), ...]
    }
}
```

- Form fields: `Schema.text`, `email`, `checkbox`, `count`, `integer`, `number`
  and `boolean`.
- `Validate` has checks for your own validator, such as one given to
  `Body.fields` or `Schema.object`: `required`, `min_length`, `max_length`, `min`,
  `max`, `one_of`, `email`, `url` and `date`. `Validate.errors_for(errors, "title")`
  gives one field's messages.
- `Multipart.parse_req(req)` reads uploads in one linear pass;
  `Multipart.files` helps store them. The client chooses the file name and
  media type of a part: `part.filename()` gives an `UploadName` and
  `part.content_type()` gives an `UploadType`. Use their `safe()` values to
  store and serve a file (`UploadType.safe` gives a `MediaType`);
  `as_sent()` is for display and logs only.

## Cookies, sessions and CSRF

`Session.config`, `Cookie.signed` and `Cookie.read_signed` take a `KeyRing`. Use `KeyRing.single(secret)` for a single key. Use `Settings.keys!("SECRET_KEY", Hex)` at startup to load the primary key and optional `SECRET_KEY_PREVIOUS`. New cookies always use the primary key. `Session.rekey(req, response, config)` upgrades an existing signature without changing expiration. `Auth.require` does this for verified requests. Remove the previous key when the overlap ends. For a compromise, retire it immediately and revoke affected logins.

```roc
keys = Settings.keys!("SECRET_KEY", Hex) ? Settings.message
session_config = Session.config(keys)
csrf_config = { ..Csrf.config(session_config), exempt: ["/api"] }   # "" or "api" does not compile

# in a handler
session = Session.load(req, ctx.session)              # a tampered cookie loads as empty
(flashes, session2) = session.take_flash()
(token, session3) = Csrf.token(req, session2, ctx.csrf)?
Session.save(Res.html(...), session3.insert("user_id", "7"), ctx.session)

# after a form POST
Session.save(Res.redirect("/"), session.flash({ kind: "notice", message: "Saved." }), ctx.session)
```

- `Cookie` builds `Set-Cookie` headers with safe defaults and refuses invalid
  values and attributes (including `__Host-` and `__Secure-` rules). Its
  name is a `CookieName`: the compiler refuses a literal such as
  `"my session"`, and `CookieName.parse` checks a name from run time.
  `Cookie.signed(name, value, keys, { now: req.time()?, lasts: Duration.days(1) })`
  signs a readable value with its name and expiry. `Cookie.read_signed(req, name, keys)`
  accepts signatures from any key in the ring until the signed expiry. Reissue
  standalone cookies with the current key before retiring the previous key
  if they need to stay valid.
  `req.cookie(name)` and `req.with_cookie(name, value)` also take a
  `CookieName`, so a name and a value in the wrong order do not compile.
  `Cookie.with_path` and `Session.Config.path` take a `PathPrefix`.
- `Session` is a signed cookie (HMAC-SHA256, constant-time comparison) with
  flash messages that show once. It is signed, not encrypted. Its `lifetime`
  is `Sliding(Duration.days(14))` (the default: the browser keeps the cookie
  and each save renews it) or `BrowserSession({ server_max })` (the browser
  forgets the cookie when it closes). `Session.save` refuses a lifetime of
  zero or less: such a config compiles, but each save then gives a 500.
- A `Secret` is at least 32 bytes. A string literal where a `Secret` goes is
  checked when the app compiles; use one only in tests and for local
  development. Load production signing keys with `Settings.keys!("SECRET_KEY", Hex)`.
- A `Csrf` `exempt` entry is a `PathPrefix`. Parse values from the
  environment with `PathPrefix.parse`, which refuses an empty value.
- `Csrf` keeps a secret in the session and puts a masked token in each page
  (`Csrf.hidden_input(token)`, or the `X-CSRF-Token` header for htmx and
  fetch: `Htmx.headers([(Csrf.header_name, token.to_str())])`). A token is a
  `Csrf.Token`, which only `Csrf.token` makes. `Csrf.submitted(req)` gives
  the token that a request sent. `Csrf.middleware(|ctx| ctx.csrf)` answers
  403 to unsafe requests without a valid token. Put it after `Serve.edge`,
  which refuses writes that another site started.

## Middleware

Rook middleware returns a `Layer`. Build a stack with `.then` in request order.
Use `Middleware.before`, `after`, or `around` for pure request and response changes.
Use `Middleware.under(prefix, layer)` or `layer.when(test)` for conditional, context-preserving layers.
For a default cache policy on every API response, use
`Middleware.under("/api", Middleware.after(|_, res| res.default_header("Cache-Control", "no-store")))`.

Pass application data through the layer context. For example, if `verify` returns
`Try(Account, Rejected)`, the handler receives an `Account` in `input.context.account`.

```roc
guard = Middleware.bearer_auth(verify, |ctx, account| { db: ctx.db, account })
entries = Layer.public(open_routes).concat(guard.routes(private_routes))
```

| Middleware | What it does |
| --- | --- |
| `Edge.layer`, `Serve.edge(config)`, `Serve.edge_from(config_of)` | request id, access log, security headers, 403 for cross-site writes, `no-store` on errors; put it first (see [Security defaults](#security-defaults)) |
| `cors(config)` | CORS preflights and response headers, per the Fetch spec. `origins` is `AnyOrigin`, `Origins([...], Credentials)` or `Subdomains([...], Credentials)`; an `Origin` literal such as `"https://app.example"` is checked when the app compiles, and only the last two can send credentials |
| `etag` | `ETag` from the body and `304 Not Modified` for `If-None-Match` |
| `method_override` | an HTML form's `_method=DELETE` routed as `DELETE` |
| `trailing_slash_redirect`, `strip_trailing_slash` | canonical URLs |
| `basic_auth(realm, check, project)`, `bearer_auth(check, project)` | Pass the verified username or typed subject to `project(ctx, subject)`. Both guards reject duplicate authorization headers, document 401 and mark responses private. |
| `require_content_type(types)`, `body_limit(bytes)` | 415 and 413. `types` is a list of `MediaRange` values such as `["application/json", "text/*"]`. Use `MediaRange.parse` for runtime strings. |
| `cache_control(prefix, value)` | default `Cache-Control` by path (`prefix` is a `PathPrefix`) |
| `allowed_hosts(hosts)`, `allowed_hosts_from(hosts_of)` | 400 unless `Host` is one of the app's names (DNS rebinding). `hosts` is a `List(HostPattern)`: a host name such as `"app.example.com"`, `".example.com"` for a name and its subdomains, or an IP address; `Middleware.local_hosts` names this machine |
| `Csrf.middleware(config)` | 403 for unsafe requests without a token |

The first layer in a `.then` chain runs outermost. An app-wide layer sees every request,
404s included. The chain is built once, when the app is.

## Testing

Pure code is tested with `expect`. Handlers have effects, so `Testing` sends
requests through the whole app in-process:

```roc
tests = [
    Testing.test("adding through the form", |client| {
        form = Testing.form_session!(client, "/")?   # load the page like a browser
        res = client.send!(form.post_form("/todos", [("title", "Milk")]))
        Testing.redirects_to(res, "/")?
        page = client.send!(Req.get("/").with_cookie("session", Testing.set_cookie(res, "session")?))
        Testing.body_contains(page, "Added “Milk”.")
    }),
]
```

`Testing.form_session!(client, path)` loads the page at `path` and keeps
every cookie that it sets and the token of its `_csrf` field, as a form on
it needs. `form.post_form(target, fields)` posts a form with them, and
`form.sign(req)` adds the cookies and the `X-CSRF-Token` header (for htmx
and `fetch`). A test of a view that renders a form can use
`Testing.csrf_token`.

`Serve.test_program({ web: || web, init!, tests })` runs them at startup on the real
platform (with a temporary database), prints `ok`/`FAIL` lines and exits with
0 or 1. Assertions (`status`, `header`, `body_contains`, `json`,
`redirects_to`, `set_cookie`, ...) explain what they expected and got.

## Serving

```roc
program = Serve.program({
    app_name: "app",
    web: || web,
    init!: || {
        db = Store.open!("todo.db")?
        Ok({ db: db })
    },
    config!: || Ok(
        Server.default_config
            .with_listen({ host: "0.0.0.0", port: 8080 })
            |> Serve.static_files([{ at: "/assets", dir: "public" }]),
    ),
})
```

- `config!` gives the server settings and `init!` builds the context every
  handler receives. Each runs once, at start-up, and can read the
  environment (see `Settings` below).
- `web` is a function that builds the app, and `Serve` calls it once, at
  start-up. Roc evaluates a top-level value that holds functions each time
  it is used, and the platform uses `program` on every request, so an app
  passed as a plain value would be rebuilt, every route and middleware, for
  each request. The app and your context are what the platform keeps between
  requests: name `Serve.Running(YourContext)` as the app's `Context`.
- Bodies are read in full before the app runs, up to the platform's limit
  (`Server.with_request_body_limit`); larger ones get 413.
- `Serve.static_files` serves directories from the platform's native file
  server (streaming, ETags, ranges, `nosniff`), with no Roc code on the request
  path, so app middleware does not run for them.
  Each `at` is a `RoutePath`, so a literal such as `"/assets"` is checked
  when the app is built.
- 5xx errors are logged to standard error with the method, target and route.
- `Serve.behind_proxy({ port, max_body_bytes })` is a `Server.Config` for an
  app behind a proxy (Railway, Fly.io, a load balancer): it listens on
  `0.0.0.0`, closes a client that stops for 5 seconds while it sends the
  request, keeps an idle connection 60 seconds, lets a request wait 5
  seconds for a handler and a response stop 30 seconds, and gives a
  shutdown 30 seconds to drain and 10 for the hook. It sets only the
  server's timeouts and limits: the edge reads the client address only from
  the header that `Edge.Config`'s `proxy` names (see "Security defaults").
- `Settings` reads the environment at start-up. Each reader trims the value
  and counts an empty value as missing. A reader that refuses a value gives
  `InvalidSetting(message)`. Return it as `Fail(message)` from `init!` or
  `config!`: `Serve.program` logs `<app_name>: cannot start: <message>` and
  stops the start-up with exit code 1:

  ```roc
  config!: || {
      port = Settings.port!("PORT", 8000) ? |InvalidSetting(message)| Fail(message)
      Ok(Serve.behind_proxy({ port, max_body_bytes: 16_384 }))
  },
  init!: || {
      keys = Settings.keys!("SECRET_KEY", Hex) ? |InvalidSetting(message)| Fail(message)
      sync = Settings.millis!("SYNC_MS", Duration.minutes(1)) ? |InvalidSetting(message)| Fail(message)
      origins = Settings.origins!("ORIGIN") ? |InvalidSetting(message)| Fail(message)
      region = Settings.read!("REGION") ?? "auto"
      ...
  },
  ```

  | Reader | Gives |
  | --- | --- |
  | `read!(name)` | the text, or `Err(Missing)` |
  | `port!(name, fallback)` | a port from 1 to 65535 |
  | `millis!(name, fallback)` | a `Duration`, from a whole number of milliseconds, 0 or more |
  | `origins!(name)` | a `List(Origin)`, from origins with commas between them; `[]` when missing |
  | `hosts!(name)` | a `List(HostPattern)`, from host names with commas between them; `[]` when missing |
  | `keys!(name, Hex)` | A key ring from at least 64 hex digits per key (`openssl rand -hex 32`). |
  | `keys!(name, Text)` | A key ring from at least 32 UTF-8 bytes per key. |
  | `dev_keys!(name, format, fallback)` | For local development. Warn and use the fallback only when both keys are absent. |

  Use `Settings.keys_from(name, format, { current, previous })` for custom sources.
  To parse individual keys, use `Secret.from_hex` or `Secret.from_str`.

## The todo example

[`examples/todo`](../../examples/todo) is a todo app over SQLite with both
an HTML interface and a JSON API:

- `Store.roc`: the queries;
- `Views.roc`: the pages, as pure functions with `expect`s;
- `Web.roc`: routes, handlers, middleware and the app's tests;
- `main.roc`: the server, configured from `TODO_DB`, `TODO_SECRET` and
  `TODO_SECURE_COOKIES`;
- `tests.roc`: the in-process tests.

The HTML side uses signed sessions with flash messages, CSRF tokens on every
form and htmx request, form validation that re-renders with errors, and htmx
toggles and deletes that still work without JavaScript. Its pages carry a
strict content security policy (no inline script, htmx from one pinned URL),
HSTS when cookies are `Secure`, and it answers only to localhost names.
`zig build examples/smoke` checks it over real HTTP with a cookie jar (24
checks).

## Performance

Instructions per request, counted with callgrind (deterministic, so they
compare across machines and changes), and requests per second with `wrk` on
the 4-core Linux sandbox this was built in (2 threads, 32 connections, best
of three runs while other work shared the machine, so read the ratios):

| | Instructions | Requests per second |
| --- | --- | --- |
| basic-webserver example, no framework | 51,000 | 26,100 |
| Rook hello with 5 middleware (request id, logger, security headers, ETag, a header) | 123,000 | 33,300 |
| the todo JSON list of 10 rows from SQLite (6 middleware) | 329,000 | 16,200 |
| the todo HTML page: session, CSRF token, SQLite, an 8 KB page (6 middleware) | 1,150,000 | 4,100 |

(The plain example and Rook hello are both near what one machine can
drive through `wrk`; their difference is noise.)

What costs, in order:

- **Building the app per request**, before `Serve.program` took a function:
  a 21-route app spent 441,000 instructions and 239 allocations on `GET /`;
  now 65,000 and 7, whatever the number of routes.
- **Allocation.** The platform links musl, whose allocator is slow, so each
  allocation costs a few hundred instructions. `to_utf8` copies a short string
  (Roc keeps strings up to 23 bytes inline), so the framework reads bytes with
  `Str.contains` and `iter_utf8` instead; header updates move the header list
  rather than copy it.
- **Hashing.** An ETag is a SHA-256 of the body, so `Middleware.etag()` skips
  `no-store` responses (pages with a session and a CSRF token), which nobody
  revalidates.
- **SQLite row decoding** in the platform, about 10,000 instructions a row.
- **Rendering HTML**, one `Str.concat` for every few bytes of output.

In-process, a route lookup costs 0.5 µs and a full dispatch 0.7 µs. Add the
middleware you need, not all of them.

## Security defaults

Put the edge first in every app that serves browsers. In rook-server it is
one call, and `Starter.program` already does it:

```roc
web: || App.bind(routes) |> App.with_layer(Serve.edge(Edge.defaults))
```

For each request, the edge:

1. gives the request an id: a valid incoming `X-Request-Id`, or a new one,
   sent back in `X-Request-Id`;
2. records the client address from the proxy's header, for
   `req.client_address()`;
3. writes one access-log line to standard error: the method, the route
   pattern, the status, the request id and `duration_micros`. Path values,
   the query and headers stay out of the log;
4. adds the security headers: `X-Content-Type-Options: nosniff`,
   `X-Frame-Options: DENY`, `Referrer-Policy`, `Cross-Origin-Opener-Policy`
   and the content security policy `Csp.same_origin`. A header that the app
   set stays as it is;
5. refuses a write that another site started with 403. A request with a
   method other than `GET`, `HEAD`, `OPTIONS` or `TRACE` is refused if
   `Sec-Fetch-Site` is present and is not `same-origin` or `none`, or else
   if `Origin` is present and is not one of the site's origins. A request
   with neither header (a command-line client, a job call) passes. This
   rule is `Middleware.is_cross_site(origins, req)`, which
   `Middleware.method_override` also uses;
6. sends `Cache-Control: no-store` with each response of status 400 or more
   that has no `Cache-Control`, and adds `Cookie` to `Vary` when the request
   had a cookie and the response can be cached (no `no-store`, no
   `private`).

A server without `App` does the same for each request with
`Edge.respond!(effects, config, req, handle!)`. In rook-server,
`Serve.head(request)` gives the request's method, target and headers as a
`Req`, with one `Host` (the authority the platform checked), and
`Serve.stamp!` adds the time and nonce that the request id needs (see the
counter example).

Change the settings in an `Edge.Config`:

```roc
edge = {
    ..Edge.defaults,
    origins: ["https://app.example.com"],   # default []: the request's own Host
    proxy: XRealIp,                         # NoProxy (default), XRealIp or LastForwardedFor
    exempt: ["/hooks"],                     # paths that other sites may write to
    security: {
        ..Middleware.security_defaults,
        content_security_policy: policy,
        strict_transport_security: On({ max_age: Duration.days(365), include_subdomains: Bool.False }),
        permissions_policy: On("camera=(), geolocation=(), microphone=()"),
    },
}
```

- **Headers.** Each header in `security` is a tag, so a misspelt value
  does not compile: `frame_options: SameOrigin`, `referrer_policy:
  NoReferrer`, `opener_policy: SameOriginAllowPopups`. `Off` leaves a header
  out. A `permissions_policy` literal is checked when the app compiles; for
  a value known only at run time, use `Middleware.PermissionsPolicy.parse`.

- **Origins.** With no origins, an `Origin` must have the scheme, host and
  port of the request's `Host`. Name the origins when a proxy in front of the
  app changes `Host`. For a value from the environment, parse it with
  `Origin.parse` at start-up, keep the `Edge.Config` in the
  context, and use `Serve.edge_from(|state| state.edge)`.
- **Proxy.** Name a header only if your proxy sets it (Railway sets
  `X-Real-IP`; a proxy that appends to `X-Forwarded-For` needs
  `LastForwardedFor`). A client can send these headers too, so with
  `NoProxy` the edge reads none of them. `Throttle.per_client` takes the
  `ClientAddress` from `req.client_address()`.
- **Exemptions.** A `PathPrefix` covers itself and the paths below it.
  Exempt only routes that authenticate in another way, such as a signed
  webhook.
- **Policy.** A `Csp` is built from directives, and the compiler checks
  each source literal: `'self'`, `'none'`, a hash, a scheme such as `data:`
  or an origin such as `https://cdn.example.com`. `'unsafe-eval'`,
  `'unsafe-inline'` (except in `style_src`) and nonces do not compile. For a
  source known only at run time, use `Csp.Source.parse`:

  ```roc
  policy = Csp.same_origin.script_src(["'self'", "https://cdn.example.com", Htmx.script_source])
  ```

What the app must still do itself:

- **HSTS.** It is off by default, because it breaks plain-HTTP development.
  Set `strict_transport_security: On({ max_age, include_subdomains })` when
  the app is served only over HTTPS. The todo example builds its
  `Edge.Config` in `init!` and turns HSTS on when its cookies are secure.
- **Frames.** `X-Frame-Options: DENY` and `frame-ancestors 'none'` stop all
  framing. A page that must be framed sets its own `X-Frame-Options` and
  `frame_ancestors`.
- **Sign-in and CSRF tokens.** The edge refuses writes that browsers mark as
  cross-site. It does not authenticate anyone. Use `Csrf` for forms that
  rely on a session cookie, and rook-auth for sign-in and its limits.
- **Host names.** Add `Middleware.allowed_hosts(hosts)` after the edge (see
  below).

rook-server also has the settings that an app reads at start-up
(`Settings`: `origins!` for the edge's origins, `hosts!` for the host
names, and `keys!` for signing keys), and
`Serve.behind_proxy({ port, max_body_bytes })`, the server timeouts for an
app behind a proxy. `behind_proxy` does not set the edge's `proxy`: without
it, `req.client_address()` gives `Err(Missing)` and limits for each client,
such as rook-auth's sign-in limits, do not apply.

## Security notes

- `req.json()` reads only bodies sent as `application/json` (or a `+json`
  type). A page on another site can make a browser post `text/plain`, a
  form or an untyped body without a CORS preflight, but not
  `application/json`, so JSON endpoints exempt from `Csrf` (an API that
  authenticates with a header, or none) cannot be posted to across sites.
- Without `Csrf`, the edge still refuses a write that the browser marks as
  cross-site, or that has an `Origin` other than your site's.
- `req.json()` refuses bodies whose arrays and objects nest more than 512
  deep. Roc's builtin `Json.parse` recurses once per level with no limit, so
  a few kilobytes of brackets overflow the stack and stop the server:
  decode request bodies with `req.json()`, not with `Json.parse` directly.

- Escaping is the default everywhere: HTML text and attributes, URL
  attributes, header values, JSON in `<script>`.
- Sessions are signed, not encrypted: do not store secrets in them. Their
  expiry (from `lifetime`, renewed on each save) is signed into the cookie
  and checked by the server, so a copied cookie stops working when the
  browser's would have; within that time, revoking a session (logging out
  everywhere) needs a server-side store. If you make `lifetime` shorter,
  the server refuses cookies that expire after the new limit.
- `Codec.Digest`, `Codec.Mac` and `Secret` compare in constant time with
  `==` and show as `<redacted>` in `Str.inspect`. A `Password` (from
  `basic_auth` or `Middleware.basic_credentials`) has no `==`: use
  `password.matches(digest)`.
- Use a `__Host-` cookie name for the session when the app owns its domain.
- `Res.redirect`, `redirect_permanent`, `Htmx.redirect` and `Htmx.location`
  take a `LocalUrl`: a path on this site, not `//evil.example`,
  `/\evil.example` or `https:...`. A string literal is checked when the code
  compiles, and a route gives one with `url`. For a target taken from the
  request (a `next` parameter), use `LocalUrl.parse(target) ?? fallback`.
  `Res.redirect_external` is the only redirect to another site; use it only
  for a URL that the app made.
- Add `Middleware.allowed_hosts(hosts)` right after the edge. Without it, DNS rebinding
  makes an attacker's page same-origin with the app (even one listening on
  127.0.0.1 only): it could read pages and CSRF tokens and submit forms.
  Its requests name the attacker's host, which `allowed_hosts` refuses.
  `hosts` is a `List(HostPattern)`: a literal such as
  `"app.example.com"` or `".example.com"` is checked when the app compiles,
  `Settings.hosts!` reads a list from the environment, and
  `Middleware.local_hosts` names this machine (`.localhost`, `127.0.0.1`,
  `[::1]`).
- `Middleware.method_override()` ignores requests the browser marks as
  cross-site, so a form on another site cannot send `DELETE` to a route
  exempt from `Csrf`.
- `Serve` derives the per-request nonce from the time and the request; every
  use mixes it with the app's secret. The platform offers no OS randomness.
- The default content security policy is `Csp.same_origin`: no inline
  scripts or styles. HSTS is off by default (it breaks local HTTP);
  `strict_transport_security: On(...)` in the `SecurityConfig` turns it on.

## Design

- **Pure core, effects at the edges.** The framework performs no effect
  itself: it calls the handlers and the `log!` it is given. That is why so
  much of it is tested with `expect`.
- **Errors are data.** Tags from `?` flow to one error handler.
- **Types do the parsing.** `req.json()` and `Form` decode into the types your
  code uses.
- **No hidden state.** The context `init!` returns is the only state, passed
  to every handler.
