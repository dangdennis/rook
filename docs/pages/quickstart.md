# Run your first app

Download Rook, create an app called `shop`, and send it a request. You don't need to install Roc or anything else first.

## Create the shop

Rook runs on Linux x86-64 and on macOS 11 or later on Apple silicon. In an empty directory:

```sh
system=linux-x86_64    # or macos-arm64
curl -fLO "https://github.com/dangdennis/rook/releases/download/v0.2.0/rook-0.2.0-$system.tar.gz"
mkdir -p vendor/rook && tar -xzf "rook-0.2.0-$system.tar.gz" -C vendor/rook --strip-components=1
vendor/rook/bin/rook setup
vendor/rook/bin/rook new shop
vendor/rook/bin/rook -C shop dev
```

`rook setup` downloads the Roc compiler and Rook's packages, about 110 MB, into `vendor/rook`. `rook new` writes `shop/main.roc` and `shop/rook.toml`. `rook dev` builds the app, serves it, and rebuilds it when you edit a file.

When you see `Listening on`, open [http://127.0.0.1:3000/hello/roc](http://127.0.0.1:3000/hello/roc). You should see **Hello, roc!**. The app has no page at `/` yet, so the address without a path answers `not found`. Leave the server running for the next page. Press Ctrl+C when you want to stop it.

On a Mac, download with `curl` as above. macOS blocks an unsigned program that a browser downloaded.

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

Then run the app's tests in a second terminal, from the directory that holds `vendor` and `shop`:

```sh
vendor/rook/bin/rook -C shop test
```

A test can also send a request through your routes and read the response. The todo example has [a whole app's tests](../../examples/todo/tests.roc) written this way.

```roc http
client = Testing.client(App.bind(routes), {})
response = client.get!("/hello/roc")
Testing.status(response, 200)?
Testing.body_contains(response, "Hello, roc!")
```

Next, [add orders to the running shop](features.md).
