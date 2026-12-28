//! `zig build repo -- pg COMMAND [ARGS...]`: run COMMAND against a throwaway PostgreSQL
//! cluster on 127.0.0.1 with password authentication, then remove the cluster.
//! COMMAND gets PGHOST, PGPORT, PGDATABASE, PGUSER, PGPASSWORD, PGSSLMODE, PSQL
//! and DBOS_SYSTEM_DATABASE_URL, and no other PG* variables.
//!
//! Needs PostgreSQL 16+ server tools on PATH or under `pg_config --bindir`.
//! PostgreSQL refuses to run as root, so as root on Linux the server runs as the
//! `postgres` user (or `nobody`) and COMMAND still runs as root.
const std = @import("std");
const builtin = @import("builtin");
const Repo = @import("repo.zig");
const fail = Repo.fail;
const oom = Repo.oom;

pub fn run(repo: Repo, command: []const []const u8) noreturn {
    const initdb = program(repo, "initdb");
    const ctl = program(repo, "pg_ctl");
    const psql = program(repo, "psql");

    const parent = repo.environ.get("TMPDIR") orelse "/tmp";
    const tmp = Repo.Scratch.create(repo, parent);
    const owner = serverOwner(repo);
    if (owner) |o| own(repo, tmp, tmp.path, o, true);
    const data = join(repo, tmp.path, "db");
    var secret: [24]u8 = undefined;
    repo.io.random(&secret);
    const password = std.fmt.allocPrint(repo.arena, "{x}", .{&secret}) catch oom();
    const pwfile = join(repo, tmp.path, "init-password");
    {
        const file = std.Io.Dir.cwd().createFile(repo.io, pwfile, .{ .permissions = .fromMode(0o600) }) catch |err| fail("Cannot write {s}: {t}", .{ pwfile, err });
        defer file.close(repo.io);
        file.writeStreamingAll(repo.io, password) catch |err| fail("Cannot write {s}: {t}", .{ pwfile, err });
    }
    if (owner) |o| own(repo, tmp, pwfile, o, false);
    const port = std.fmt.allocPrint(repo.arena, "{d}", .{freePort(repo)}) catch oom();
    quiet(repo, owner, &.{ initdb, "-D", data, "-U", "rook", "--locale=C", "--encoding=UTF8", "--pwfile", pwfile, "--auth=scram-sha-256" }, tmp, null, "postgres.log");
    std.Io.Dir.cwd().deleteFile(repo.io, pwfile) catch {};
    const options = std.fmt.allocPrint(repo.arena, "-h 127.0.0.1 -p {s} -c unix_socket_directories=''", .{port}) catch oom();
    quiet(repo, owner, &.{ ctl, "-D", data, "-w", "-o", options, "-l", join(repo, tmp.path, "postgres.log"), "start" }, tmp, null, "postgres.log");

    var environ = std.process.Environ.Map.init(repo.arena);
    var entries = repo.environ.iterator();
    while (entries.next()) |entry| {
        if (!std.mem.startsWith(u8, entry.key_ptr.*, "PG")) environ.put(entry.key_ptr.*, entry.value_ptr.*) catch oom();
    }
    const url = std.fmt.allocPrint(repo.arena, "postgresql://rook:{s}@127.0.0.1:{s}/postgres", .{ password, port }) catch oom();
    for ([_][2][]const u8{
        .{ "PGHOST", "127.0.0.1" },  .{ "PGPORT", port },                  .{ "PGDATABASE", "postgres" },
        .{ "PGUSER", "rook" },       .{ "PGPASSWORD", password },          .{ "PSQL", psql },
        .{ "PGSSLMODE", "disable" }, .{ "DBOS_SYSTEM_DATABASE_URL", url },
    }) |pair| environ.put(pair[0], pair[1]) catch oom();

    const status: u8 = status: {
        var child = std.process.spawn(repo.io, .{ .argv = command, .environ_map = &environ }) catch |err| {
            std.debug.print("Cannot run {s}: {t}\n", .{ command[0], err });
            break :status 127;
        };
        const term = child.wait(repo.io) catch break :status 1;
        break :status if (term == .exited) term.exited else 1;
    };
    quiet(repo, owner, &.{ ctl, "-D", data, "-w", "-m", "fast", "stop" }, tmp, null, "postgres.log");
    tmp.remove(repo);
    std.process.exit(status);
}

/// A port nothing listens on right now.
pub fn freePort(repo: Repo) u16 {
    const address = std.Io.net.IpAddress.parse("127.0.0.1", 0) catch unreachable;
    var server = address.listen(repo.io, .{}) catch |err| fail("Cannot find a free port: {t}", .{err});
    defer server.deinit(repo.io);
    return server.socket.address.getPort();
}

