# Rook packages

Find the library you need and what to read next. A typical server starts with `rook` for the app and `rook-server` to listen on a port.

## Libraries

| Package | Reach for it when the app needs |
| --- | --- |
| [`rook`](../../libraries/rook/README.md) | Typed routes, request and response handling, HTML, form and JSON validation, middleware or in-process tests |
| [`rook-server`](../../libraries/rook-server/README.md) | A running HTTP service, with safe defaults, deployment settings and configuration read from the environment |
| [`rook-log`](../../libraries/rook-log/README.md) | Structured events with selected diagnostic fields, formatted for JSON collectors or a text console |
| [`rook-auth`](../../libraries/rook-auth/README.md) | Argon2id password hashes, logins the server can end, sign-in for agents (OAuth), and private realtime channel signatures, with the storage left to the app |
| [`rook-auth-sqlite`](../../libraries/rook-auth-sqlite/README.md) | rook-auth's logins, sign-in limits and connected agents, kept in SQLite |
| [`rook-auth-postgres`](../../libraries/rook-auth-postgres/README.md) | rook-auth's logins, sign-in limits and connected agents, kept in PostgreSQL |
| [`rook-sql`](../../libraries/rook-sql/README.md) | Connections, migrations and queries on SQLite or PostgreSQL, and a SQLite cache |
| [`rook-jobs`](../../libraries/rook-jobs/README.md) | Durable background jobs on SQLite worked inside the web server: retries, signals, schedules, operator retry and cancel, and a step ledger |
| [`rook-mail`](../../libraries/rook-mail/README.md) | Sending email through Resend, Postmark or a provider you write |
| [`rook-trace`](../../libraries/rook-trace/README.md) | Exporting traces |
| [`llm`](../../libraries/llm/README.md) | Call Anthropic Messages, OpenAI Responses, or OpenAI-compatible Chat Completions, with function tools |
| [`stripe`](../../libraries/stripe/README.md) | Stripe's API: customers, Checkout, charges, disputes, Connect and webhooks |
| [`rook-s3`](../../libraries/rook-s3/README.md) | S3-compatible storage and signed URLs |
| [`rook-mcp`](../../libraries/rook-mcp/README.md) | Turning typed routes into tools for agents, over the Model Context Protocol. See [Let agents use your app](agents.md) |
| [`rook-webhook`](../../libraries/rook-webhook/README.md) | Verifying destinations and sending signed HTTPS callbacks with a bounded native worker |
| [`rook-temporal`](temporal.md) | A Temporal workflow client or worker |
| [`rook-dbos`](dbos.md) | DBOS workflow submissions and messages through PostgreSQL, including atomic submission alongside an application write |

`rook-mail`, `rook-trace`, `rook-mcp`, `rook-webhook`, `rook-temporal`, `rook-dbos`, `llm` and `stripe` are previews. They work from a checkout, but a release makes no promises about them. See [Releases and versions](../releases.md).

## Import one library by URL

These libraries need no platform, so any Roc app can use one without the rest of Rook:

`rook`, `rook-log`, `rook-mail`, `rook-mcp`, `rook-s3`, `rook-trace`, `llm` and `stripe`

Each version of each library is a [release](https://github.com/dangdennis/rook/releases) of its own, such as `rook-mail-0.3.0`. Its notes give the URL and a whole program that uses it. Put the URL in your app's header:

```text
mail: "https://github.com/dangdennis/rook/releases/download/rook-mail-0.3.0/7rpfXYryPsqxf9CVu6pN432nxx5faFa813x4eX6MpDaU.tar.zst",
rook: "https://github.com/dangdennis/rook/releases/download/rook-0.3.0/9fKELTHaLBRqZQWRidEmswTueNToFs6r4sJnC4yapwc.tar.zst",
```

The filename contains a hash of the archive contents. Roc verifies it before loading the library. Roc also downloads the packages that a library names itself.

Take every Rook URL in an app from the same version, so that they share one `rook`. With two versions, a `rook.Io` from one is a different type from a `rook.Io` of the other. Generated apps use the local libraries in `vendor/rook`. Keep those imports together so the app and its server share a single `rook` package.

## Web package candidates

The [web package build](../releases.md#web-package-candidates) prepares URL imports for `rook-server`, `rook-sql`, `rook-auth`, both auth storage adapters, `rook-jobs`, `rook-webhook` and the event-capable `rook-mcp`. These candidates share the published 0.3.0 core and web platform. Use the import URLs in the package release notes once published. Until then use the source checkout.

For signed callbacks install the matching native worker and supply its absolute path. [Rook Webhook](../../libraries/rook-webhook/README.md) shows how to verify, store and restore a destination. [MCP Events](../../libraries/rook-mcp/README.md#opt-in-mcp-events) is optional and independent of delivery.

## Platforms

Every Rook server app runs on Rook's [web platform](../../platforms/web/README.md), which adds a PostgreSQL pool, password hashing, passkeys and background calls to basic-webserver. Roc allows one platform in a build, so give your app the same `pf` URL as the Rook packages it imports; `roc run rook new` writes it for you. Build the platform with `--dbos` to also get `pf.Dbos`.

## Where to go next

- [HTTP and routing](routing.md) covers matches, links, request inputs and middleware.
- [SQLite and PostgreSQL](sql.md) covers connections, queries and migrations.
- [Handle retries and background work](durability.md) helps you choose between a SQL step, a job and a workflow.
