# HTTP and routing

A route turns an incoming URL into values your handler can use. The same route turns those values back into links. For a first route, start with [Run your first app](quickstart.md).

## Routes with typed parameters

### `Route.Endpoint.href` and `url`

Every `:name` in the path binds to one field in `.params({ ... })`. The template decides the URL's order; the record's order doesn't matter.

```roc test
import rook.Schema

slug = Schema.text({ trim: False, min_bytes: 1, max_bytes: 40 })
chapter = Schema.count({ min: 1, max: 100 })
reader : Route.Endpoint({ slug : Str, chapter : U64 })
reader = Route.get("/read/:slug/chapter/:chapter").params({ slug, chapter })
link = reader.href({ slug: "demo", chapter: 2.U64 })

expect link == Ok("/read/demo/chapter/2")
```

`href` takes the same record the handler receives, validates each field and percent-encodes it. Forget `chapter` and Roc won't compile the call, even when the slug arrives at run time. The result is a `Try(Str, [BadRequest(Str)])`, and `reader.url(...)` gives the same path as a `LocalUrl` ready for `Res.redirect`.

Need a string kept exactly as written, like `"0004"`? Use `.params({ number: Schema.string })` and Rook won't trim it or read it as a number.

When a path or capture name is a string literal, the compiler checks it: `Route.get("/users/:id/:id")`, `Route.get("/a/..")`, `.path("/")` and `.capture_with("Bad Name", codec)` all stop at compile time. For a path you only learn at run time, parse it with `RoutePattern.parse`.

```roc compile_fail Duplicate route capture
invalid = Route.get("/books/:id/pages/:id")
```

## Your own ID types

Give shops and orders different ID types. Then passing a shop ID where an order ID belongs is a compiler error.

```roc
api = Route.mount("/api").mount("/v1")
Ids : { shop : ShopId, order : OrderId }
order : Route.Endpoint(Ids)
order = api.get("/shops/:shop/orders/:order").params({ shop: ShopId.codec, order: OrderId.codec })
files = api.get("/files").wildcard("tail")
web = App.new([order.handle(show_order!), files.handle(download!)])
```

`Route.text`, `Route.slug`, `Route.u64` and `Route.i64` are ready to use. The number codecs accept exactly one spelling, so `/orders/016`, `/orders/+16`, `/orders/0x10` and `/orders/1_6` answer 400 rather than quietly meaning order 16.

To make your own, wrap a built-in codec with `map`. Add `parser_for` and `encoder_for` so the type can sit in a parameter record:

```roc
ShopId :: { value : PathSegment }.{
    codec : Route.PathCodec(ShopId)
    codec = Route.text.map({ wrap: |value| ShopId.{ value }, unwrap: |id| id.value })
    parser_for = codec.parser()
    encoder_for = codec.encoder()
}

OrderId :: { value : U64 }.{
    codec : Route.PathCodec(OrderId)
    codec = Route.u64.map({ wrap: |value| OrderId.{ value }, unwrap: |id| id.value })
    parser_for = codec.parser()
    encoder_for = codec.encoder()
}
```

For anything else, build one with `Route.PathCodec.new({ parse, format, schema, example })`. The `example` is a segment that `parse` accepts, and the compiler checks a literal one, so `example: ".."` won't build.

For `GET /api/v1/shops/acme/orders/42`, the handler gets `{ shop, order }`, and `order.href(input.params)` rebuilds that exact URL. A route with a single capture can use `capture_with("id", Id.codec)`: the handler receives the `Id` itself, and its `href` and `url` can't fail.

## Mounts, wildcards and methods

A mount adds a prefix to matches, links and generated docs. Register the handlers and add access checks separately.

A wildcard at the end of a path takes zero or more segments as a validated `PathTail`, and refuses an encoded slash inside a segment. After a capture, the handler gets the pair `(params, tail)`. When several routes could match, a literal segment beats a capture, and a capture beats a wildcard. HEAD falls back to GET, and App answers OPTIONS and lists the allowed methods on a 405 for you.

## Query strings

### `Route.Query` and `.query`

Attach the decoder to the endpoint before you bind the handler:

```roc
pagination = {
    limit: Schema.count({ min: 1, max: 100 }).default(50),
    offset: Schema.count({ min: 0, max: 100000 }).default(0),
}
posts = Route.get("/posts").query(pagination)
actions = Layer.public([posts.handle(list_posts!)])
routes = Route.registry(actions)
catalog = routes.entries()
```

Each label names a URL parameter, and each count arrives in `input.query` as a `U64`. Defaults fill only the fields that are missing. Bad encoding, a malformed number, overflow or an out-of-range value all answer 400 before your handler runs, and Rook reports every bad field at once: `/posts?limit=0&offset=bad` complains about both.

`posts.href({}, { limit: 50, offset: 100 })` gives `Ok("/posts?offset=100")`: defaults are left out, order follows your descriptor, and an out-of-range count is an error instead of a broken link.

For repeated values such as tags, write a custom `Route.Query` reader, for example `read: |req| Ok(req.query_all("tag"))`. It returns `Ok(value)` or `Err([("field", "message")])`.

`/posts/:id` and `/posts/:slug` conflict and stop the build, while GET and POST can share either path. That check is why `catalog = routes.entries()` lives at module scope; the starter sets it up for you.

## Bodies

### `Body.json` and `Body.form`

With `.query(pagination).body(Body.json(post_schema)).handle(handler!)`, the handler sees the query in `input.query` and reads the body when it's ready with `input.body.read()?`. The wrong media type answers 415, a body that doesn't decode answers 400, and one your schema's `validate` refuses answers 422.

## Typed middleware layers

### `Layer.guard` and `Layer.then`

Use a layer when several routes need the same check. A login layer can turn app state into a context that includes the signed-in reader. A handler behind that layer can ask for that context in its type.

```roc
login_required = Layer.denial(Res.redirect("/login"))
unavailable = Layer.denial(Res.unavailable())

authenticate : Layer(State, ReaderContext)
authenticate = Layer.guard([login_required, unavailable], |req, state| {
    match state.auth.verify!(req) {
        Ok(_) => Ok({ db: state.db, storage: state.storage })
        Err(NotLoggedIn) => Err(login_required)
        Err(Unavailable) => Err(unavailable)
    }
})

vary_cookie : Layer(State, State)
vary_cookie = Middleware.after(|_, res| res.add_vary("Cookie").add_vary("Accept"))

reader = vary_cookie.then(authenticate)
entries = Layer.public(public_actions).concat(reader.routes(reader_actions))
registry = Route.registry(entries)
catalog = registry.entries()
web = App.bind(registry)
```

Compose layers in request order with `.then`. A layer can answer straight away, and the layers outside it still see that response on its way out.

A `Layer.Denial` holds the response the guard sends, and the route docs take their status from it, so what you document and what you send can't drift. List every denial your guard can return.

A layer on a group of routes runs after matching, with the decoded parameters at hand, and its responses show up in the route docs. `web.with_layer(stack)` wraps the whole app before matching, so it also sees 404s, 405s and automatic OPTIONS. Build the stack with `.then` and attach it once, and it reads in request order. Middleware that keeps the context the same, like `Serve.edge(Edge.defaults)` or `Middleware.etag()`, is already a layer.

To serve, pass the layered entries to `Route.registry(entries)` once, then use `Starter.program(routes, init!)` locally or `App.bind(routes)` in a custom server. A small app with no layers can skip all that with `App.new(actions)`. To inspect routes, read `registry.entries()`; for a custom dispatcher, `Route.router(actions)` gives a table with `find`.
