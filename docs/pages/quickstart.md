# Run your first app

Open the shop and send Rook its first request. You don't need to create an app or set up a database.

## Start the shop

From the root of your Rook checkout:

```sh
zig build rook/shop
```

Open [http://127.0.0.1:8000/hello/roc](http://127.0.0.1:8000/hello/roc). You should see **Hello, roc!**. Leave the server running for the next page. Press Ctrl+C when you want to stop it.

The first build downloads pinned dependencies. See [Set up your checkout](setup.md) for Zig and platform requirements. The shop listens only on this machine and allows writes without a login; don't expose it to the internet.

## Read the route

Open `examples/shop/main.roc`. This is the part that serves the greeting:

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

## Test without opening a port

These examples check the URL and the response in-process. You don't need to paste them into the shop to continue.

```roc test
expect hello.href("roc") == "/hello/roc"
```

```roc http
client = Testing.client(App.bind(routes), {})
response = client.get!("/hello/roc")
Testing.status(response, 200)?
Testing.body_contains(response, "Hello, roc!")
```

Next, [create an order in the running shop](features.md). To start with an empty app instead, see [Build it from scratch](setup.md#build-it-from-scratch).
