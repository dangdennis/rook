# Rook

Rook is a web framework for [Roc](https://www.roc-lang.org). It has typed
routes, server-rendered HTML, SQLite and PostgreSQL, background jobs, and
optional DBOS and Temporal workflows.

Read the manual at **[rookdocs.up.railway.app](https://rookdocs.up.railway.app)**.

| Explore | Start here |
| --- | --- |
| Learn Rook | The [manual](https://rookdocs.up.railway.app): a first app, routing, forms, SQL, jobs and deployment |
| Build an app | [Build apps with Rook](tools/README.md): `roc run rook` and the starter app |
| Read the API | The [core package](libraries/rook/README.md) and the [package guide](docs/pages/packages.md) |
| See whole apps | [examples/](examples/README.md): a gallery of four apps and small hello, todo and HTTP examples |
| Run it natively | The [web platform](platforms/web/README.md) adds a PostgreSQL pool, Argon2id and DBOS or Temporal workers to basic-webserver |

## Use it in your own app

Install [Roc nightly-2026-12-26-fe36e5c](https://github.com/roc-lang/nightlies/releases/tag/nightly-2026-12-26-fe36e5c)
and put `roc` on your PATH. Rook apps run on Linux x86-64 and macOS 11 or later
on Apple silicon.

Install [Rook 0.3.0](https://github.com/dangdennis/rook/releases/tag/v0.3.0) and create a project.

```sh
roc install rook https://github.com/dangdennis/rook/releases/download/v0.3.0/rsRqQaoadJtAUFSgAu6hh3fEdZf9Wjyqo7PTW1kaz6m.tar.zst
roc run rook new shop
cd shop
roc check
roc test
roc build
roc run rook dev        # http://127.0.0.1:3000/hello/you
```

Commit the generated `vendor/rook` sources with your app. Anyone with the same
Roc compiler can build it. Run `roc run rook help` for framework commands or
follow [the quickstart](docs/pages/quickstart.md) to add an order form.

## Run the examples and the manual

With [mise](https://mise.jdx.dev/getting-started.html) installed, clone the
repository, set up from its root and serve the manual:

```sh
mise trust && mise run setup
zig build rook/dev     # http://127.0.0.1:8000
```

The first setup downloads the web platform (about 20 MiB) from GitHub Releases,
verifies its SHA-256 against `platforms/web/package.json` and caches it in
`platforms/web/dist/`. Git ignores this directory. Run `mise run setup` again
if you clear it or pull a new platform pin.

`mise run check` runs the quick checks, `mise run ci` runs everything a pull
request must pass, and `mise run doctor` says what is missing.
[CONTRIBUTING.md](CONTRIBUTING.md) covers the native platform and proxies.

## Use one library

`rook`, `rook-log`, `rook-mail`, `rook-mcp`, `rook-s3`, `rook-trace`, `llm` and
`stripe` work on any Roc platform. Each library's [release](https://github.com/dangdennis/rook/releases)
includes its import URL and a complete example. See
[Import one library by URL](docs/pages/packages.md#import-one-library-by-url).

## Where code belongs

A web app and its platform compile into one executable. A webhook delivery
shows how the layers work together.

| Layer | Responsibility | Example |
| --- | --- | --- |
| [Application](examples/README.md) | Authorization, domain rules, persistence and retry decisions | Check the grant, queue the event and record the result |
| [Roc libraries](libraries) | Reusable protocols, serialization and verification | [rook-webhook](libraries/rook-webhook) signs the payload and classifies the response |
| [Roc platform modules](platforms/web/README.md) | Typed effects, opaque values, limits and errors | `Aead.Key` protects credentials and `Http.public_https()` selects a restricted client |
| [Native host](platforms/web) | System I/O and security enforcement | Rust calls the encryption library, checks DNS answers and verifies TLS at connection time |

[Zig build tools](tools) prepare, test and package the platform. They run at
build time. See the [development guide](docs/development.md), [manual](docs),
[site](site), [tests](tests) and [benchmarks](benchmarks).

## Status and license

Rook is before 1.0, so any release can include breaking changes.
[Releases and versions](docs/releases.md) lists the packages and platforms that
a release covers. Rook is under the [Universal Permissive License 1.0](LICENSE).
