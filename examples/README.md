# Rook examples

Apps and small examples built with Rook. Run every command from the
repository root after `mise run setup`.

| Example | What it shows |
| --- | --- |
| [App gallery](apps/README.md) | Four apps that grow from one file to five modules: Tempo, Pocket Vietnamese, Guestbook and Tool Crib, plus a generated Storefront resource |
| [hello](hello/main.roc) | The smallest Rook server, with its middleware |
| [todo](todo) | A todo app over SQLite with HTML pages, a JSON API, signed sessions, CSRF protection and in-process tests |
| [potluck](potluck) | A full-stack app: a [Joy](https://github.com/niclas-ahden/joy) front end and a Rook server that share types, routes and views |
| [agents](agents/Web.roc) | A reading list whose routes are also tools for agents, with a consent page and in-process tests |
| [http](http/main.roc) | Rook's request and response values without a server |
| [packages](packages) | One small basic-cli program for each library that needs no platform. `zig build packages-test` runs each against the published form of its library |
| [plain](plain/main.roc) | An app on the web platform with no framework, the baseline of `zig build examples/bench` |

```sh
zig build examples/todo        # http://127.0.0.1:8000
zig build examples/agents      # http://127.0.0.1:8000, and /mcp for an agent
zig build examples/test        # the HTTP example and the in-process tests of todo and agents
zig build examples/smoke       # the todo example over real HTTP (needs port 8000 free)
zig build examples/potluck     # http://localhost:8000, with hot reloading
zig build examples/potluck-test # the potluck example over real HTTP (needs port 8000 free)
zig build examples/gallery     # the gallery apps over HTTP
```

`zig build -l` lists the rest. Apps build into `examples/.build/`. The todo
smoke test and the benchmark are in [tests/](tests), and the suites of the
gallery and the other examples are in the root [tests/](../tests). The manual
walks through [shop](shop), the SQLite [counter](counter), [jobs](jobs) and the
workflow examples ([order-workflow](order-workflow), [dbos](dbos),
[dbos-sdk](dbos-sdk), [temporal](temporal), [services](services)); their steps
are `zig build rook/...`. Those build into the root `.build/`.
[minimal](minimal/main.roc) is the smallest app on `rook-server`, which
`zig build rook/test` checks as the starter.
