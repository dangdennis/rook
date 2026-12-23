# Set up your checkout

To run the shop, start with a Rook checkout, Zig 0.17.0, and a network connection for the first build. The bundled Rook web platform targets Linux x86-64 and macOS on Apple silicon.

## Install Zig

Install Zig 0.17.0 directly or with `mise install zig`. If you don't activate mise in your shell, put `mise exec --` in front of the build command. Then follow [Run your first app](quickstart.md). The build installs the pinned Roc compiler and resolves package dependencies.

You don't need to install Roc separately or add the repo's CLI to your PATH. Rook's web platform is in the checkout, in `platforms/web/dist`. For a source-built host, see the [native platform notes](../../platforms/web/README.md).

If port 8000 is already in use, stop the other app before starting the shop.

## Build it from scratch

Use this path if you want to see what the starter and generator write. From the repository root:

```sh
zig build setup tools
./zig-out/bin/rook new shop-scratch
./zig-out/bin/rook -C apps/shop-scratch generate Order --json --write-access public
./zig-out/bin/rook -C apps/shop-scratch dev
```

Use a fresh name if you already have `shop-scratch`. Open the address printed by the server and add `/orders`. The generator adds `Orders.roc`, a numbered migration and their registration in `main.roc`. The generated app uses local SQLite by default. `--write-access public` opens writes for the loopback exercise; give a real app its own write policy.

## Run the smoke test

Stop the shop, then run `zig build rook/test-shop` from the root. The check needs `curl` and port 8000 free. It tests form responses and reads the same order after a restart. Its database is temporary and separate from your shop.
