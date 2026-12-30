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

/// Private entry point for the Zig build graph. Nothing is installed.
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
    if (is(command, "bench-build") and args.len == 2) return bench.builds(repo);
    if (is(command, "bench-chapters") and args.len == 3) return bench.chapters(repo, args[2]);
    if (is(command, "bench") and args.len == 4) return bench.loopback(repo, args[2], args[3], false);

    if (is(command, "dbos-worker") and args.len == 2) return dbos.worker(repo, false);

    if (is(command, "dbos-codegen") and args.len == 3) return dbos.codegen(repo, args[2], false);

    if (is(command, "bench") and args.len == 5 and is(args[4], "--postgres")) return bench.loopback(repo, args[2], args[3], true);
    if (is(command, "dbos-worker") and args.len == 3 and is(args[2], "--test")) return dbos.worker(repo, true);
    if (is(command, "dbos-codegen") and args.len == 4 and is(args[3], "--check")) return dbos.codegen(repo, args[2], true);
    return error.InvalidToolArguments;
}

fn runSetup(init: std.process.Init, repo: Repo) !void {
    std.process.setCurrentPath(init.io, repo.root) catch |err| std.process.fatal("Cannot enter {s}: {t}", .{ repo.root, err });
    try setup.run(init);
    roc.cachePlatform(repo);
    packages.fetchAll(repo);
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
