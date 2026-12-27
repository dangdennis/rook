//! `rook dev`: rebuild the app when a watched file changes and restart it.
//! The running server keeps serving while a build runs and after one fails.
//! Each build runs in a child process, as `rocky rook build --dev` would.
const std = @import("std");
const Io = std.Io;
const Repo = @import("repo.zig");
const Project = @import("project.zig");
const fail = Repo.fail;
const oom = Repo.oom;

/// The files whose changes rebuild the app.
pub const extensions = [_][]const u8{ ".roc", ".sql", ".css", ".js", ".html", ".svg" };
/// Directories never watched: build outputs and caches.
pub const skipped = [_][]const u8{ ".rook", ".git", "build", ".build", ".cache", ".zig-cache", "zig-out" };

var stopping: std.atomic.Value(u8) = .init(0);

fn onSignal(signal: std.posix.SIG) callconv(.c) void {
    stopping.store(@intCast(@backingInt(signal)), .release);
}

pub fn run(repo: Repo, project: Project) noreturn {
    const handler: std.posix.Sigaction = .{ .handler = .{ .handler = onSignal }, .mask = std.posix.sigemptyset(), .flags = 0 };
    std.posix.sigaction(.INT, &handler, null);
    std.posix.sigaction(.TERM, &handler, null);

    var environ = repo.environ.clone(repo.arena) catch oom();
    _ = environ.swapRemove("ROOK_INSPECT");
    if (project.port) |port| if (environ.get(project.port_env) == null)
        environ.put(project.port_env, std.fmt.allocPrint(repo.arena, "{d}", .{port}) catch oom()) catch oom();

    var server: ?*Server = null;
    var previous: ?u64 = null;
    while (stopping.load(.acquire) == 0) {
        const current = fingerprint(repo, project);
        if (previous != current) {
            previous = current;
            say(repo, "Building {s}\n", .{project.entry});
            if (build(repo, project)) {
                if (server) |s| s.stop(repo);
                server = Server.start(repo, project, &environ);
                if (server) |s| say(repo, "Started {s} (pid {d})\n", .{ project.dev_target, s.pid });
            } else std.debug.print("Build failed. Waiting for edits.\n", .{});
        }
        if (server) |s| if (s.exited.load(.acquire)) {
            s.thread.join();
            std.debug.print("Server exited ({f}). Waiting for edits.\n", .{s.term});
            server = null;
        };
        repo.io.sleep(.fromMilliseconds(500), .awake) catch {};
    }
    if (server) |s| s.stop(repo);
    const signal = stopping.load(.acquire);
    std.process.exit(if (signal == @backingInt(std.posix.SIG.INT)) 130 else 0);
}

/// Build in a child `rocky rook build --dev`, so that any failure, of the compiler
/// or of resolving packages, leaves this loop and its server running.
fn build(repo: Repo, project: Project) bool {
    const program = std.process.executablePathAlloc(repo.io, repo.arena) catch |err| fail("Cannot find this program: {t}", .{err});
    var child = std.process.spawn(repo.io, .{
        .exe = .{ .explicit = .{ .dir = Io.Dir.cwd(), .path = program } },
        .argv = &.{ "rocky", "rook", "build", "--dev" },
        .cwd = .{ .path = project.root },
        .environ_map = repo.environ,
        .stdout = .ignore,
    }) catch |err| fail("Cannot run {s}: {t}", .{ program, err });
    const term = child.wait(repo.io) catch return false;
    return term == .exited and term.exited == 0;
}

fn say(repo: Repo, comptime format: []const u8, args: anytype) void {
    repo.out(std.fmt.allocPrint(repo.arena, format, args) catch oom());
}

const Server = struct {
    child: std.process.Child,
    pid: std.posix.pid_t,
    thread: std.Thread = undefined,
    exited: std.atomic.Value(bool) = .init(false),
    term: std.process.Child.Term = .{ .unknown = 0 },
    io: Io,

    fn start(repo: Repo, project: Project, environ: *const std.process.Environ.Map) ?*Server {
        const child = std.process.spawn(repo.io, .{
            .argv = &.{project.dev_target},
            .cwd = .{ .path = project.root },
            .environ_map = environ,
        }) catch |err| {
            std.debug.print("Cannot start {s}: {t}. Waiting for edits.\n", .{ project.dev_target, err });
            return null;
        };
        // Each server lives for one build; the arena keeps it until rook exits.
        const self = repo.arena.create(Server) catch oom();
        self.* = .{ .child = child, .pid = child.id.?, .io = repo.io };
        self.thread = std.Thread.spawn(.{}, wait, .{self}) catch |err| fail("Cannot start a thread: {t}", .{err});
        return self;
    }

    fn wait(self: *Server) void {
        self.term = self.child.wait(self.io) catch .{ .unknown = 0 };
        self.exited.store(true, .release);
    }

    /// SIGTERM, then SIGKILL after five seconds.
    fn stop(self: *Server, repo: Repo) void {
        if (!self.exited.load(.acquire)) {
            std.posix.kill(self.pid, .TERM) catch {};
            var waited: usize = 0;
            while (!self.exited.load(.acquire) and waited < 5000) : (waited += 10) repo.io.sleep(.fromMilliseconds(10), .awake) catch {};
            if (!self.exited.load(.acquire)) std.posix.kill(self.pid, .KILL) catch {};
        }
        self.thread.join();
    }
};

/// A hash of the path, size and modification time of every watched file.
pub fn fingerprint(repo: Repo, project: Project) u64 {
    var entries: std.ArrayList([]const u8) = .empty;
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const cwd = Io.Dir.cwd();
    for (project.watch) |folder| {
        const base = std.fs.path.resolve(arena, &.{ project.root, folder }) catch oom();
        const stat = cwd.statFile(repo.io, base, .{}) catch continue;
        if (stat.kind == .file) {
            if (watched(base)) entries.append(arena, describe(arena, base, stat)) catch oom();
            continue;
        }
        var dir = cwd.openDir(repo.io, base, .{ .iterate = true }) catch continue;
        defer dir.close(repo.io);
        var walker = dir.walkSelectively(arena) catch oom();
        defer walker.deinit();
        while (walker.next(repo.io) catch null) |entry| {
            if (entry.kind == .directory) {
                if (!isSkipped(entry.basename)) walker.enter(repo.io, entry) catch {};
                continue;
            }
            if (!watched(entry.basename)) continue;
            const file_stat = entry.dir.statFile(repo.io, entry.basename, .{}) catch continue;
            const full = std.fs.path.join(arena, &.{ base, entry.path }) catch oom();
            entries.append(arena, describe(arena, full, file_stat)) catch oom();
        }
    }
    std.mem.sort([]const u8, entries.items, {}, struct {
        fn f(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.f);
    var hasher = std.hash.Wyhash.init(0);
    for (entries.items) |entry| {
        hasher.update(entry);
        hasher.update("\x00");
    }
    return hasher.final();
}

fn describe(arena: std.mem.Allocator, name: []const u8, stat: Io.File.Stat) []const u8 {
    return std.fmt.allocPrint(arena, "{s}\x01{d}\x01{d}", .{ name, stat.mtime.nanoseconds, stat.size }) catch oom();
}

fn watched(name: []const u8) bool {
    for (extensions) |extension| if (std.mem.endsWith(u8, name, extension)) return true;
    return false;
}

fn isSkipped(name: []const u8) bool {
    for (skipped) |skip| if (std.mem.eql(u8, name, skip)) return true;
    return false;
}
