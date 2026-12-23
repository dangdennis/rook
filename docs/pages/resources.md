# Generated resources

Look up what the generator writes, how forms are decoded, and the layouts you can choose. To create and submit an order first, use [Add an order form](features.md).

## Types at the boundary

Each detail route decodes its last path segment into the feature's own `Id` type, so an invoice ID passed to an order link won't compile. Links come from the route's `href` and redirects from its `url`:

```roc
match Orders.Id.parse("first") {
    Ok(id) => Ok(Orders.show.href(id))
    Err(error) => Err(error)
}
```

In the generated feature, the form and JSON endpoint share a schema. `Body.Schema(RawInput, ValidatedInput)` pairs what arrives on the wire with your domain checks, and `Schema.record({ id: Id.codec, title: title_field })` derives it from the fields themselves. Declare the HTML form with `.body(Body.form(create_body))` and the JSON endpoint with `.body(Body.json(create_body))`, and both validate the same way, report every error together and describe themselves to OpenAPI.

Form fields are text, so each field of `RawInput` must be a `Str`; anything else won't compile. Missing fields arrive as empty strings, unknown ones are ignored, and a repeated field keeps its last value. If you need the raw pairs, `Body.form_with(create_body, from_pairs)` hands them to you.

To show a validation error without losing what the user typed, call `input.body.input()?` for the `RawInput`, then `input.body.validate(raw)`, and you can redisplay the form with the user's text intact. A handler that doesn't need that can call `input.body.read()?`, which answers 422 itself. The wrong media type is a 415, and a body that doesn't decode is a 400.

In `Orders.roc`, `Schema.text({ trim: True, min_bytes: 1, max_bytes: 160 })` sets the title limit for both forms and JSON. It counts UTF-8 bytes after trimming. Use `field.parse(value)` to check a value you already decoded, and `field.json_schema()` to get its OpenAPI schema.

| JSON type | Rook field | Roc input |
| --- | --- | --- |
| string | `Schema.text({ trim: True, min_bytes: 1, max_bytes: 160 })` | `Str` |
| integer | `Schema.integer({ min: -10, max: 10 })` | `I64` |
| number | `Schema.number({ min: 0, max: 100 })` | `F64` |
| boolean | `Schema.boolean` | `Bool` |
| null | `Schema.null` | `Schema.Null` |
| array | `Schema.array(item)` | A list of the item's input type |
| object | `Schema.object({ required, properties }, validate)` | The app's record type |

Number bounds include their ends. Arrays check each item in order and stop at the first error, and objects take a validator for the whole record.

## Typed routes, briefly

Every route in a feature works the way [HTTP and routing](routing.md) describes: the handler receives typed `input.params`, and `href` takes the same value to build the link. In the shop's single-capture detail route that value is an `Orders.Id`, not a record. A generated feature's `Id` wraps a `Slug` (1 to 64 bytes of `a`-`z`, `0`-`9` and `-`), so malformed IDs answer 400 before your code runs. Deciding whether an ID exists, and whether this user may see it, is still your call. The Tool Crib app in `apps/toolcrib/CatalogWeb.roc` shows a complete handler.

## See every route

From the Rook repository root, build the CLI if you haven't already, then inspect the checked-in shop:

```sh
zig build tools
./zig-out/bin/rook -C examples/shop routes
./zig-out/bin/rook -C examples/shop openapi > openapi.json
```

The routes command prints a table including `GET /orders`. The second writes JSON to `openapi.json` in the repository root. To exercise the shop over HTTP, run `zig build rook/test-shop` with port 8000 free.

Both inspection commands run your compiled app in a mode that exits before it touches a database or a port. The OpenAPI 3.1 document covers every endpoint, path and query parameter, body type, response, status and redirect, straight from the declarations in your code, so it stays honest as you change them.

## Grow the feature

Pull code out when another feature needs a domain operation or the view gets hard to follow, not before. Later resources keep extending the starter's actions and migrations, and the generator won't overwrite a feature that already exists or start-up code it doesn't recognise. If your entry point is custom, copy the imports, action registry, migration list and inspection hook from `apps/storefront/main.roc`.

Handlers get a record with `params`, `request` and `context`; start-up returns `{ db: db }`, so a feature reads `input.context.db`. Describe an operation with `route.document({ name, body, responses })`, or `.document({ name, responses })` when the route already declares its body.

## Choose the smallest layout that works

Start with a handler in `main.roc`. Generate a resource once it needs an ID, validation, links, views or storage. That gives you one Roc file and one migration. When the HTTP layer and storage need to change independently, run `rook generate Invoice --layout context` from the generated app. This writes `Invoices.roc` for the HTTP interface and domain types, `InvoicesStore.roc` for the database, and a migration, so other features can call the domain without depending on its handlers. There's no directory magic and no mandatory layering; move functions when they gain a second caller.

Annotate the row type you expect and Roc type-checks every caller. Column names and runtime types still need a test against both migrated databases.

### Owner-scoped features

Use an owner-scoped resource when different owners can have records with the same ID. Every scoped read and write includes the owner in its SQL, and the migration makes `(owner, id)` the primary key, so two owners can both have an invoice called `first`. Set `ROOK_PRINCIPALS` to a JSON array of owner and token records before you start the app, and use distinct random tokens over TLS. That registry suits a small trusted group; swap in your own login or sessions for real users. Leave out `--write-access` and writes stay denied, and the generator never turns a public resource private for you, because only you know who owns the rows that already exist.

Owner scope also adds `/shops/:shop/<resource>/:id`, with distinct Roc types for both IDs. For a JSON detail endpoint, `Output.resource` takes a name, a schema and a typed lookup, renders the response and documents the same statuses in OpenAPI.

## HTML and HTTP response helpers

`Attr.attr` refuses attribute names that run script, like `onclick` or `hx-on:click`. `Attr.script`, `Htmx.on` and `Htmx.trigger` accept only string literals, so user data can't become code. `Attr.method` takes only `"get"`, `"post"` or `"dialog"`, `Res.add_header` refuses a malformed header name, and `Res.with_status` refuses anything outside 100 to 599. Set cookies with `res.with_cookie(cookie)`.

For security headers, allowed origins and session cookies in a deployed app, see [Deploy a Rook app](operations.md).
