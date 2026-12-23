# Rook packages

Find the library you need and what to read next. A typical server starts with `rook` for the app and `rook-server` to listen on a port.

## Libraries

| Package | Reach for it when the app needs |
| --- | --- |
| [`rook`](../../libraries/rook/README.md) | Typed routes, request and response handling, HTML, form and JSON validation, middleware or in-process tests |
| [`rook-server`](../../libraries/rook-server/README.md) | A running HTTP service, with safe defaults, deployment settings and configuration read from the environment |
| [`rook-log`](../../libraries/rook-log/README.md) | Structured events with selected diagnostic fields, formatted for JSON collectors or a text console |
| [`rook-auth`](../../libraries/rook-auth/README.md) | Argon2id password hashes, logins the server can end, and private realtime channel signatures, with the storage left to the app |
| [`rook-auth-sqlite`](../../libraries/rook-auth-sqlite/README.md) | rook-auth's logins and sign-in limits, kept in SQLite |
| [`rook-auth-postgres`](../../libraries/rook-auth-postgres/README.md) | rook-auth's logins and sign-in limits, kept in PostgreSQL |
| [`rook-sql`](../../libraries/rook-sql/README.md) | Connections, migrations and queries on SQLite or PostgreSQL, and a SQLite cache |
| [`rook-jobs`](../../libraries/rook-jobs/README.md) | Durable background jobs on SQLite worked inside the web server: retries, signals, schedules, operator retry and cancel, and a step ledger |
| [`rook-mail`](../../libraries/rook-mail/main.roc) | Sending email |
| [`rook-trace`](../../libraries/rook-trace/main.roc) | Exporting traces |
| [`llm`](../../libraries/llm/README.md) | Call Anthropic Messages, OpenAI Responses, or OpenAI-compatible Chat Completions, with function tools |
| [`rook-s3`](../../libraries/rook-s3/README.md) | S3-compatible storage and signed URLs |
| [`rook-crawl`](../../libraries/rook-crawl/README.md) | Fetching and parsing third-party pages |
| [`rook-mcp`](../../libraries/rook-mcp/README.md) | Serving tools over the Model Context Protocol |
| [`rook-temporal`](temporal.md) | A Temporal workflow client or worker |
| [`rook-dbos`](dbos.md) | DBOS workflow submissions and messages through PostgreSQL, including atomic submission alongside an application write |

`rook-mail`, `rook-trace`, `rook-mcp`, `rook-temporal`, `rook-dbos` and `llm` are previews. They work from a checkout, but aren't part of the 0.1 release. See [Releases and versions](../releases.md).

## Platforms

Every Rook server app runs on Rook's [web platform](../../platforms/web/README.md), which adds a PostgreSQL pool, password hashing, passkeys and background calls to basic-webserver. Roc allows one platform in a build, so give your app the same `pf` URL as the Rook packages it imports; `rook new` writes it for you. Build the platform with `--dbos` to also get `pf.Dbos`.

## Where to go next

- [HTTP and routing](routing.md) covers matches, links, request inputs and middleware.
- [SQLite and PostgreSQL](sql.md) covers connections, queries and migrations.
- [Handle retries and background work](durability.md) helps you choose between a SQL step, a job and a workflow.
