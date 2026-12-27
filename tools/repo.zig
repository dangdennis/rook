//! The repository the tools run in: its root, the pinned compiler, and the
//! environment the compiler runs with.
const std = @import("std");
const Io = std.Io;
const Dir = Io.Dir;
const Allocator = std.mem.Allocator;

const Repo = @This();

io: Io,
arena: Allocator,
/// Absolute path of the directory holding toolchain.json.
root: []const u8,
/// This process's environment, with XDG_CACHE_HOME pointing at the repository's
/// .cache so the compiler keeps its package cache there.
environ: *std.process.Environ.Map,

/// Find the repository from the current directory upwards, or else from this
/// program's own directory (zig-out/bin of a checkout).
pub fn find(init: std.process.Init) !Repo {
    const io = init.io;
    const arena = init.arena.allocator();
    const cwd = try Dir.cwd().realPathFileAlloc(io, ".", arena);
    const program = std.process.executableDirPathAlloc(io, arena) catch cwd;
    const dir = (try rootAbove(io, arena, cwd)) orelse (try rootAbove(io, arena, program)) orelse
        fail("Run this inside the Rook repository (no toolchain.json found).", .{});
    const environ = try arena.create(std.process.Environ.Map);
    environ.* = try init.environ_map.clone(arena);
    try environ.put("XDG_CACHE_HOME", try std.fs.path.join(arena, &.{ dir, ".cache" }));
    return .{ .io = io, .arena = arena, .root = dir, .environ = environ };
}

fn rootAbove(io: Io, arena: Allocator, start: []const u8) !?[]const u8 {
    var dir = start;
    while (true) {
        const marker = try std.fs.path.join(arena, &.{ dir, "toolchain.json" });
        if (Dir.accessAbsolute(io, marker, .{})) |_| return dir else |_| {}
        dir = std.fs.path.dirname(dir) orelse return null;
    }
}

/// `parts` joined below the repository root.
pub fn path(self: Repo, parts: []const []const u8) []const u8 {
    var all: std.ArrayList([]const u8) = .empty;
    all.append(self.arena, self.root) catch oom();
    all.appendSlice(self.arena, parts) catch oom();
    return std.fs.path.join(self.arena, all.items) catch oom();
}

/// `name` resolved against the current directory, made absolute and normalized.
pub fn absolute(self: Repo, name: []const u8) []const u8 {
    const cwd = Dir.cwd().realPathFileAlloc(self.io, ".", self.arena) catch |err| fail("Cannot read the current directory: {t}", .{err});
    return std.fs.path.resolve(self.arena, &.{ cwd, name }) catch oom();
}

/// The version in .roc-version, such as `nightly-2026-12-26-fe36e5c`.
pub fn rocVersion(self: Repo) []const u8 {
    const version = self.readFile(self.path(&.{".roc-version"}), 1024) orelse fail("Missing .roc-version", .{});
    return std.mem.trim(u8, version, " \n");
}

/// The pinned compiler, checked against .roc-version.
pub fn compiler(self: Repo) []const u8 {
    const roc = self.path(&.{ ".tools", "roc", "roc" });
    Dir.accessAbsolute(self.io, roc, .{}) catch fail("Project compiler missing. Run: zig build setup", .{});
    const expected = std.fmt.allocPrint(self.arena, "Roc compiler version {s}", .{self.rocVersion()}) catch oom();
    const result = std.process.run(self.arena, self.io, .{ .argv = &.{ roc, "version" } }) catch |err| fail("Cannot run {s}: {t}", .{ roc, err });
    if (!std.mem.eql(u8, std.mem.trim(u8, result.stdout, " \n"), expected))
        fail("Compiler mismatch: {s}. Run: zig build setup", .{std.mem.trim(u8, result.stdout, " \n")});
    return roc;
}

/// The whole file at the absolute `name`, or null when it cannot be read.
pub fn readFile(self: Repo, name: []const u8, limit: usize) ?[]u8 {
    return Dir.cwd().readFileAlloc(self.io, name, self.arena, .limited(limit)) catch null;
}

pub fn exists(self: Repo, name: []const u8) bool {
    return if (Dir.accessAbsolute(self.io, name, .{})) |_| true else |_| false;
}

