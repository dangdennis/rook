# Rook

Rook is a web framework for [Roc](https://www.roc-lang.org). Write your routes,
HTML and database queries in Roc, then ship a single executable.

[Manual](https://rookdocs.up.railway.app) · [Examples](examples/README.md) · [API](libraries/rook/README.md) · [CLI](tools/README.md)

Here's the first route in a new Rook app.

```roc
hello = Route.get("/hello").capture_with("name", Route.text)

greet! = |input| Ok(Res.text("Hello, ${input.params.to_str()}!"))

actions = Layer.public([hello.handle(greet!)])
```

Visit `/hello/Ada` and you get `Hello, Ada!`. The handler receives `Ada` as a
`PathSegment`. Calling `to_str()` gives you the text.

## Start an app

Install [Roc nightly-2026-12-26-fe36e5c](https://github.com/roc-lang/nightlies/releases/tag/nightly-2026-12-26-fe36e5c)
and put `roc` on your PATH. Rook supports Linux x86-64 and Apple silicon Macs
running macOS 11 or later.

```sh
roc install rook https://github.com/dangdennis/rook/releases/download/v0.3.0/rsRqQaoadJtAUFSgAu6hh3fEdZf9Wjyqo7PTW1kaz6m.tar.zst
roc run rook new shop
cd shop
roc run rook dev
```

Open [127.0.0.1:3000/hello/Ada](http://127.0.0.1:3000/hello/Ada). Change
`Hello` in `main.roc`, save, then reload once the server restarts.

Commit `vendor/rook/` with your app. Run `roc test` to test it and `roc build`
to produce the executable. The [quickstart](docs/pages/quickstart.md) walks
you through adding an order form.

## Examples

- [Todo](examples/todo) serves HTML and a JSON API from the same SQLite database.
- [Guestbook](examples/apps/guestbook) takes form submissions and saves them in SQLite.
- [Jobs](examples/jobs) runs background work in the web server.
- [Agents](examples/agents/Web.roc) exposes a reading list over HTTP and MCP.

For PostgreSQL, see the [database guide](libraries/rook-sql/README.md).
For longer workflows, try [DBOS](examples/dbos) or [Temporal](examples/temporal).

## Libraries

You can [import a library by URL](docs/pages/packages.md#import-one-library-by-url)
on any Roc platform. For example, here's how to
[send email](examples/packages/rook-mail.roc),
[sign an S3 upload URL](examples/packages/rook-s3.roc) or
[call a language model](examples/packages/llm.roc) from a CLI.

## Work on Rook

Install [mise](https://mise.jdx.dev/getting-started.html), then run these
commands from the repository root.

```sh
mise trust && mise run setup
mise run check
mise exec -- zig build rook/dev    # Manual at http://127.0.0.1:8000
```

Setup downloads the [web platform](platforms/web/README.md) from GitHub Releases
(about 20 MiB), checks its SHA-256 against [the pin](platforms/web/package.json)
and caches it in `platforms/web/dist/`. Git ignores that directory. Run
`mise run setup` again if you clear it or the pin changes.

See [Contributing](CONTRIBUTING.md) for the full test suite, native builds
and proxy settings.

Rook is pre-1.0. [Releases](docs/releases.md) may include breaking changes.

[Universal Permissive License 1.0](LICENSE)
