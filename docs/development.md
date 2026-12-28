# Developing Rook

Run these commands from the repository root.

## Get started

Install [mise](https://mise.jdx.dev), then run `mise trust && mise run setup`.
It installs Zig 0.17.0 (pinned with every other tool in
[`mise.toml`](../mise.toml)), the Roc compiler and every Roc package; see
[CONTRIBUTING.md](../CONTRIBUTING.md) for the native platform and proxies. You
also need `curl`, `tar`, and native build tools.

Commands are `zig build` steps, defined in [`build.zig`](../build.zig) and in
[`build/`](../build) (`rook.zig`, `rook_tests.zig`, `web.zig`). Run
`zig build` to bundle the Roc app or `zig build -l` to list the steps. `mise run check` runs the quick checks, and `mise run ci` every check
this machine supports, which is what a pull request must pass to merge.
Steps that build apps or check the repository first run `zig build setup`, which installs the
pinned compiler into `.tools/` and caches every Roc package in
`.cache/roc/packages`, each only once.

```sh
zig build setup
zig build rook/dev     # the manual on http://127.0.0.1:8000
```

## Work on the Rook commands

Use `./scripts/roc run tools/cli/main.roc help` to try changes from source.
Run `scripts/kit --install` to install the checkout as `rook` with the pinned
compiler. Then run `./scripts/roc run rook help`. To select a different path
to the same nightly, set `ROC` to the executable you want to use for both
bundling and installation. The temporary loopback server runs only during
a checkout install or its test. For a release installation
with a system Roc, follow the [quickstart](pages/quickstart.md). A shorthand
is scoped to the installing compiler version. Roc refuses to replace an
existing name from a different URL. Use `zig build kit-test` to test repeated
builds without touching your installation.

## Everyday commands

To build the Rook manual and examples and run the route and generated-feature
tests in parallel, use the following command with PostgreSQL tools on `PATH`.

```sh
ROOK_PARALLEL_BUILDS=1 zig build rook/build rook/test-routes rook/test-features -j4
```

Parallel steps show their output on failure. Omit `ROOK_PARALLEL_BUILDS`
to stream their output as they run.

| Command | Purpose |
| --- | --- |
| `mise run ci` | Install every tool, run `zig build ci`, build the Docker images, and list what was left out |
| `zig build ci` | Run all checks supported on this machine |
| `zig build ci-core` | Run the same checks except `web/native`, which builds and tests the native host from source |
| `zig build check` | Type-check the libraries |
| `zig build test` | Run the libraries' inline Roc `expect` tests |
| `zig build fmt` | Format Roc sources |
| `zig build fmt-check` | Check formatting |
| `./scripts/roc run tools/cli/main.roc help` | Run the framework commands from source without installing a shorthand |
| `zig build kit` | Bundle the Rook app and starter sources into `zig-out/kit/` |
| `zig build kit-test` | Install the local bundle in a temporary Roc home, generate an app and exercise live reload |
| `zig build repo -- platform` | Resolve the pinned web host using the private repository build tasks |
| `zig build packages` | Bundle each library that needs no platform into `zig-out/packages/`, to import by URL |
| `zig build packages-test` | Test each of those from its archive, and run its example from `examples/packages` |
| `zig build stripe/generate` | Rewrite the Stripe package's resource modules from Stripe's pinned OpenAPI spec |
| `zig build stripe/check` | Fail if those modules are not what the spec and config make |
| `zig build stripe/test` | Run the Stripe package's calls against Stripe's fixtures, with no network or key |
| `zig build rook-docs` | Generate the Rook API docs into `dist/docs/rook` |
| `zig build rook/test` | Test Rook's core, the manual, the starter and the SQLite counter |
| `zig build examples/test` | Test the HTTP example and the todo example's in-process tests |
| `zig build examples/smoke` | Check the todo example over real HTTP (needs port 8000 free) |
| `zig build examples/gallery` | Test the four gallery apps over HTTP (native web platform) |
| `zig build examples/potluck` | Serve the potluck example, a Joy front end on a Rook server, with hot reloading |
| `zig build examples/potluck-test` | Test the potluck example (needs port 8000 free) |
| `zig build examples/todo` | Serve the todo example on 127.0.0.1:8000 |

[Build apps with Rook](../tools/README.md) covers the other `rook/...`
steps, and the [web platform README](../platforms/web/README.md) the `web/...`
ones.

Use `./scripts/roc` for other compiler commands, such as `repl`, `deps`, and
`docs`. Invoking plain `roc` uses your separate global installation.

## Compiler and dependency pins

The toolchain uses the Zig-based Roc compiler, pinned to the nightly
`nightly-2026-12-26-fe36e5c`.

`zig build setup` installs an official build into ignored `.tools/roc/` and verifies
its SHA-256 against `toolchain.json`. `.roc-version` and the app manifests
record the same version. The wrapper checks the installed version before use
and keeps compiler caches under ignored `.cache/`.

Platform/package release URLs include their content hashes:

- [basic-cli 0.29.0](https://github.com/roc-lang/basic-cli/releases/tag/0.29.0)
- Rook's [web platform](../platforms/web/README.md), vendored in `platforms/web/dist/`
- [http 1.0.0](https://github.com/roc-lang/http/releases/tag/1.0.0)
- [Compiler nightly](https://github.com/roc-lang/nightlies/releases/tag/nightly-2026-12-26-fe36e5c)

`zig build setup` downloads the platform bundles and their transitive
dependencies, using curl for proxies and custom CA bundles. Then
`roc unbundle` checks each against the hash in its URL. Later runs reuse the
cache.

When upgrading, update the compiler asset URLs/hashes, `.roc-version`, and Roc
manifest pins together, then format and run the checks.

```sh
zig build setup
zig build fmt
zig build fmt-check check test
```

## Roc references

- [Tutorial](https://www.roc-lang.org/tutorial/)
- [Modules and packages](https://www.roc-lang.org/docs/main/langref/modules/)
- [Platforms](https://www.roc-lang.org/docs/main/langref/platforms/)
- [Community](https://roc.zulipchat.com/)
