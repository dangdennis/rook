//! Rook's build tools, run by the steps in build.zig and usable directly from
//! anywhere in the repository (`zig build tools` puts `rook-helper` in zig-out/bin).
//!
//!     rook-helper setup
//!         Install the pinned compiler into .tools/,
//!         then cache every Roc package the sources name (see tools/packages.zig).
//!     rook-helper roc COMMAND SOURCE [OPTIONS...]
//!         Run the pinned compiler on SOURCE with its pinned packages.
//!     rook-helper build SOURCE OUTPUT [OPTIONS...]
//!         `roc build` SOURCE into OUTPUT unless nothing it reads has changed.
//!     rook-helper platform
//!         Unpack the pinned Rook web platform and print its main.roc.
//!     rook-helper pg COMMAND [ARGS...]
//!         Run COMMAND against a throwaway PostgreSQL cluster.
//!     rook-helper port
//!         Print a TCP port on 127.0.0.1 that nothing listens on.
//!     rook-helper pg-tls COMMAND [ARGS...]
//!         Run COMMAND against a throwaway PostgreSQL cluster over verified TLS.
//!     rook-helper web-toolchain | web-prepare | web-package | web-package-verify | web-outbound-cleanup | dbos-workflows
//!         Build the native Rook web platform from source (see tools/web.zig).
//!     rook-helper rook [-C DIR] COMMAND [ARGS...]
//!         The Rook command line, implemented in tools/cli/main.roc.
const std = @import("std");
const setup = @import("setup.zig");
const Repo = @import("repo.zig");
const roc = @import("roc.zig");
const packages = @import("packages.zig");
const pg = @import("pg.zig");
const web = @import("web.zig");
const bench = @import("bench.zig");
const dbos = @import("dbos.zig");
const host = @import("host.zig");
const outbound_cleanup = @import("outbound_cleanup.zig");

const usage =
    \\usage: rook-helper setup
    \\       rook-helper roc version
    \\       rook-helper roc COMMAND SOURCE [OPTIONS...]
    \\       rook-helper build SOURCE OUTPUT [OPTIONS...]
    \\       rook-helper platform
    \\       rook-helper pg COMMAND [ARGS...]
    \\       rook-helper port
    \\       rook-helper pg-tls COMMAND [ARGS...]
    \\       rook-helper web-toolchain
    \\       rook-helper web-prepare [--replace] STAGE [--dbos] [--temporal]
    \\       rook-helper web-package STAGE OUTPUT
    \\       rook-helper web-package-verify BUNDLE
    \\       rook-helper web-outbound-cleanup STAGE
    \\       rook-helper dbos-workflows APP OUTPUT
    \\       rook-helper lock-dir
    \\       rook-helper bench|bench-pg MANUAL COUNTER
    \\       rook-helper bench-build | bench-chapters BINARY
    \\       rook-helper dbos-codegen|dbos-check MANIFEST
    \\       rook-helper dbos-worker | dbos-test
    \\       rook-helper rook [-C DIR] COMMAND [ARGS...]   (the same as rook; see `rook help all`)
