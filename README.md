# Rook

Rook is a web framework for [Roc](https://www.roc-lang.org). You can serve HTML
and JSON, store data in SQLite or PostgreSQL, and run background jobs in the
same executable.

[Manual](https://rookdocs.up.railway.app) · [Examples](examples/README.md) · [API reference](libraries/rook/README.md) · [CLI commands](tools/README.md)

## Run your first app

Rook supports Linux x86-64 and Apple silicon Macs with macOS 11 or later.

1. Install [Roc nightly-2026-12-26-fe36e5c](https://github.com/roc-lang/nightlies/releases/tag/nightly-2026-12-26-fe36e5c).
   Add `roc` to your `PATH`.

2. Install Rook 0.3.0.

   ```sh
   roc install rook https://github.com/dangdennis/rook/releases/download/v0.3.0/rsRqQaoadJtAUFSgAu6hh3fEdZf9Wjyqo7PTW1kaz6m.tar.zst
   ```

3. Create a project called `shop` and start the development server.

   ```sh
   roc run rook new shop
   cd shop
   roc run rook dev
   ```

4. Open [http://127.0.0.1:3000/hello/Ada](http://127.0.0.1:3000/hello/Ada).
   You should see `Hello, Ada!`.

## Change the greeting

Find the route in `shop/main.roc` that handles `GET /hello/Ada`.

```roc
hello = Route.get("/hello").capture_with("name", Route.text)

greet! = |input| Ok(Res.text("Hello, ${input.params.to_str()}!"))

actions = Layer.public([hello.handle(greet!)])
```

Change `Hello` to `Welcome` in `greet!` and save the file. When the server
restarts, reload the page. You should see `Welcome, Ada!`.

Open [/hello/Grace](http://127.0.0.1:3000/hello/Grace). You should see `Welcome, Grace!`.
The route captures the name after `/hello/` and passes it to `greet!` as `input.params`.

Press Ctrl+C to stop the server. Run `roc test` to check the app.
Run `roc build` to create the executable `./main`.

Commit `main.roc`, `rook.toml`, and `vendor/rook/` together.

## More examples

Follow the [shop tutorial](docs/pages/quickstart.md) to add an order form,
or see how other Rook apps handle common tasks.

- [Serve HTML and a JSON API from the same SQLite database](examples/todo)
- [Run background jobs](examples/jobs)
- [Expose a reading list as MCP tools](examples/agents/Web.roc)
- [Run a workflow with DBOS](examples/dbos) or [Temporal](examples/temporal)

You can also [import individual libraries](docs/pages/packages.md#import-one-library-by-url)
in other Roc apps. The [S3 example](examples/packages/rook-s3.roc)
signs an upload URL without a web server.

## Contribute to Rook

To run the examples or edit the manual, install [mise](https://mise.jdx.dev/getting-started.html).
Run these commands from the root of your Rook checkout.

```sh
mise trust && mise run setup
mise run check
mise exec -- zig build rook/dev
```

Open the [local manual](http://127.0.0.1:8000).

`mise run setup` downloads the [web platform](platforms/web/README.md) from GitHub
Releases, verifies its SHA-256, and caches it in `platforms/web/dist/`.

See the [setup guide](docs/pages/setup.md) and [Contributing](CONTRIBUTING.md) for tests, native builds, and proxy settings.

Rook is pre-1.0. [Releases](docs/releases.md) may include breaking changes.

[Universal Permissive License 1.0](LICENSE)
