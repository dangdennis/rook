# Build apps with Rook

Build a server-rendered Roc app with Rook. Add SQL, durable steps or a workflow client as the application needs them. [Rook package guide](../docs/pages/web.md#libraries-and-dependencies)

## Use Rook from Roc

Install the compiler version in [`.roc-version`](../.roc-version). Copy the
`roc install rook` command from the [release](https://github.com/dangdennis/rook/releases)
that provides a Roc source bundle. From a checkout, `ROC=roc scripts/kit --install`
installs the current revision through a temporary loopback URL instead.

```sh
roc run rook new billing
cd billing
roc run rook generate Order --json
roc check
roc test
roc build
roc run rook dev
```

Run `roc run rook help` for the common commands, `roc run rook help generate`
for feature options and `roc run rook help all` for app commands. From a parent
directory, use `roc run rook -C billing routes`. The default server listens on
loopback port 3000. Override the port with `ROOK_PORT`.

### What gets installed

Roc compiles [the app](cli/main.roc) on Basic CLI and manages the executable
and its source bundle in its versioned install store. Run the same compiler
on PATH when using Rook. The project needs no Zig, Rust or Cargo installation.

[Starter](cli/Starter.roc) copies the four libraries needed by the starter and
generator into `vendor/rook`. Keep that directory in version control. The
project builds with plain `roc build` even on machines without the Rook tool.
To run the checkout’s source directly, use `./scripts/roc run tools/cli/main.roc`
from the repository root. In that mode, `new billing` creates `apps/billing`
and links to the checkout’s libraries. With `-C` outside the checkout,
`new` creates the same portable app as an installed Rook.

### Generate a feature

Run `roc run rook generate Order --json` from the starter directory.
The generator uses an empty `.rook-generate.lock` directory to keep two
processes from choosing the same migration number. If a crash leaves the
lock behind, confirm no generator is running, inspect your changes and run
`rmdir .rook-generate.lock` before retrying.

### Live reload

[Dev](cli/Dev.roc) checks the directories in `[development].watch` every half
second for changes to Roc, SQL, CSS, JS, HTML and SVG files. It skips generated
output, temporary staging directories and vendored libraries. You can also
watch individual files. Rook watches `rook.toml` even when your watch list
excludes it. Valid edits to the entry point, port or watch list take effect
on the next build. The current server keeps serving through invalid settings
and compiler errors. A successful build restarts it and resets in-memory state.

The watcher runs `roc build --opt=dev` and stages the result beside `.rook/dev`.
Use `roc build` for the optimized executable. To use the same optimization
during development, add this to `rook.toml`.

```toml
[development]
options = ["--opt=speed"]
```

### Inspect an app

Inspection builds `.rook/inspect` with `--opt=dev` by default. Set `options`
in the `[app]` section of `rook.toml` to change optimization. Remove any old
`output` setting and use `roc build --output=PATH` for production builds.

- `roc run rook routes` reads the compiled route registry. `--public` filters out routes with unconditional guards. A handler can still check credentials.
- `roc run rook doctor` runs `roc check` on the configured entry. `roc run rook doctor --production` runs the app's settings parser. It can catch an invalid origin or signing key before the app opens storage. It doesn't probe the database or proxy.
- `roc run rook sql check` runs the app's migrations against a disposable SQLite database and prepares each SQL file with `EXPLAIN`. Keep one statement per file and use named parameters. This checks syntax, tables and columns. Roc binding types, returned records and data-dependent errors need application tests.
- `roc run rook sql check --database dev.sqlite queries/` checks an existing database read-only, even outside an app. `roc run rook migrate --database dev.sqlite` **writes** the app's migrations to the specified file.

A starter supports route inspection out of the box. In a custom app, declare the supported commands in `rook.toml` and call their hooks in your program’s `config!` before opening resources. Inspection runs your built app.

```toml
[app]
entry = "app/main.roc"
inspect = ["routes", "migrate", "doctor"]

[database]
queries = "app/queries"
```

```roc
Starter.inspect!(routes)?
Migrate.inspect!(migrations)?
Starter.doctor!(app_settings!)?
```

### Check the manual

Run `zig build rook/test-docs` in the checkout, or `./scripts/roc run tools/docs/main.roc check PATH` for one file. Mark complete examples in Markdown or Roc `##` API comments with a fenced block. Ordinary `roc` fences can contain fragments.

| Fence | Check |
| --- | --- |
| `roc check` | Type-check in the starter app. A block defining `program =` supplies the app for subsequent HTTP tests in that file. |
| `roc test` | Run the block's top-level `expect` tests. |
| `roc compile_fail Expected diagnostic` | Require compiler rejection with the given diagnostic text. |
| `roc http` | Build and run a test against the app's routes with an in-process client. |

See the [quickstart](../docs/pages/quickstart.md) for a paired app and HTTP test. `zig build rook/docs` exports the static manual into `dist/` and checks its links.

## Zig build steps

Run `zig build -l` from the repository root to list the available steps. `zig build rook/dev` serves the framework manual on loopback port 8000.

Explore the [runnable app gallery](../examples/apps/README.md) for a one-file tempo API, a bilingual phrasebook, a SQLite guestbook and a multi-module workshop lending desk. Start any of them with `roc run rook -C examples/apps/<name> dev`.

Run `zig build rook/counter` for the SQLite counter. For PostgreSQL, run `zig build rook/demo-postgres` for a disposable local database. Steps that start PostgreSQL need its server tools on PATH; [`mise.toml`](../mise.toml) pins PostgreSQL 16 and the Temporal CLI. See [native platform setup](../platforms/web/README.md) for external apps and source builds. `zig build rook/test` exercises the core, manual and SQLite app. Separate steps cover PostgreSQL, Temporal and DBOS. `zig build rook/docs` produces a static manual in `dist/`.

The project's own landing page and waitlist live in [`site/`](../site/README.md), as a Rook app: `zig build rook/site` serves it and `zig build rook/test-site` tests it.

See the [browser API](../libraries/rook/README.md) and [measurements](../docs/pages/operations.md).

[Feature conventions](../docs/pages/features.md) · [Storefront example](../examples/apps/storefront/Orders.roc)
[Rook Jobs](../libraries/rook-jobs/README.md) runs durable background jobs inside the web server on SQLite: retries with backoff, signals, recurring schedules and an operator view of failed jobs. [Rook Auth](../libraries/rook-auth/README.md) hashes passwords and keeps logins the server can end. rook-sql has a SQLite cache, and [rook-mail](../libraries/rook-mail/main.roc) and [rook-trace](../libraries/rook-trace/main.roc) send mail and export traces. [Rook S3](../libraries/rook-s3/README.md) signs and performs S3-compatible storage calls. It needs no platform, so it runs from a CLI or the web host. [llm](../libraries/llm/README.md) calls Claude through Anthropic's Messages API, or chat models through OpenAI's hosted Chat Completions API or an OpenAI-compatible message client. You supply the send function, so it runs on either platform.