;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    // `build` in host.zig links `zig-cc` to this program as Cargo's C compiler.
    if (std.mem.eql(u8, std.fs.path.basename(args[0]), "zig-cc")) host.zigCc(init, args[1..]);
    const is = struct {
        fn f(a: []const u8, b: []const u8) bool {
            return std.mem.eql(u8, a, b);
        }
    }.f;
    const command = if (args.len > 1) args[1] else "";
    if (is(command, "rook")) return runRook(init, try std.fmt.allocPrint(init.arena.allocator(), "{s} rook", .{args[0]}), args[2..]);
    const repo = try Repo.find(init);
    if (is(command, "setup") and args.len == 2) return runSetup(init, repo);
    if (is(command, "roc") and args.len == 3 and is(args[2], "version")) return repo.exec(&.{ repo.compiler(), "version" }, null);
    if (is(command, "roc") and args.len >= 4) roc.run(repo, args[2], args[3], args[4..]);
    if (is(command, "build") and args.len >= 4) return roc.build(repo, args[2], args[3], args[4..]);
    if (is(command, "platform") and args.len == 2) return roc.platform(repo);
    if (is(command, "pg") and args.len >= 3) pg.run(repo, args[2..]);
    if (is(command, "port") and args.len == 2) {
        repo.out(try std.fmt.allocPrint(repo.arena, "{d}\n", .{pg.freePort(repo)}));
        return;
    }
    if (is(command, "pg-tls") and args.len >= 3) web.pgTls(repo, args[2..]);
    if (is(command, "web-toolchain") and args.len == 2) return web.toolchain(repo);
    if (is(command, "web-prepare") and args.len >= 3) return web.prepare(repo, args[2..]);
    if (is(command, "web-package") and args.len == 4) return web.package(repo, args[2], args[3]);
    if (is(command, "web-package-verify") and args.len == 3) return web.verifyPackage(repo, args[2]);
    if (is(command, "web-outbound-cleanup") and args.len == 3) return outbound_cleanup.run(repo, args[2]);
    if (is(command, "dbos-workflows") and args.len == 4) return web.workflows(repo, args[2], args[3]);
    if (is(command, "lock-dir") and args.len == 2) return lockDir(repo);
    if (is(command, "bench-build") and args.len == 2) return bench.builds(repo);
    if (is(command, "bench-chapters") and args.len == 3) return bench.chapters(repo, args[2]);
    if (is(command, "bench") and args.len == 4) return bench.loopback(repo, args[2], args[3], false);
    if (is(command, "bench-pg") and args.len == 4) return bench.loopback(repo, args[2], args[3], true);
    if (is(command, "dbos-worker") and args.len == 2) return dbos.worker(repo, false);
    if (is(command, "dbos-test") and args.len == 2) return dbos.worker(repo, true);
    if (is(command, "dbos-codegen") and args.len == 3) return dbos.codegen(repo, args[2], false);
    if (is(command, "dbos-check") and args.len == 3) return dbos.codegen(repo, args[2], true);
    std.process.fatal("{s}", .{usage});
}

/// `rook-helper setup` and `rook setup`: install the compiler and the packages in the
/// repository or release this program belongs to.
fn runSetup(init: std.process.Init, repo: Repo) !void {
    std.process.setCurrentPath(init.io, repo.root) catch |err| std.process.fatal("Cannot enter {s}: {t}", .{ repo.root, err });
    try setup.run(init);
    packages.fetchAll(repo);
}

/// Preserve the user's invocation in the starter instructions.
fn runRook(init: std.process.Init, invoked: []const u8, args: []const []const u8) !void {
    const arena = init.arena.allocator();
    const bin = try std.process.executableDirPathAlloc(init.io, arena);
    const cli = try std.fs.path.join(arena, &.{ bin, "rook" });
    const argv = try arena.alloc([]const u8, args.len + 1);
    argv[0] = invoked;
    @memcpy(argv[1..], args);
    const err = std.process.replace(init.io, .{
        .exe = .{ .explicit = .{ .dir = std.Io.Dir.cwd(), .path = cli } },
        .argv = argv,
    });
    Repo.fail("Cannot run {s}: {t}. Keep rook and rook-helper together.", .{ cli, err });
}

/// Basic CLI has no flock. Signal readiness after locking, then hold the
/// directory until the caller closes its pipe (also happens on caller exit).
fn lockDir(repo: Repo) !void {
    const dir = try std.Io.Dir.cwd().openDir(repo.io, ".", .{ .iterate = true });
    defer dir.close(repo.io);
    const file: std.Io.File = .{ .handle = dir.handle, .flags = .{ .nonblocking = false } };
    try file.lock(repo.io, .exclusive);
    repo.out("1");
    var buffer: [1]u8 = undefined;
    var reader = std.Io.File.stdin().readerStreaming(repo.io, &buffer);
    _ = reader.interface.takeByte() catch |err| switch (err) {
        error.EndOfStream => return,
        else => return err,
    };
}

test {
    _ = roc;
    _ = packages;
    _ = pg;
    _ = web;
    _ = bench;
    _ = dbos;
    _ = @import("http.zig");
    _ = @import("regex.zig");
    _ = host;
}
