# Build apps with Rook

Build a server-rendered Roc app with Rook. Add SQL, durable steps or a workflow client as the application needs them. [Rook package guide](../docs/pages/web.md#libraries-and-dependencies)

## Rook CLI

From the Rook checkout, run `mise run setup` once (it installs Zig, the Roc compiler and the `rook` tool; see [CONTRIBUTING.md](../CONTRIBUTING.md)).

```sh
export PATH="$PWD/zig-out/bin:$PATH"
rook new billing
cd apps/billing
rook generate Order --json
rook check
rook test
rook build
rook dev
```

In an app's own repository, use the `rook` from a release instead: see [Use it in your own app](../README.md#use-it-in-your-own-app). There `rook new NAME` creates `NAME` in the current directory, and `rook setup` installs the compiler.

Run `rook` for common commands, `rook help generate` for feature options and `rook help all` for the complete list. The generated app listens on loopback port 3000 by default. Override it with `ROOK_PORT`. Run `rook -C apps/billing routes` from the repository root to work in another app.

### Where each command runs

`zig build tools` installs [rook](cli/main.roc) and [rook-helper](rook-helper.zig) side by side. Keep them together. `rook-helper rook` runs the same Roc entry point. A container building only a Roc application can use `zig build rook-helper`.

| Operation | What happens |
| --- | --- |
| Commands and apps | [Command](cli/Command.roc) turns flags into typed values. [Project](cli/Project.roc) reads [settings](cli/Settings.roc), selects the build mode and runs the app’s declared inspection hooks. [Catalog](cli/Catalog.roc) renders route tables and OpenAPI. |
| Generation | [Feature](cli/Feature.roc) and [Edit](cli/Edit.roc) validate and stage the changes, format the modules, link new files without overwriting existing ones and replace `main.roc` last. Basic CLI 0.29 has no directory lock. `rook-helper lock-dir` holds an exclusive lock until Roc closes the pipe or exits. |
| Development | [Dev](cli/Dev.roc) watches files and supervises child processes with Basic CLI. It uses `/bin/kill` for graceful termination because Basic CLI’s child kill operation is forceful. |
| SQL | [Sql](cli/Sql.roc) opens SQLite read-only through Basic CLI. It prepares `EXPLAIN` and checks the result-column refusal before the statement can run. With no database argument, the app’s migration hook creates a temporary schema. The application owns its actual migration plan. |
| Documentation | [Manual](cli/Manual.roc) stages and publishes the checked manual. [Examples](cli/Examples.roc) finds marked examples and runs the compiler or the example’s tests. |

The pinned compiler, package installation and [build cache](roc.zig) are shared with the Zig build graph that builds `rook` itself. Roc requests a build. `rook-helper` locks the output, checks the compiler, options and dependencies against a SHA-256 stamp and replaces the binary only after a successful build. Keeping that code in one place avoids having to install Roc before running setup. The cache uses files, independently of SQLite.

The repository’s [benchmark harness](bench.zig) and [DBOS binding generator and worker build](dbos.zig) also run in `rook-helper`. They use the native HTTP, process and linker tooling. Keeping those tools together is an implementation choice. Basic CLI could handle the manifest and reporting logic.

`rook dev` checks the directories in `[development].watch` every half second for changes to Roc, SQL, CSS, JS, HTML and SVG files. The default is the app directory. The running process keeps serving during compilation and after a failed build. A successful build replaces the process, so in-memory state resets. If startup fails, fix the error and save again.

`rook dev` builds with Roc's fast compiler, which takes seconds at most, into `.rook/dev`. The program it makes is slower than the one from `rook build`, so measure and deploy the latter. The two compilers can differ, so run your tests on an optimized build too before a release. To develop on an optimized build, set `[development].options`:

```toml
[development]
options = ["--opt=speed"]
```

### Inspect an app

- `rook routes` reads the compiled route registry. `--public` filters out routes with unconditional guards. A handler can still check credentials.
- `rook doctor` reports the pinned compiler and runs Roc's checker. `rook doctor --production` runs the app's settings parser. It can catch an invalid origin or signing key before the app opens storage. It doesn't probe the database or proxy.
- `rook sql check` runs the app's migrations against a disposable SQLite database and prepares each SQL file with `EXPLAIN`. Keep one statement per file and use named parameters. This checks syntax, tables and columns. Roc binding types, returned records and data-dependent errors need application tests.
- `rook sql check --database dev.sqlite queries/` checks an existing database read-only, even outside an app. `rook migrate --database dev.sqlite` **writes** the app's migrations to the specified file.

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

Run `rook docs check` for the manual and Rook libraries, or pass paths to check individual files. Mark complete examples in Markdown or Roc `##` API comments with a fenced block. Ordinary `roc` fences can contain fragments.

| Fence | Check |
| --- | --- |
| `roc check` | Type-check in the starter app. A block defining `program =` supplies the app for subsequent HTTP tests in that file. |
| `roc test` | Run the block's top-level `expect` tests. |
| `roc compile_fail Expected diagnostic` | Require compiler rejection with the given diagnostic text. |
| `roc http` | Build and run a test against the app's routes with an in-process client. |

See the [quickstart](../docs/pages/quickstart.md) for a paired app and HTTP test. `rook docs` exports the static manual into `dist/` and checks its links.

## Zig build steps

Run `zig build` from the repository root to list the available steps. `zig build rook/dev` serves the framework manual on loopback port 8000.

Explore the [runnable app gallery](../examples/apps/README.md) for a one-file tempo API, a bilingual phrasebook, a SQLite guestbook and a multi-module workshop lending desk. Start any of them with `rook -C examples/apps/<name> dev`.

Run `zig build rook/counter` for the SQLite counter. For PostgreSQL, run `zig build rook/demo-postgres` for a disposable local database. Steps that start PostgreSQL need its server tools on PATH; [`mise.toml`](../mise.toml) pins PostgreSQL 16 and the Temporal CLI. See [native platform setup](../platforms/web/README.md) for external apps and source builds. `zig build rook/test` exercises the core, manual and SQLite app. Separate steps cover PostgreSQL, Temporal and DBOS. `zig build rook/docs` produces a static manual in `dist/`.

The project's own landing page and waitlist live in [`site/`](../site/README.md), as a Rook app: `zig build rook/site` serves it and `zig build rook/test-site` tests it.

See the [browser API](../libraries/rook/README.md) and [measurements](../docs/pages/operations.md).

[Feature conventions](../docs/pages/features.md) · [Storefront example](../examples/apps/storefront/Orders.roc)
[Rook Jobs](../libraries/rook-jobs/README.md) runs durable background jobs inside the web server on SQLite: retries with backoff, signals, recurring schedules and an operator view of failed jobs. [Rook Auth](../libraries/rook-auth/README.md) hashes passwords and keeps logins the server can end. rook-sql has a SQLite cache, and [rook-mail](../libraries/rook-mail/main.roc) and [rook-trace](../libraries/rook-trace/main.roc) send mail and export traces. [Rook S3](../libraries/rook-s3/README.md) signs and performs S3-compatible storage calls. It needs no platform, so it runs from a CLI or the web host. [llm](../libraries/llm/README.md) calls Claude through Anthropic's Messages API, or chat models through OpenAI's hosted Chat Completions API or an OpenAI-compatible message client. You supply the send function, so it runs on either platform.
