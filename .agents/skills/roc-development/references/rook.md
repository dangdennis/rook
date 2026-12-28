# Rook project notes

These notes apply to the Rook repository: `scripts/roc`, `toolchain.json`,
`libraries/rook*`, `platforms/`, the manual app in `docs/`, `site/`,
`examples/`, `tests/` and the `rook new` templates in `tools/templates/`.
Resolve all paths from its current checkout.

## Toolchain

- Use `./scripts/roc`; it checks the project-local compiler version and keeps
  caches in `.cache/`. Plain `roc` can select a different global installation.
- Versions are pinned in the repo, not here: the compiler in `.roc-version`
  and `toolchain.json`, Zig and the other tools in `mise.toml`, and
  platforms/packages in each app or package header. Read them there.
  `.tools/roc/` is recreated by `zig build setup`, with official archive
  SHA-256 checks. Avoid upgrading while doing unrelated work.
- `platforms/web/` is Rook's native web platform (basic-webserver plus a
  PostgreSQL pool, Argon2id and SQLite journal preservation; Linux x86-64
  and macOS on Apple silicon).
  Read `platforms/web/README.md`; `zig-out/bin/rook-helper platform` resolves its
  pinned package. `platforms/web/upstream/` is vendored upstream source and
  may name older releases; leave it as vendored.
- `platforms/durable/` holds the DBOS and Temporal worker example
  (`reminders`) and the TLS proxy its tests use.
- `platforms/common/roc_runtime.c` supplies shared native runtime symbols to
  the web platform's packaging and `libraries/rook-worker`.

## Commands

Commands are `zig build` steps: root ones in `build.zig` (helpers in
`build/BuildGraph.zig`), project ones in `build/rook.zig`, `build/rook_tests.zig`
and `build/web.zig`, named `rook/...` and `web/...`. `zig build` alone lists
them, from any directory in the repository. `mise.toml` pins every tool;
`mise run setup` installs what the libraries need, `mise run check` runs the
quick checks, `mise run ci` everything a PR must pass to merge, and
`mise run doctor` lists what is missing (see `CONTRIBUTING.md`). There is no
Makefile. GitHub's workflows start only by hand.

`zig build tools` installs the Zig helper `rook-helper` (`tools/rook-helper.zig`) in
`zig-out/bin/` beside the Roc CLI from `tools/cli/`. `rook-helper rook` runs that
CLI. `rook-helper roc COMMAND APP` runs the compiler
with the app's pinned packages (`--replace-dep` with SHA-256-checked
archives and the native Rook web platform);
`rook-helper build APP OUTPUT [OPTIONS]` builds only when the compiler, options,
packages or sources changed; `rook-helper pg COMMAND` runs a command against a
throwaway PostgreSQL (needs a non-root user); `rook-helper port` prints a free port.
Checks over real processes and HTTP are a Roc app built with basic-cli,
`tests/`.

- `zig build check`: check all owning roots.
- `zig build test`: inline expectations of the libraries.
- `zig build fmt-check`: formatting verification; `zig build fmt` rewrites.
  Format only changed files (`./scripts/roc fmt FILE`) when unrelated dirty
  work exists.
- `examples/` holds the gallery apps and the small hello, todo and HTTP
  examples (`examples/...` steps, `build/examples.zig`) and the shop, counter,
  jobs and workflow examples the manual walks through (`rook/...` steps).
  After changing a library, run `zig build examples/gallery` too.

## Rook web framework

`libraries/rook` is a pure web framework package; `libraries/rook-server`
runs it on Rook's web platform (`Serve.program`, `Serve.test_program`,
`Serve.static_files`). Read `libraries/rook/README.md` first. Facts
verified at this pin on Linux x86_64:

- A package can depend on a platform (`pf: platform "..."` in its header)
  and import its modules; every platform in the graph must be the same URL.
  Rook's core depends only on the `http` package, so it stays pure.
- `expect` cannot call effectful code ("effectful expect"). App tests run in
  `init!` of a `Serve.test_program`, which returns `Err(Exit(code))`; the
  platform exits with that code without serving.
- The platform's SQLite checks the journal mode, so `:memory:` (always
  journal mode `memory`) cannot be opened; tests use a temporary file.
- File root ids for static files allow only letters, digits, `-` and `_`.
- HEAD to a GET route: the platform sends the headers and no body by itself.
- A top-level value that holds functions (an `App`, a `Router`, `program`)
  is evaluated again each time it is used; pure data (a list of numbers) is
  folded into a constant. The platform uses `program` for every request, so
  `Serve.program({ web: web, ... })` rebuilt the whole app per request (a
  21-route app: 441,000 instructions and 239 allocations for `GET /`). The
  only state that lasts between requests is the context `init!` returns, so
  `Serve.program` takes `web: || web`, builds the app once in `init!` and
  keeps it there; an app's `Context` is `Serve.Running(ItsState)`. Values a
  middleware computes when it is added (outside its per-request closure) are
  likewise computed once.
- `str.to_utf8()` allocates for a short string (up to 23 bytes, stored
  inline); `str.iter_utf8().fold(...)` and `Str.contains` read it in place.
  Field access borrows, so `{ ..res, headers: res.headers.append(h) }` copies
  the list; `match res { Res.{ status, headers, body, route } => ... }` moves
  it and appends in place.
- The platform links musl, whose allocator is slow: per-request cost is
  mostly allocation count. Measure with callgrind instruction counts rather
  than `wrk` alone on a shared machine: run the server under
  `valgrind --tool=callgrind` twice with different numbers of keep-alive
  requests and divide the difference; build with `--debug` and resolve the
  hot addresses with `addr2line` (callgrind shows `???`). Instructions per
  request at this commit: plain basic-webserver 51,000, Rook hello
  (5 middleware) 123,000, todo JSON list 329,000, todo HTML page 1,150,000.
- `Ok({ db })` parses `{ db }` as a block; write `{ db: db }`. A
  single-field record builder (`{ q: F.text("q") }.F`) is "not yet
  implemented"; use `F.map`.
- The builtin `Json.parse` recurses once per nesting level, even to skip a
  field, with no limit: about 4,000 levels (an 8 KB body) overflowed a
  handler's stack and killed the basic-webserver process. `Req.json` checks
  the depth first (512 levels); never parse untrusted JSON with
  `Json.parse` directly.
- Roc's package downloader does not use `HTTPS_PROXY`. `zig build setup`
  (which `mise run setup` and every Roc step run) downloads each package the
  sources name with curl and `roc unbundle`s it into
  `.cache/roc/packages/<hash>/`, so a `DownloadFailed` means a package was
  added since setup last ran: run `zig build setup`.

### Verifying Rook changes

For core library changes, run the package check and expectations from the Rook
root. The rook-helper tool also passes the app's pinned packages with `--replace-dep`
(the native Rook web platform).

```sh
zig build tools
zig-out/bin/rook-helper roc check libraries/rook/main.roc
zig-out/bin/rook-helper roc test libraries/rook/main.roc
```

For routing, a useful build probe declares two GET captures with different
names at the same path position. Keep the static action list and its validation
binding at module scope as in the starter. On Roc 0.1.0 a top-level table
containing handlers built successfully with conflicting routes in this probe.
Adding `routes = Route.registry(actions)` made the build exit
unsuccessfully and name both patterns. Switching the second method to POST
produced a runnable binary. Check the exit status even if the build prints an
output path.

For generator changes, choose the matching `rook/...` step in
`build/rook.zig` or `build/rook_tests.zig` (`zig build -l` lists them). The starter
and resource generator exercise different templates. Include a generated
resource when changing its HTML or JSON route fragments.

