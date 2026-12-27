# Releases and versions

What a Rook release covers and what a version number promises.

## Versions

- Before 1.0, any release can break anything: APIs, defaults, generated code and
  the `rook` command. There is no deprecation period.
- Every breaking change is in the release notes, with what to change in an app.
- One version covers the whole repository. A release is a tag such as `v0.2.0`.
  The minor number goes up for a release with new features or breaking changes,
  and the patch number for one with fixes only.
- A release holds `rook-VERSION-SYSTEM.tar.gz` for each system: the libraries and
  the `rook` command, for an app in its own repository. `zig build kit` packs them, and
  the "Release Rook" workflow tests and publishes them with the notes in `docs/changes/`.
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

Every app runs on Rook's own web platform, which extends basic-webserver
0.22.0. It targets Linux x86-64 and macOS 11 or later on Apple silicon, both in
one package.

## License

Rook is under the [Universal Permissive License 1.0](../LICENSE), as Roc and
basic-webserver are. The native platform archive in a release carries it as
`ROOK_LICENSE`, basic-webserver's as `LICENSE`, and the notices of everything
linked into it.
