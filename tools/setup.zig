//! Install the SHA-256-verified Roc compiler into .tools/
//! (macOS/Linux). Runs in the repository root and does nothing for what is
//! already installed, so every step that uses the compiler can depend on it.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Dir = Io.Dir;
const Allocator = std.mem.Allocator;

const Asset = struct { url: []const u8, sha256: []const u8 };
const Pin = struct {
    version: []const u8,
    assets: std.json.ArrayHashMap(Asset),
};

/// The key of this system's builds in toolchain.json.
const target: ?[]const u8 = switch (builtin.os.tag) {
    .macos => switch (builtin.cpu.arch) {
        .aarch64 => "macos_apple_silicon",
        .x86_64 => "macos_x86_64",
        else => null,
    },
    .linux => switch (builtin.cpu.arch) {
        .aarch64 => "linux_arm64",
        .x86_64 => "linux_x86_64",
        else => null,
    },
    else => null,
};

pub fn run(init: std.process.Init) !void {
    const io = init.io;
    const arena = init.arena.allocator();
    const system = target orelse fail("Setup supports macOS/Linux on arm64/x86_64.", .{});
    const root = Dir.cwd();

    const pin_text = try root.readFileAlloc(io, "toolchain.json", arena, .limited(1 << 20));
    const pin = try std.json.parseFromSliceLeaky(Pin, arena, pin_text, .{ .ignore_unknown_fields = true });
    const pinned_version = readTrimmed(arena, io, root, ".roc-version") orelse fail("Missing .roc-version", .{});
    if (!std.mem.eql(u8, pinned_version, pin.version))
        fail(".roc-version ({s}) does not match toolchain.json ({s})", .{ pinned_version, pin.version });

    try root.createDirPath(io, ".tools");
    const tools = try root.openDir(io, ".tools", .{});
    defer tools.close(io);
    const expected = try std.fmt.allocPrint(arena, "Roc compiler version {s}", .{pin.version});

    // The compiler.
    if (try versionMatches(arena, io, tools, "roc/roc", expected)) {
        print("Already installed: {s}\n", .{pin.version});
    } else {
        const asset = pin.assets.map.get(system) orelse fail("No pinned compiler for {s}", .{system});
        var scratch = try Scratch.create(io, tools);
        defer scratch.remove(io);
        try download(arena, io, scratch.dir, asset, "roc.tar.gz", "Compiler");
        try scratch.dir.createDir(io, "unpacked", .default_dir);
        try exec(io, scratch.dir, &.{ "tar", "-xzf", "roc.tar.gz", "-C", "unpacked", "--strip-components=1" });
        if (!try versionMatches(arena, io, scratch.dir, "unpacked/roc", expected))
            fail("Downloaded compiler does not match the pin.", .{});
        try tools.deleteTree(io, "roc");
        try scratch.dir.rename("unpacked", tools, "roc", io);
        print("Installed {s} in .tools/roc\n", .{pin.version});
    }
}

/// A uniquely named directory under `parent`, removed with everything in it.
const Scratch = struct {
    parent: Dir,
    name: [25]u8, // ".scratch-" and 16 hex digits
    dir: Dir,

    fn create(io: Io, parent: Dir) !Scratch {
        var random: [8]u8 = undefined;
        io.random(&random);
        var self: Scratch = .{ .parent = parent, .name = undefined, .dir = undefined };
        _ = try std.fmt.bufPrint(&self.name, ".scratch-{x}", .{&random});
        try parent.createDir(io, &self.name, .default_dir);
        self.dir = try parent.openDir(io, &self.name, .{});
        return self;
    }

    fn remove(self: *Scratch, io: Io) void {
        self.dir.close(io);
        self.parent.deleteTree(io, &self.name) catch {};
    }
};

fn download(gpa: Allocator, io: Io, dir: Dir, asset: Asset, name: []const u8, label: []const u8) !void {
    try exec(io, dir, &.{ "curl", "--fail", "--location", "--retry", "3", asset.url, "--output", name });
    if (!try hashMatches(gpa, io, dir, name, asset.sha256))
        fail("{s} download failed SHA-256 verification.", .{label});
}

fn hashMatches(gpa: Allocator, io: Io, dir: Dir, path: []const u8, expected: []const u8) !bool {
    const bytes = dir.readFileAlloc(io, path, gpa, .limited(1 << 30)) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    defer gpa.free(bytes);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return std.mem.eql(u8, &std.fmt.bytesToHex(digest, .lower), expected);
}

fn versionMatches(gpa: Allocator, io: Io, dir: Dir, path: []const u8, expected: []const u8) !bool {
    dir.access(io, path, .{}) catch return false;
    const result = try std.process.run(gpa, io, .{ .argv = &.{ path, "version" }, .cwd = .{ .dir = dir } });
    return result.term == .exited and result.term.exited == 0 and
        std.mem.eql(u8, std.mem.trim(u8, result.stdout, " \n"), expected);
}

fn readTrimmed(gpa: Allocator, io: Io, dir: Dir, path: []const u8) ?[]const u8 {
    const text = dir.readFileAlloc(io, path, gpa, .limited(1024)) catch return null;
    return std.mem.trim(u8, text, " \n");
}

fn exec(io: Io, dir: Dir, argv: []const []const u8) !void {
    var child = try std.process.spawn(io, .{ .argv = argv, .cwd = .{ .dir = dir } });
    const term = try child.wait(io);
    if (term != .exited or term.exited != 0) fail("{s} failed: {any}", .{ argv[0], term });
}

fn print(comptime format: []const u8, arguments: anytype) void {
    std.debug.print(format, arguments);
}

fn fail(comptime format: []const u8, arguments: anytype) noreturn {
    std.process.fatal(format, arguments);
}
