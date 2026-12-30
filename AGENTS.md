# Rook agent guidance

## Set up and check

```sh
mise trust && mise run setup   # Zig, the Roc compiler, every Roc package
mise run check                 # the quick checks, while you work
mise run ci                    # every check this machine supports: the proof to merge on
mise run doctor                # what is missing or the wrong version, and the fix
```

- Run other steps as `mise exec -- zig build STEP`; `zig build -l` lists them.
  Rook's native platform and workers need `mise run setup:platform`.
- Behind a proxy, setup works as is: it downloads Roc packages with curl
  (`HTTPS_PROXY`, `CURL_CA_BUNDLE`), and falls back to Zig's PyPI wheel where
  ziglang.org is blocked. The Roc compiler's own downloader ignores proxies,
  so when a step fails with `DownloadFailed`, run `mise run setup` again rather
  than retrying the step.
- GitHub's workflows start only by hand. Don't add `push`, `pull_request` or
  `schedule` triggers; start one with `gh workflow run` for a system you lack.
- No mise in a sandbox? `npm install -g @jdxcode/mise` installs it.
- Don't add Python. The Rook app runs on Basic CLI (`tools/cli/`). Native tooling is
  Zig (`tools/`, `build/`) and POSIX shell (`scripts/`).

## Documentation

Whenever you write or edit documentation anywhere in Rook, use both skills,
even for small changes.

1. Read and apply [technical-writing](.agents/skills/technical-writing/SKILL.md)
   to structure the document and write the text.
2. Review the changes with [unslop](.agents/skills/unslop/SKILL.md).
   Cut filler and replace vague claims with specifics.

## Entire

The repository records agent sessions with [Entire](CONTRIBUTING.md#agent-sessions-with-entire).
`.claude/settings.json` and `.codex/hooks.json` hold its hooks, and each one
exits quietly when `entire` is not on `PATH`, so a session without it works as
before. Commits made in a recorded session get an `Entire-Checkpoint` trailer:
leave it in place. Change those files with `entire enable` or
`entire configure` rather than by hand.

## Roc

For Roc code, libraries, compiler errors, or native platform work, read
`.agents/skills/roc-development/SKILL.md` and the references relevant to the task.
The skill is version-aware and includes this project's verified commands.

Use `./scripts/roc` for the pinned compiler. Preserve existing uncommitted work;
format only files changed for the task, with one blank line between
definitions (see the skill's "Implement and verify").

Roc bugs met while building Rook are in
[docs/roc-bugs.md](docs/roc-bugs.md), each with its workaround. The ones met
most often:

- `roc test` runs an interpreter, so some miscompiles appear only in a built
  app. After a library refactor, even a type-only one, also run the smoke test
  of an app that uses it (`zig build rook/test`, `zig build rook/test-routes`).
- `?` on a stored single-tag error union can crash a compiled app. Write
  `x ? |_| NewTag` or a `match` instead of a bare `?` into a wider error type.
- A build that reports a compile error still writes a binary, which crashes at
  the bad expression. Read the whole build output.
- Annotate effectful wrapper closures and exported numeric lambdas; without an
  annotation the type checker can hang or the compiler crash.
- A one-field record `{ id }` parses as a block: write `{ id: id }`.
- Decoding a SQLite row into a record of more than about 7 fields makes
  optimized builds take minutes. Keep row records small and join in Roc.
- Never give untrusted JSON to `Json.parse` directly; `Req.json` checks depth.

## Examples

The gallery apps, the small hello, todo and HTTP examples, and the shop, counter,
jobs and workflow examples the manual walks through are in
[examples/](examples/README.md). The gallery and small examples have
`examples/...` steps; the manual's examples, `docs/`, `site/` and `tests/` have
`rook/...` steps. After a library change that could break an app, also run
`zig build examples/gallery`.

## Type safety, functional design and web security

- Parse at the boundary. Use an opaque type with a checked constructor for values
  with invariants, such as `Origin`, `LocalUrl`, `Secret` or an authenticated
  principal. Let downstream functions require the proof the operation needs.
  A syntactically valid URL still needs a destination policy.
- Represent mutually exclusive cases with a tag union. Match exhaustively, keep
  failure reasons typed, and translate them into safe HTTP responses at the edge.
  Avoid crashes, unchecked conversions and silent fallbacks on external data.
- Keep decisions pure. Pass I/O explicitly to a small effectful layer. Share one
  implementation of each policy across ordinary requests, streams and workers.
  Keep authorization and tool registration in the application. Ship no built-in
  MCP tools. Put protocol fixtures in tests/mcp.
- Derive ownership from the authenticated principal and scope reads and writes
  together. Bind SQL parameters. Reserve scarce capacity atomically before
  expensive work. Bound input, nesting, deadlines, concurrency and output.
  Keep secrets and raw request targets out of logs. Require verified TLS for
  remote credentials and guard redirects in the sending transport.
- When replacing an API, search for every caller, generated starter, manual page
  and example. Migrate them together, remove superseded paths, and document
  breaking changes. Preserve applied migrations and version durable wire formats.
- Exercise failure and success at the public boundary. Include cross-owner denial,
  limits, concurrent access and rollback where relevant. For type guarantees,
  compile valid and invalid consumers. Run compiled integration tests for effects.

Useful references include [Parse, don't validate](https://lexi-lambda.github.io/blog/2019/11/05/parse-don-t-validate/),
[OWASP ASVS](https://asvs.owasp.org/) and the
[Microsoft API guidelines](https://github.com/microsoft/api-guidelines/blob/vNext/azure/Guidelines.md).
