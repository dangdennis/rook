# Contributing to Rook

## Set up

Install [mise](https://mise.jdx.dev/getting-started.html), then from a fresh clone:

```sh
mise trust
mise run setup
```

Setup installs Zig 0.17, the pinned Roc compiler, every Roc package the
sources use, and the
[Entire](#agent-sessions-with-entire) CLI. Every
version is pinned: tools in [`mise.toml`](mise.toml), the Roc compiler in
[`toolchain.json`](toolchain.json), and each Roc package by the hash in its
URL. Once setup has run, building and testing Roc code needs no network.
Use `./scripts/roc run tools/cli/main.roc help` to run the source app.
`zig build kit-test` exercises `roc install rook` and `roc run rook` in an
isolated install directory.

Working on a heavier area? Add its tools:

| Area | Command | Adds |
| --- | --- | --- |
| Rook's native platform and workers | `mise run setup:platform` | Rust, protoc, PostgreSQL, Temporal |

## Check

```sh
mise run check    # while you work: a few minutes
mise run ci       # before a pull request merges: everything
```

`check` runs the build tools' tests, type checks, the libraries' Roc tests,
the examples' tests and the todo smoke test over real HTTP (it needs port
8000 free).

`ci` installs every pinned tool, then runs all checks this machine supports:
those above, the `rook/...` suites, the native platform built from source, the
linked worker on DBOS and Temporal, the dependency audit, and the Docker
images if Docker is running. It ends with the checks it left out and why, and
a line to quote in the pull request, such as
`Local CI: pass on Darwin arm64, 1a2b3c4`. Commit first: the native platform
is built from `HEAD`. On Linux its Temporal checks need Docker.

GitHub's workflows run the same steps, and only when someone starts them:
use them for a system you don't have, with
`gh workflow run rook-native-postgres.yml --ref BRANCH`.

## When something is missing

```sh
mise run doctor
```

It lists each tool with the version found, the version wanted, and the
command that fixes it. (`roc run rook doctor` is different: it checks a Rook app.)

## Behind a proxy

Setup's downloads go through mise and curl, which honor `HTTPS_PROXY` and
`NO_PROXY`. If the proxy has its own certificate authority, point
`SSL_CERT_FILE` and `CURL_CA_BUNDLE` at it. The Roc compiler can't download
through a proxy, so `zig build setup` puts every package in its cache
first. Where ziglang.org is blocked, setup takes the same Zig release from
its PyPI wheel, checks its SHA-256, and links it as mise's Zig.

## Agent sessions with Entire

The repository is set up for [Entire](https://docs.entire.com/quickstart),
which records Claude Code and Codex sessions beside the commits they made.
`entire enable` wrote the committed files: [`.entire/settings.json`](.entire/settings.json),
the hooks in [`.claude/settings.json`](.claude/settings.json) and
[`.codex/hooks.json`](.codex/hooks.json). Each hook does nothing when
`entire` is not on `PATH`, so Entire stays optional.

To use it, once per clone:

```sh
mise install github:entireio/cli    # `mise run setup` does this too
entire login
entire enable --agent claude-code   # installs Entire's git hooks in .git/hooks
entire enable --agent codex
entire status --detailed
```

Start the agent from a shell where mise puts `entire` on `PATH` (with
`mise activate`, or through `mise exec -- claude`), and start a new session
after enabling: a running one does not pick up the hooks. Codex asks you to trust
the project's hooks; `entire status --detailed` shows whether it has. Commits made in a
session get an `Entire-Checkpoint` trailer. The checkpoints hold the session
transcripts, and this repository is public, so the committed settings keep them
in your clone: `git push` doesn't upload them. To push commits through Entire's
mirror of this repository, which forwards pushes to GitHub:

```sh
entire repo remote add entire
git push entire
```

## License

Rook is under the [Universal Permissive License 1.0](LICENSE). By contributing,
you agree to license your contribution under it.

## More

- [Development guide](docs/development.md): every command and how the pins work.
- [AGENTS.md](AGENTS.md): notes for coding agents, including the
  Roc bugs met while building Rook, listed in [docs/roc-bugs.md](docs/roc-bugs.md).

## Protect agent transcripts

Entire checkpoints can include prompts, file excerpts and tool output. Use synthetic
fixtures and select only the fields needed for diagnostics. Never print live tokens,
connection strings or complete environments. Before pushing recorded work, review
the checkpoint and confirm the destination and reader access. Include checkpoint
refs and mirrors in retention reviews. If a credential was recorded, revoke or
rotate it promptly and coordinate removal of retained copies with the repository
owner. Deleting a working-tree file leaves prior checkpoints intact.
