# Set up your checkout

You need a checkout of Rook's repository to run its examples or to change Rook. To build an app of your own, follow [Run your first app](quickstart.md) instead.

## Install the tools

Clone the repository. With [mise](https://mise.jdx.dev/getting-started.html) installed, run this from its root:

```sh
mise trust && mise run setup
```

That installs Zig 0.17.0, the pinned Roc compiler and every Roc package. If you don't activate mise in your shell, put `mise exec --` in front of each `zig build` command in this manual. Without mise, install Zig 0.17.0 yourself and run `zig build setup`.

Rook's web platform targets Linux x86-64 and macOS on Apple silicon. Setup downloads it from GitHub Releases and caches it in `platforms/web/dist`. For a source-built host, see the [native platform notes](../../platforms/web/README.md).

## Run the finished shop

`examples/shop` is the shop that the walkthrough builds:

```sh
zig build rook/shop
```

It listens on [http://127.0.0.1:8000/orders](http://127.0.0.1:8000/orders), where the walkthrough's own app uses port 3000. If port 8000 is already in use, stop the other app first. The shop allows writes without a login; don't expose it to the internet.

## Build it from scratch

[Run your first app](quickstart.md) and [Create your first order](features.md) use the installed app. To try the source directly, run `./scripts/roc run tools/cli/main.roc new NAME` from the checkout root. This creates `apps/NAME` with imports pointing at the checkout's libraries.

## Run the smoke test

Stop the shop, then run `zig build rook/test-shop` from the root. The check needs `curl` and port 8000 free. It tests form responses and reads the same order after a restart. Its database is temporary and separate from your shop.
