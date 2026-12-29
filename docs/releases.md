# Rook releases

[Install Rook](pages/quickstart.md) with the compiler in [`.roc-version`](../.roc-version).
Each [CLI release](https://github.com/dangdennis/rook/releases) provides
a complete `roc install` command. Roc verifies the content hash, compiles the app
on Basic CLI and keeps it in the installation directory for that compiler.

## Installing another version

A shorthand belongs to one URL per Roc version. If `rook` is taken, choose
a distinct name for the version you want to run.

```sh
roc install rook_030 https://github.com/dangdennis/rook/releases/download/v0.3.0/rsRqQaoadJtAUFSgAu6hh3fEdZf9Wjyqo7PTW1kaz6m.tar.zst
roc run rook_030 help
roc run rook_030 dev
```

Use that name wherever a command shows `roc run rook`. Installing a tool
leaves existing projects untouched. Keep the library sources in
`vendor/rook` together when updating a project.

## Versions

Rook uses one version for the framework and its library releases. Before
1.0, any release can change APIs, defaults or generated code. Increment the
minor version for features and breaking changes, or the patch version for
fixes. Keep applied database migrations unchanged.

## Publishing a release

1. Update `build.zig.zon` and write `docs/changes/VERSION.md`. Confirm
   the compiler pin and platform archive in `platforms/web/package.json`.
2. Run `zig build kit`. Read the archive name from `zig-out/kit/bundle` and
   put the full versioned GitHub install command in the README and quickstart.
   Run `zig build packages` to get the library URLs. Verify the examples
   in the [package guide](pages/packages.md) use those exact URLs.
3. Run `zig build kit-test packages-test rook/docs rook/test-docs`.
   Dispatch [Release Rook](https://github.com/dangdennis/rook/actions/workflows/rook-release.yml)
   with publication off. Check both platforms at the release commit.
4. From the same commit on the default branch, dispatch **Release Rook**
   with publication on. The workflow checks the public web archive, creates
   a prerelease at the final tag and installs it on Linux x86-64 and macOS
   Apple silicon with empty Roc caches. When both consumers pass, it publishes
   the libraries in dependency order, promotes that release and checks the
   stable download.
5. Verify the release page, its installation command and the final smoke test.
   For a transient error, rerun the failed jobs at the same commit. A tag
   conflict or changed archive requires a fresh version. Keep failed candidates
   marked as prereleases and keep Latest on a working release.

## Web packages

On Linux x86-64 run `mise run setup` then `mise exec -- tools/web-packages.sh` from a committed checkout. It builds eight candidate packages for the existing 0.3.0 core and the web platform in `platforms/web/package.json`. It publishes nothing.

The compiler checks every platform target while bundling even when the platform is a URL dependency. This build limits a temporary copy of its manifest to the shipped hosts. It then unbundles and tests each archive with the original platform. No modified platform files ship to consumers.

The script writes `zig-out/web-packages/<commit>/urls` after every archive passes its checks. Use that commit’s file for the exact assets in dependency order. Roc requires a separate version URL per library. The [0.3.1 library tags](pages/packages.md#web-packages) are independent of the CLI. Publish the reviewed web platform first, then attach only the archive named on each line to its matching tag. Preserve existing tags. Verify a consumer with empty caches before updating downstream pins.

Run **Release Rook web packages** on the default branch. An empty input only tests the build. For publication, pass the SHA-256 digest of the reviewed `urls` file as `manifest_sha256`. The workflow checks the digest and compares each public download with its archive before continuing. To resume a partial release, rerun the same commit with the same digest.

## Packages

| Supported | Preview |
| --- | --- |
| `rook`, `rook-server`, `rook-log` | `rook-dbos`, `rook-temporal`, `rook-worker` |
| `rook-sql`, `rook-jobs` | `rook-mail`, `rook-trace` |
| `rook-auth`, `rook-auth-sqlite`, `rook-auth-postgres` | `rook-mcp`, `llm`, `stripe` |
| `rook-s3` | `rook-webhook` |

A preview package is not covered by the release, even where it can be
downloaded, and release notes may leave out its changes. To move one into a release,
give it a README, review it against the [review guide](review.md), and use
it in an example.

## Platforms

A Rook app runs on the [web platform](../platforms/web/README.md). One
archive contains Linux x86-64 and macOS Apple silicon hosts. The web platform
has its own tag and checksum. Verify the pinned asset is public before
publishing a framework release.

## License

Rook is under the [Universal Permissive License 1.0](../LICENSE), as Roc and
basic-webserver are. The native platform archive in a release carries it as
`ROOK_LICENSE`, basic-webserver's as `LICENSE`, and the notices of everything
linked into it.
