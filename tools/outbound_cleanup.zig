//! `zig build repo -- web-outbound-cleanup STAGE`: whether the prepared native platform
//! closes an outbound HTTP response that a Roc callback stops reading.
//! platforms/web/tests/outbound-cleanup.roc makes `calls` requests, each to a
//! response that never ends.
const std = @import("std");
const Repo = @import("repo.zig");
const fail = Repo.fail;
const oom = Repo.oom;

/// 20 rounds of the probe's four callbacks, beyond the host's limit of 16
/// open streams, so a stream that stays open stops the probe.
const calls = 80;

pub fn run(repo: Repo, stage: []const u8) void {
    const roc = repo.absolute(repo.environ.get("ROC") orelse repo.path(&.{ ".tools", "roc-nightly", "roc" }));
    const fixture = repo.readFile(repo.path(&.{ "platforms", "web", "tests", "outbound-cleanup.roc" }), 1 << 16) orelse fail("Missing platforms/web/tests/outbound-cleanup.roc", .{});

    const address = std.Io.net.IpAddress.parse("127.0.0.1", 0) catch unreachable;
    var listener = address.listen(repo.io, .{}) catch |err| fail("Cannot listen on 127.0.0.1: {t}", .{err});
    const port = std.fmt.allocPrint(repo.arena, "{d}", .{listener.socket.address.getPort()}) catch oom();
    const server = std.Thread.spawn(.{}, serve, .{ repo.io, &listener }) catch |err| fail("Cannot start the test server: {t}", .{err});

    // Beside the platform, which the fixture names by a relative path.
    const upstream = std.fs.path.join(repo.arena, &.{ repo.absolute(stage), "platforms", "web", "upstream" }) catch oom();
    const scratch = Repo.Scratch.create(repo, upstream);
    const failure = probe(repo, roc, scratch.path, fixture, port);
    scratch.remove(repo);
    if (failure) |message| fail("{s}", .{message});
    server.join();
    repo.out(std.fmt.comptimePrint("All {d} callbacks closed their responses.\n", .{calls}));
}

/// Null when the probe passes; otherwise why it failed.
fn probe(repo: Repo, roc: []const u8, dir: []const u8, fixture: []const u8, port: []const u8) ?[]const u8 {
    const local = std.mem.replaceOwned(u8, repo.arena, fixture, "FIXTURE_PORT", port) catch oom();
    const text = std.mem.replaceOwned(u8, repo.arena, local, "\"./platform/", "\"../platform/") catch oom();
    const source = std.fs.path.join(repo.arena, &.{ dir, "main.roc" }) catch oom();
    const binary = std.fs.path.join(repo.arena, &.{ dir, "probe" }) catch oom();
    std.Io.Dir.cwd().writeFile(repo.io, .{ .sub_path = source, .data = text }) catch |err| return @errorName(err);
    for ([_]struct { []const []const u8, i64 }{
        .{ &.{ roc, "build", std.mem.concat(repo.arena, u8, &.{ "--output=", binary }) catch oom(), source }, 180 },
        .{ &.{binary}, 15 },
    }) |step| {
        const argv, const seconds = step;
        const result = std.process.run(repo.arena, repo.io, .{
            .argv = argv,
            .environ_map = repo.environ,
            .timeout = .{ .duration = .{ .raw = .fromSeconds(seconds), .clock = .awake } },
        }) catch |err| return std.fmt.allocPrint(repo.arena, "{s} failed: {t}", .{ argv[0], err }) catch oom();
        if (result.term != .exited or result.term.exited != 0)
            return std.fmt.allocPrint(repo.arena, "{s} failed: {any}\n{s}{s}", .{ argv[0], result.term, result.stdout, result.stderr }) catch oom();
    }
    return null;
}

/// Answer one connection at a time, each only after the client closed the one
/// before. A response left open leaves the next request unanswered.
fn serve(io: std.Io, listener: *std.Io.net.Server) void {
    for (0..calls) |_| {
        var stream = listener.accept(io) catch |err| fail("Cannot accept a connection: {t}", .{err});
        defer stream.close(io);
        var read_buffer: [8 * 1024]u8 = undefined;
        var write_buffer: [256]u8 = undefined;
        var reader = stream.reader(io, &read_buffer);
        var writer = stream.writer(io, &write_buffer);
        while (reader.interface.takeDelimiterInclusive('\n')) |line| {
            if (std.mem.eql(u8, line, "\r\n")) break;
        } else |err| fail("Expected a request: {t}", .{err});
        writer.interface.writeAll("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\none\r\n") catch continue;
        writer.interface.flush() catch continue;
        _ = reader.interface.discardRemaining() catch {};
    }
}
