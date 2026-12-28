# Run your first app

Create a shop, build it with Roc and run a development server. Rook supports Linux x86-64 and macOS 11 or later on Apple silicon.

## Install Rook

Install [Roc nightly-2026-12-26-fe36e5c](https://github.com/roc-lang/nightlies/releases/tag/nightly-2026-12-26-fe36e5c). Put `roc` on your PATH and check it with `roc version`.

Copy the full `roc install rook` command from a [Rook release](https://github.com/dangdennis/rook/releases) that includes a source bundle. Its URL ends in a content hash and `.tar.zst`. Roc verifies the bundle and compiles the tool once for this compiler version.

To try this revision before its release, run `ROC=roc scripts/kit --install` from the root of a [Rook checkout](https://github.com/dangdennis/rook). This builds the same bundle and gives Roc a temporary local URL. Then leave the checkout. Choose one install method per compiler version. Roc reserves the name `rook` for the first URL you install.

## Create the shop

From a directory where you keep your projects, run

```sh
roc run rook new shop
cd shop
roc build
roc run rook dev
```

`new` writes `main.roc`, `rook.toml` and the library sources in `vendor/rook`. Commit all three with your project. `roc build` creates the optimized executable `main`. The development server builds a separate copy in `.rook/dev` and restarts it when you save a valid edit.

When you see `Listening on`, open [http://127.0.0.1:3000/hello/roc](http://127.0.0.1:3000/hello/roc). You should see **Hello, roc!**. The app has no page at `/` yet, so the address without a path answers `not found`. Leave the server running for the next page. Press Ctrl+C when you want to stop it.

## Read the route

Open `shop/main.roc`. This is the part that serves the greeting:

```roc check
hello = Route.get("/hello").capture_with("name", Route.text)
greet! = |input| Ok(Res.text("Hello, ${input.params.to_str()}!"))
actions = Layer.public([hello.handle(greet!)])
routes = Route.registry(actions)
catalog = routes.entries()

init! = || Ok({})
program = Starter.program(routes, init!)
```

`capture_with("name", Route.text)` reads one segment after `/hello` and gives it to the handler as `input.params`. For `/hello/roc`, that's the text `roc`. Keep `catalog` at module scope so Roc checks for routes that would match the same request.

Change `Hello` to `Welcome` and save. The terminal shows the rebuild. Reload the page once it says `Listening on` again.

## Test without opening a port

Add this line to the end of `shop/main.roc`. It checks the link the route builds:

```roc test
expect hello.href("roc") == "/hello/roc"
```

In a second terminal, change to the `shop` directory and run

```sh
roc check
roc test
```

A test can also send a request through your routes and read the response. The todo example has [a whole app's tests](../../examples/todo/tests.roc) written this way.

```roc http
client = Testing.client(App.bind(routes), {})
response = client.get!("/hello/roc")
Testing.status(response, 200)?
Testing.body_contains(response, "Hello, roc!")
```

Next, [add orders to the running shop](features.md).