/// The absolute path of a program on the repository environment's PATH, or null.
/// Running a bare name searches this process's own PATH instead.
pub fn which(self: Repo, name: []const u8) ?[]const u8 {
    if (std.mem.indexOfScalar(u8, name, '/') != null) return if (self.exists(name)) name else null;
    var dirs = std.mem.tokenizeScalar(u8, self.environ.get("PATH") orelse "", ':');
    while (dirs.next()) |dir| {
        const candidate = std.fs.path.join(self.arena, &.{ dir, name }) catch oom();
        if (self.exists(candidate)) return candidate;
    }
    return null;
}

/// `which`, failing when the program is missing.
pub fn onPath(self: Repo, name: []const u8) []const u8 {
    return self.which(name) orelse fail("Cannot find {s} on PATH", .{name});
}

/// Run `argv` to completion with the repository environment; fail unless it exits 0.
pub fn exec(self: Repo, argv: []const []const u8, cwd: ?[]const u8) void {
    self.execTo(argv, cwd, .inherit);
}

/// `exec`, with the child's standard output sent to `stdout`.
pub fn execTo(self: Repo, argv: []const []const u8, cwd: ?[]const u8, stdout: std.process.SpawnOptions.StdIo) void {
    const term = self.wait(argv, cwd, stdout);
    if (term != .exited or term.exited != 0) fail("{s} failed: {any}", .{ argv[0], term });
}

/// Run `argv` to completion like `execTo`; true when it exits 0.
pub fn succeeds(self: Repo, argv: []const []const u8, cwd: ?[]const u8, stdout: std.process.SpawnOptions.StdIo) bool {
    const term = self.wait(argv, cwd, stdout);
    return term == .exited and term.exited == 0;
}

fn wait(self: Repo, argv: []const []const u8, cwd: ?[]const u8, stdout: std.process.SpawnOptions.StdIo) std.process.Child.Term {
    var child = std.process.spawn(self.io, .{
        .argv = argv,
        .cwd = if (cwd) |dir| .{ .path = dir } else .inherit,
        .environ_map = self.environ,
        .stdout = stdout,
    }) catch |err| fail("Cannot run {s}: {t}", .{ argv[0], err });
    return child.wait(self.io) catch |err| fail("{s} failed: {t}", .{ argv[0], err });
}

/// A uniquely named directory under `parent` (absolute), removed with everything in it.
pub const Scratch = struct {
    path: []const u8,

    pub fn create(repo: Repo, parent: []const u8) Scratch {
        var random: [8]u8 = undefined;
        repo.io.random(&random);
        const name = std.fmt.allocPrint(repo.arena, ".scratch-{x}", .{&random}) catch oom();
        const full = std.fs.path.join(repo.arena, &.{ parent, name }) catch oom();
        Dir.cwd().createDirPath(repo.io, full) catch |err| fail("Cannot create {s}: {t}", .{ full, err });
        return .{ .path = full };
    }

    pub fn remove(self: Scratch, repo: Repo) void {
        Dir.cwd().deleteTree(repo.io, self.path) catch {};
    }
};

/// An exclusive lock on `name` (absolute), created if missing, held until `unlock`.
pub fn lock(self: Repo, name: []const u8) Io.File {
    if (std.fs.path.dirname(name)) |parent| Dir.cwd().createDirPath(self.io, parent) catch {};
    const file = Dir.cwd().createFile(self.io, name, .{ .truncate = false }) catch |err| fail("Cannot open {s}: {t}", .{ name, err });
    file.lock(self.io, .exclusive) catch |err| fail("Cannot lock {s}: {t}", .{ name, err });
    return file;
}

pub fn unlock(self: Repo, file: Io.File) void {
    file.close(self.io);
}

pub fn sha256File(self: Repo, name: []const u8) ?[32]u8 {
    const file = Dir.cwd().openFile(self.io, name, .{}) catch return null;
    defer file.close(self.io);
    var buffer: [64 * 1024]u8 = undefined;
    var reader = file.reader(self.io, &buffer);
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    var chunk: [64 * 1024]u8 = undefined;
    while (true) {
        const n = reader.interface.readSliceShort(&chunk) catch return null;
        if (n == 0) break;
        hasher.update(chunk[0..n]);
    }
    return hasher.finalResult();
}

/// Write `text` to standard output.
pub fn out(self: Repo, text: []const u8) void {
    std.Io.File.stdout().writeStreamingAll(self.io, text) catch {};
}

pub fn oom() noreturn {
    fail("Out of memory", .{});
}

pub fn fail(comptime format: []const u8, arguments: anytype) noreturn {
    std.process.fatal(format, arguments);
}
