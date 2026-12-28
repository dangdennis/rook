# Rook app gallery

Start with [Tempo](tempo/main.roc) to see a whole Rook app on one screen. Read down the table to see what moves into a module as an app takes on another responsibility. All four target the [pinned Roc nightly](../../.roc-version) and use the same Rook packages.

| App | Shape | Try it | What the extra structure buys |
| --- | --- | --- | --- |
| [Tempo](tempo/main.roc) | 1 Roc file | GET /?bpm=137 | A typed query, a calculation and a JSON response fit in one file. |
| [Pocket Vietnamese](phrasebook/main.roc) | 2 Roc files | Open / and choose **With Grandpa** | A contributor can edit the bilingual chapters in [Phrases.roc](phrasebook/Phrases.roc) without touching routes or HTML. |
| [Guestbook](guestbook/main.roc) | 3 Roc files and 1 SQL migration | Open /, leave a note and reload | [Messages.roc](guestbook/Messages.roc) validates and saves entries, with SQL that the compiler checks against the migration. [Views.roc](guestbook/Views.roc) renders the form and escapes visitor text. |
| [Tool Crib](toolcrib/main.roc) | 5 Roc files and 3 SQL migrations | Browse /, then try the member API | A public catalog and private lending operations have different callers and rules. Separate modules keep those boundaries visible. |

## Run an app

From the repository root, run the following commands. Each app listens on loopback at [http://127.0.0.1:8000](http://127.0.0.1:8000). Stop the current app with Ctrl-C before starting another, or set a different `ROOK_PORT`.

```sh
roc run rook -C examples/apps/tempo dev
```

Pass `phrasebook`, `guestbook` or `toolcrib` in place of `tempo`. Use the [Roc installation instructions](../../README.md#use-it-in-your-own-app). To run from the checkout, replace `roc run rook` with `./scripts/roc run tools/cli/main.roc`. To inspect a compiled app without starting a server or opening its database, use `roc run rook -C examples/apps/toolcrib routes` or `roc run rook -C examples/apps/toolcrib openapi`.

### Tempo

```sh
curl -s 'http://127.0.0.1:8000/?bpm=137'
# {"bpm":137,"quarter_ms":438,"eighth_ms":219,"sixteenth_ms":109}
```

The default is 120 BPM. The endpoint accepts integers from 30 through 300. Durations are rounded to the nearest millisecond.

### Pocket Vietnamese

Follow links from the index to **At the table** or **With Grandpa**. Add a phrase to an existing chapter, or add a chapter with a new slug. The index and detail routes both read that collection. Neither this app nor Tempo opens a database.

### Guestbook

Open the guestbook in a browser and sign it. Restart the app and the entry is still there. The wall shows the newest 25 entries. Form posts must come from the local app origin. Set `ROOK_DB` to choose a SQLite file. The default is `guestbook.sqlite` in the app's directory. This public local form has no accounts or moderation.

### Tool Crib

Start with `roc run rook -C examples/apps/toolcrib dev`. The public index links to JSON tool details. Without configured members, all lending operations return 401.

To try lending, stop the read-only server. In one terminal, generate a local member token and start the app on a different port as a background job.

```sh
export TOKEN="$(openssl rand -hex 24)"
export ROOK_PRINCIPALS="[{\"owner\":\"jo\",\"token\":\"$TOKEN\"}]"
ROOK_PORT=8001 roc run rook -C examples/apps/toolcrib dev &
```

Once the server prints its listening address, run these commands in the same terminal.

```sh
base=http://127.0.0.1:8001
curl -i -X POST -H "Authorization: Bearer $TOKEN" "$base/me/loans/cordless-drill"
curl -s -H "Authorization: Bearer $TOKEN" "$base/me/loans"
curl -s "$base/tools/cordless-drill"
curl -i -X DELETE -H "Authorization: Bearer $TOKEN" "$base/me/loans/cordless-drill"
fg  # then press Ctrl-C
unset TOKEN ROOK_PRINCIPALS
```

Checkout and return both yield 204. A second checkout of a borrowed tool yields 409. A return by someone who does not hold the loan yields 404. Public listings expose availability. The borrower identity comes from the authenticated request and only that member can list or return their own loans.

Read [Catalog.roc](toolcrib/Catalog.roc) and [CatalogWeb.roc](toolcrib/CatalogWeb.roc) for the public flow. Follow the checkout from [MemberApi.roc](toolcrib/MemberApi.roc) to [Loans.roc](toolcrib/Loans.roc). The primary key on the tool in [the loans migration](toolcrib/migrations/0002_loans.sql) lets the database settle competing checkouts.

By default Tool Crib uses its own `toolcrib.sqlite` file. To use PostgreSQL, set `ROOK_BACKEND=postgres` and configure the native pool for a dedicated empty database as described in the [SQL guide](../../docs/pages/sql.md). Startup applies the migrations and seeds three tools. Give each app its own database so migration histories stay independent.

## Verify the gallery

```sh
zig build examples/gallery
zig build examples/gallery-postgres
```

Use `roc test examples/apps/tempo/main.roc` to run one app’s Roc expectations. The first gallery step runs those expectations for every app, builds the four binaries, inspects their routes and exercises them over HTTP with temporary SQLite files where needed. The second runs Tool Crib against a disposable PostgreSQL cluster, including concurrent checkout, owner-only return and restart.

For another way to organize an app, see [Storefront](storefront/Orders.roc) for a generated resource. When an operation must survive process failure, continue to the existing [durable order workflow](../../examples/order-workflow/README.md) for a web process, worker and optional React client.