pub fn program(repo: Repo, name: []const u8) []const u8 {
    const search = repo.environ.get("PATH") orelse "";
    var dirs = std.mem.tokenizeScalar(u8, search, ':');
    while (dirs.next()) |dir| {
        const candidate = join(repo, dir, name);
        if (repo.exists(candidate)) return candidate;
    }
    if (std.process.run(repo.arena, repo.io, .{ .argv = &.{ "pg_config", "--bindir" } })) |result| {
        const candidate = join(repo, std.mem.trim(u8, result.stdout, " \n"), name);
        if (repo.exists(candidate)) return candidate;
    } else |_| {}
    fail("Install PostgreSQL 16+ server and client tools for this test (missing {s}).", .{name});
}

/// Run a PostgreSQL tool in `tmp`, as `owner` when given, showing its output and
/// `server_log` (a file in `tmp`) only when it fails.
pub fn quiet(repo: Repo, owner: ?Owner, argv: []const []const u8, tmp: Repo.Scratch, environ: ?*const std.process.Environ.Map, server_log: []const u8) void {
    const output = join(repo, tmp.path, "tool.log");
    const log = std.Io.Dir.cwd().createFile(repo.io, output, .{}) catch |err| {
        tmp.remove(repo);
        fail("Cannot write {s}: {t}", .{ output, err });
    };
    const term = term: {
        defer log.close(repo.io);
        var child = std.process.spawn(repo.io, .{
            .argv = argv,
            .stdin = .ignore,
            .stdout = .{ .file = log },
            .stderr = .{ .file = log },
            .uid = if (owner) |o| o.uid else null,
            .gid = if (owner) |o| o.gid else null,
            .environ_map = environ,
        }) catch |err| {
            tmp.remove(repo);
            fail("Cannot run {s}: {t}", .{ argv[0], err });
        };
        break :term child.wait(repo.io) catch |err| {
            tmp.remove(repo);
            fail("{s} failed: {t}", .{ argv[0], err });
        };
    };
    if (term != .exited or term.exited != 0) {
        if (repo.readFile(output, 1 << 20)) |text| std.debug.print("{s}", .{text});
        if (repo.readFile(join(repo, tmp.path, server_log), 1 << 20)) |text| std.debug.print("{s}", .{text});
        tmp.remove(repo);
        fail("{s} failed", .{std.fs.path.basename(argv[0])});
    }
}

pub const Owner = struct { uid: std.posix.uid_t, gid: std.posix.gid_t };

/// Who runs the server: null unless this process is root on Linux, then the
/// `postgres` account, or `nobody` when there is none.
pub fn serverOwner(repo: Repo) ?Owner {
    if (builtin.os.tag != .linux or std.os.linux.geteuid() != 0) return null;
    const passwd = repo.readFile("/etc/passwd", 1 << 20) orelse fail("PostgreSQL will not run as root, and /etc/passwd is unreadable", .{});
    return account(passwd, "postgres") orelse account(passwd, "nobody") orelse
        fail("PostgreSQL will not run as root: add a postgres user, or run as another user", .{});
}

/// The uid and gid of `name` in /etc/passwd's `name:password:uid:gid:...` lines.
fn account(passwd: []const u8, name: []const u8) ?Owner {
    var lines = std.mem.tokenizeScalar(u8, passwd, '\n');
    while (lines.next()) |line| {
        var fields = std.mem.splitScalar(u8, line, ':');
        if (!std.mem.eql(u8, fields.first(), name)) continue;
        _ = fields.next();
        const uid = std.fmt.parseInt(std.posix.uid_t, fields.next() orelse return null, 10) catch return null;
        const gid = std.fmt.parseInt(std.posix.gid_t, fields.next() orelse return null, 10) catch return null;
        return .{ .uid = uid, .gid = gid };
    }
    return null;
}

test account {
    const passwd = "root:x:0:0:root:/root:/bin/bash\npostgres:x:104:107:PostgreSQL:/var/lib/postgresql:/bin/bash\n";
    try std.testing.expectEqual(Owner{ .uid = 104, .gid = 107 }, account(passwd, "postgres").?);
    try std.testing.expectEqual(null, account(passwd, "nobody"));
}

/// Give `path` (a directory when `directory`) to `owner`.
pub fn own(repo: Repo, tmp: Repo.Scratch, path: []const u8, owner: Owner, directory: bool) void {
    const result = if (directory) result: {
        var dir = std.Io.Dir.cwd().openDir(repo.io, path, .{ .iterate = true }) catch |err| break :result err;
        defer dir.close(repo.io);
        break :result dir.setOwner(repo.io, owner.uid, owner.gid);
    } else result: {
        const file = std.Io.Dir.cwd().openFile(repo.io, path, .{}) catch |err| break :result err;
        defer file.close(repo.io);
        break :result file.setOwner(repo.io, owner.uid, owner.gid);
    };
    result catch |err| {
        tmp.remove(repo);
        fail("Cannot give {s} to the PostgreSQL user: {t}", .{ path, err });
    };
}

fn join(repo: Repo, a: []const u8, b: []const u8) []const u8 {
    return std.fs.path.join(repo.arena, &.{ a, b }) catch oom();
}
