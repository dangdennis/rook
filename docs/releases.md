# Releases and versions

What a Rook release covers and what a version number promises.

## Moving from the binary kit

For the next release after 0.2, follow the [quickstart](pages/quickstart.md)
to install the pinned Roc and register Rook with `roc install rook`. You can
remove the old Rook executable from PATH. Keep any library sources your app
still imports. Installing the tool leaves existing projects untouched.

Use `roc check`, `roc test`, `roc fmt` and `roc build` directly. The last
command builds `main.roc` as `main` by default. Pass custom entry points and
output flags directly to Roc. Remove `[app].output` from `rook.toml`.
Inspection commands use `.rook/inspect` and still accept `[app].options`. Run `roc run rook dev` inside an app or
`roc run rook -C shop dev` from its parent. See `roc run rook help all` for
the other framework commands. New apps carry their own sources in
`vendor/rook`, so commit that directory with the app.

## Versions

- Before 1.0, any release can break anything: APIs, defaults, generated code and
  the `roc run rook` commands. There is no deprecation period.
- Every breaking change is in the release notes, with what to change in an app.
- One version covers the whole repository. A release is a tag such as `v0.2.0`.
  The minor number goes up for a release with new features or breaking changes,
  and the patch number for one with fixes only.
- `zig build kit` writes a hash-named Roc app bundle to `zig-out/kit/`.
  The release workflow tests that same bundle with `roc install rook` on both
  supported systems. It adds the full install command to the release notes.
- Each library that needs no platform is also a release of its own, `NAME-VERSION`,
  such as `rook-mail-0.2.0`, which any Roc app can import by URL. `zig build packages`
  bundles them, and the "Publish Rook packages" workflow tests and publishes them.
  "Release Rook" runs it too. A published package is never replaced: a change needs a
  new version.
- The native web platform is built apart from the libraries. Its archives are
  tagged `rook-web-0.1-COMMIT`, and each Rook release pins one by its SHA-256.
- Migrations already applied to a database keep working. Rook compares their
  source, so a release never edits one.
- Each release works with one Roc version, the one in
  [`.roc-version`](../.roc-version). Rook 0.1 and 0.2 need Roc 0.1.0. The
  release after them needs the nightly in that file.
  The manual's footer and the README name the published release's Roc, so change
  both in the release's pull request.

## Packages

| In 0.2 | Preview |
| --- | --- |
| `rook`, `rook-server`, `rook-log` | `rook-dbos`, `rook-temporal`, `rook-worker` |
| `rook-sql`, `rook-jobs` | `rook-mail`, `rook-trace` |
| `rook-auth`, `rook-auth-sqlite`, `rook-auth-postgres` | `rook-mcp`, `llm`, `stripe` |
| `rook-s3` | |

A preview package is not covered by the release, even where it can be
downloaded, and release notes may leave out its changes. To move one into a release,
give it a README, review it against the [review guide](review.md), and use
it in an example.

## Platforms

The framework tool is a Roc app on Basic CLI 0.29.0. Roc compiles it once
during installation and resolves `roc run rook` by compiler version. Each
new starter includes the sources of `rook`, `rook-log`, `rook-server` and
`rook-sql` under `vendor/rook`. Older binary kits remain attached to their
original releases.

Every web app runs on Rook's own web platform, which extends basic-webserver
0.22.0. It targets Linux x86-64 and macOS 11 or later on Apple silicon, both in
one package.

## License

Rook is under the [Universal Permissive License 1.0](../LICENSE), as Roc and
basic-webserver are. The native platform archive in a release carries it as
`ROOK_LICENSE`, basic-webserver's as `LICENSE`, and the notices of everything
linked into it.
