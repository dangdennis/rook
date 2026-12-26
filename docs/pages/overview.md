# What's Rook?

Rook is a kit for building web apps in Roc. You can start with a route and a handler, try them in a test without opening a port, and put the same app behind an HTTP server when you're ready.

[Run your first app](quickstart.md). It takes a few minutes, and there is nothing to install first. The source is [on GitHub](https://github.com/dangdennis/rook).

## A route is a value

A route does two jobs. It reads a URL into the values your handler needs, and it uses those same types to build links. If you add a required parameter to a route, the compiler can show you the links you need to fix.

```roc
counter = Route.get("/counters").capture_with("name", Route.text)
action = counter.handle(|input| Ok(Res.text(input.params.to_str())))
```

Here the handler gets the name from the URL. The rest of the app can use `counter` to link back to that route without spelling out the path again. See [HTTP and routing](routing.md).

## What you can build

A browser app can serve HTML and accept forms without a client framework. In the shop walkthrough you [create an order](features.md), [check what it sends back](web.md), and [read the same order after a restart](sql.md).

When a request might arrive twice or the work needs to outlive the response, [choose how to handle retries](durability.md).

Looking for a library name? See the [package reference](packages.md).
