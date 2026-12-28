//! Rocky's tools, run by the steps in build.zig and usable directly from
//! anywhere in the repository (`zig build tools` puts `rocky` in zig-out/bin).
//!
//!     rocky setup
//!         Install the pinned compiler into .tools/,
//!         then cache every Roc package the sources name (see tools/packages.zig).
//!     rocky roc COMMAND SOURCE [OPTIONS...]
//!         Run the pinned compiler on SOURCE with its pinned packages.
//!     rocky build SOURCE OUTPUT [OPTIONS...]
//!         `roc build` SOURCE into OUTPUT unless nothing it reads has changed.
//!     rocky platform
//!         Unpack the pinned Rook web platform and print its main.roc.
//!     rocky pg COMMAND [ARGS...]
//!         Run COMMAND against a throwaway PostgreSQL cluster.
//!     rocky port
//!         Print a TCP port on 127.0.0.1 that nothing listens on.
//!     rocky pg-tls COMMAND [ARGS...]
//!         Run COMMAND against a throwaway PostgreSQL cluster over verified TLS.
//!     rocky web-toolchain | web-prepare | web-package | web-package-verify | web-outbound-cleanup | dbos-workflows
//!         Build the native Rook web platform from source (see tools/web.zig).
//!     rocky rook [-C DIR] COMMAND [ARGS...]
//!         The Rook command line, also installed as `rook` (see tools/rook.zig).
const std = @import("std");
const setup = @import("setup.zig");
const Repo = @import("repo.zig");
const roc = @import("roc.zig");
const packages = @import("packages.zig");
const pg = @import("pg.zig");
const web = @import("web.zig");
const rook = @import("rook.zig");
const host = @import("host.zig");
const outbound_cleanup = @import("outbound_cleanup.zig");

const usage =
    \\usage: rocky setup
    \\       rocky roc COMMAND SOURCE [OPTIONS...]
    \\       rocky build SOURCE OUTPUT [OPTIONS...]
    \\       rocky platform
    \\       rocky pg COMMAND [ARGS...]
    \\       rocky port
    \\       rocky pg-tls COMMAND [ARGS...]
    \\       rocky web-toolchain
    \\       rocky web-prepare [--replace] STAGE [--dbos] [--temporal]
    \\       rocky web-package STAGE OUTPUT
    \\       rocky web-package-verify BUNDLE
    \\       rocky web-outbound-cleanup STAGE
    \\       rocky dbos-workflows APP OUTPUT
    \\       rocky rook [-C DIR] COMMAND [ARGS...]   (the same as rook; see `rook help all`)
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
    // Installed as `rook` too: `rook ARGS` is `rocky rook ARGS`.
    if (args.len > 0 and is(std.fs.path.basename(args[0]), "rook")) return runRook(init, args[0], args[1..]);
    const command = if (args.len > 1) args[1] else "";
    if (is(command, "rook")) return runRook(init, try std.fmt.allocPrint(init.arena.allocator(), "{s} rook", .{args[0]}), args[2..]);
    const repo = try Repo.find(init);
    if (is(command, "setup") and args.len == 2) return runSetup(init, repo);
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
    std.process.fatal("{s}", .{usage});
}

/// `rocky setup` and `rook setup`: install the compiler and the packages in the
/// repository or release this program belongs to.
fn runSetup(init: std.process.Init, repo: Repo) !void {
    std.process.setCurrentPath(init.io, repo.root) catch |err| std.process.fatal("Cannot enter {s}: {t}", .{ repo.root, err });
    try setup.run(init);
    packages.fetchAll(repo);
}

/// `rook [-C DIR] COMMAND ...`: enter DIR first, so that it may lie in another checkout.
/// `invoked` is what the user typed to run it.
fn runRook(init: std.process.Init, invoked: []const u8, args: []const []const u8) !void {
    var rest = args;
    if (rest.len >= 2 and (std.mem.eql(u8, rest[0], "-C") or std.mem.eql(u8, rest[0], "--directory"))) {
        std.process.setCurrentPath(init.io, rest[1]) catch |err| std.process.fatal("Cannot enter {s}: {t}", .{ rest[1], err });
        rest = rest[2..];
    }
    const repo = try Repo.find(init);
    if (rest.len == 1 and std.mem.eql(u8, rest[0], "setup")) return runSetup(init, repo);
    return rook.run(repo, invoked, rest);
}

test {
    _ = roc;
    _ = packages;
    _ = pg;
    _ = web;
    _ = rook;
    _ = host;
}
