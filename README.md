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

For a [release](https://github.com/dangdennis/rook/releases) with a source
bundle, copy its `roc install rook` command, including the full hashed URL.
To install this revision from the checkout instead, run `ROC=roc scripts/kit --install`
from the repository root. Both paths use Roc's version-specific install store.

In a directory where you keep your projects, run

```sh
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

`mise run check` runs the quick checks, `mise run ci` runs everything a pull
request must pass, and `mise run doctor` says what is missing.
[CONTRIBUTING.md](CONTRIBUTING.md) covers the native platform and proxies.

## Use one library

`rook`, `rook-log`, `rook-mail`, `rook-mcp`, `rook-s3`, `rook-trace`, `llm` and
`stripe` need no platform, so any Roc 0.1.0 app can import one by its URL, on
basic-cli for example, with nothing to unpack. Each has its own
[release](https://github.com/dangdennis/rook/releases), such as `rook-mail-0.2.0`,
with the URL and a whole program to copy. See
[Import one library by URL](docs/pages/packages.md#import-one-library-by-url).

## Where things go

- [libraries/](libraries) holds the Rook packages that apps import.
- [platforms/](platforms) holds Rook's native web platform and the durable workers.
- [examples/](examples/README.md) holds the gallery apps, small examples, and the tutorial shop and workflow examples the manual walks through.
- [docs/](docs) holds the manual and the contributor guides; [site/](site) the website.
- [tests/](tests) and [benchmarks/](benchmarks) hold the framework's suites and measurements.
- [tools/](tools) holds the [Roc app](tools/cli/main.roc), starter templates and repository build tasks.

[Development guide and commands](docs/development.md)

## Status and license

Rook is before 1.0, so any release can include breaking changes.
[Releases and versions](docs/releases.md) lists the packages and platforms that
a release covers. Rook is under the [Universal Permissive License 1.0](LICENSE).
