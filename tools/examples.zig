//! `rook docs check`: compile, test or serve the marked Roc examples of the
//! manual and of the Rook libraries' `##` API comments.
//!
//! A fence opens with ```roc MODE: `check` and `test` add the example to the
//! starter app and run the compiler, `http` runs it as an HTTP test of the app
//! built so far, and `compile_fail DIAGNOSTIC` expects the compiler to refuse
//! it with that text. A `check` example that defines `program =` replaces the
//! starter for the examples after it in the same file.
const std = @import("std");
const Repo = @import("repo.zig");
const roc = @import("roc.zig");
const fail = Repo.fail;
const oom = Repo.oom;

pub const Mode = enum { check, @"test", http, compile_fail };

pub const Example = struct {
    /// The fence's line, from 1.
    line: usize,
    mode: Mode,
    /// What a compile_fail example's error must contain.
    diagnostic: []const u8,
    code: []const u8,
};

pub const Problem = error{Refused} || std.mem.Allocator.Error;

/// The marked examples of a Markdown or Roc file. In Roc, only `##` comments count.
pub fn find(arena: std.mem.Allocator, message: *[]const u8, name: []const u8, text: []const u8) Problem![]const Example {
    var lines: std.ArrayList([]const u8) = .empty;
    var split = std.mem.splitScalar(u8, text, '\n');
    while (split.next()) |raw| {
        if (!std.mem.endsWith(u8, name, ".roc")) {
            try lines.append(arena, raw);
            continue;
        }
        const trimmed = std.mem.trimStart(u8, raw, " \t");
        if (!std.mem.startsWith(u8, trimmed, "##")) {
            try lines.append(arena, "");
            continue;
        }
        const body = trimmed[2..];
        try lines.append(arena, if (std.mem.startsWith(u8, body, " ")) body[1..] else body);
    }
    var found: std.ArrayList(Example) = .empty;
    for (lines.items, 0..) |line, start| {
        if (!std.mem.startsWith(u8, line, "```roc ")) continue;
        const marker = std.mem.trim(u8, line["```roc ".len..], " \t\r");
        const space = std.mem.indexOfScalar(u8, marker, ' ');
        const mode_name = if (space) |at| marker[0..at] else marker;
        const diagnostic = if (space) |at| std.mem.trim(u8, marker[at + 1 ..], " \t") else "";
        const mode = std.meta.stringToEnum(Mode, mode_name) orelse
            return refuse(arena, message, "{s}:{d} unknown example mode {s}", .{ name, start + 1, mode_name });
        if (mode == .compile_fail and diagnostic.len == 0)
            return refuse(arena, message, "{s}:{d} expected diagnostic required", .{ name, start + 1 });
        const end = for (lines.items[start + 1 ..], start + 1..) |candidate, at| {
            if (std.mem.eql(u8, std.mem.trimEnd(u8, candidate, "\r"), "```")) break at;
        } else return refuse(arena, message, "{s}:{d} unterminated example", .{ name, start + 1 });
        var code: std.ArrayList(u8) = .empty;
        for (lines.items[start + 1 .. end]) |body| {
            try code.appendSlice(arena, body);
            try code.append(arena, '\n');
        }
        try found.append(arena, .{ .line = start + 1, .mode = mode, .diagnostic = diagnostic, .code = code.items });
    }
    return found.items;
}

fn refuse(arena: std.mem.Allocator, message: *[]const u8, comptime format: []const u8, args: anytype) Problem {
    message.* = try std.fmt.allocPrint(arena, format, args);
    return error.Refused;
}

/// Check every example under `paths` (files or directories), by default the
/// manual's pages and the Rook libraries.
pub fn check(repo: Repo, given: []const []const u8) void {
    const template = repo.readFile(repo.path(&.{ "tools", "templates", "simple.roc" }), 1 << 20) orelse fail("Cannot read the starter template", .{});
    var paths: std.ArrayList([]const u8) = .empty;
    if (given.len == 0) {
        paths.append(repo.arena, repo.path(&.{ "docs", "pages" })) catch oom();
        const libraries = repo.path(&.{"libraries"});
        var dir = std.Io.Dir.cwd().openDir(repo.io, libraries, .{ .iterate = true }) catch |err| fail("Cannot read {s}: {t}", .{ libraries, err });
        defer dir.close(repo.io);
        var names: std.ArrayList([]const u8) = .empty;
        var entries = dir.iterate();
        while (entries.next(repo.io) catch null) |entry| if (entry.kind == .directory and std.mem.startsWith(u8, entry.name, "rook"))
            names.append(repo.arena, repo.arena.dupe(u8, entry.name) catch oom()) catch oom();
        std.mem.sort([]const u8, names.items, {}, lessThan);
        for (names.items) |name| paths.append(repo.arena, repo.path(&.{ "libraries", name })) catch oom();
    } else for (given) |path| paths.append(repo.arena, repo.absolute(path)) catch oom();

    var count: usize = 0;
    for (paths.items) |path| for (files(repo, path)) |file| {
        const text = repo.readFile(file, 16 << 20) orelse fail("Cannot read {s}", .{file});
        var message: []const u8 = "";
        const found = find(repo.arena, &message, file, text) catch |err| switch (err) {
            error.Refused => fail("{s}", .{message}),
            error.OutOfMemory => oom(),
        };
        var app: []const u8 = template;
        for (found) |example| {
            repo.out(std.fmt.allocPrint(repo.arena, "{s}:{d} ({t})\n", .{ file, example.line, example.mode }) catch oom());
            const scratch = Repo.Scratch.create(repo, std.fs.path.join(repo.arena, &.{ repo.root, "tests" }) catch oom());
            const passed = run(repo, scratch.path, template, &app, example);
            scratch.remove(repo);
            if (passed) |problem| fail("{s}:{d} ({t}): {s}", .{ file, example.line, example.mode, problem });
            count += 1;
        }
    };
    if (count == 0) fail("No marked Roc examples found", .{});
    repo.out(std.fmt.allocPrint(repo.arena, "Verified {d} examples\n", .{count}) catch oom());
}

/// Null when the example passes; otherwise why it failed.
fn run(repo: Repo, dir: []const u8, template: []const u8, app: *[]const u8, example: Example) ?[]const u8 {
    const a = repo.arena;
    const source = switch (example.mode) {
        .check => if (std.mem.indexOf(u8, example.code, "program =") != null) whole: {
            const before = template[0 .. std.mem.indexOf(u8, template, "hello =") orelse template.len];
            app.* = std.mem.concat(a, u8, &.{ before, example.code }) catch oom();
            break :whole app.*;
        } else std.mem.concat(a, u8, &.{ template, "\n", example.code }) catch oom(),
        .@"test", .compile_fail => std.mem.concat(a, u8, &.{ template, "\n", example.code }) catch oom(),
        .http => http: {
            const imports = std.mem.replaceOwned(u8, a, app.*, "import host.Starter", "import rook.App\nimport rook.Testing") catch oom();
            const head = imports[0 .. std.mem.indexOf(u8, imports, "program =") orelse imports.len];
            break :http std.mem.concat(a, u8, &.{ head, "\nprogram = Serve.test_program({\n    web: || App.bind(routes),\n    init!,\n    tests: [Testing.test(\"manual\", |_client| {\n", example.code, "\n    })],\n})\n" }) catch oom();
        },
    };
    const main = std.fs.path.join(a, &.{ dir, "main.roc" }) catch oom();
    std.Io.Dir.cwd().writeFile(repo.io, .{ .sub_path = main, .data = source }) catch |err| fail("Cannot write {s}: {t}", .{ main, err });
    switch (example.mode) {
        .http => {
            const binary = std.fs.path.join(a, &.{ dir, "test" }) catch oom();
            roc.tryBuild(repo, main, binary, &.{"--opt=speed"}) catch return "The example does not build";
            const result = std.process.run(a, repo.io, .{
                .argv = &.{binary},
                .cwd = .{ .path = repo.root },
                .environ_map = repo.environ,
                .timeout = .{ .duration = .{ .raw = .fromSeconds(30), .clock = .awake } },
            }) catch |err| return std.fmt.allocPrint(a, "Cannot run the test: {t}", .{err}) catch oom();
            if (result.term != .exited or result.term.exited != 0)
                return std.fmt.allocPrint(a, "The HTTP test failed:\n{s}{s}", .{ result.stdout, result.stderr }) catch oom();
        },
        .compile_fail => {
            const result = std.process.run(a, repo.io, .{
                .argv = roc.commandLine(repo, "check", main, &.{}),
                .cwd = .{ .path = repo.root },
                .environ_map = repo.environ,
            }) catch |err| return std.fmt.allocPrint(a, "Cannot run the compiler: {t}", .{err}) catch oom();
            const output = std.mem.concat(a, u8, &.{ result.stdout, result.stderr }) catch oom();
            const refused = result.term == .exited and result.term.exited == 1;
            if (!refused or std.mem.indexOf(u8, collapse(a, output), example.diagnostic) == null)
                return std.fmt.allocPrint(a, "Expected compiler rejection containing \"{s}\"\n{s}", .{ example.diagnostic, output }) catch oom();
        },
        .check, .@"test" => {
            if (example.mode == .@"test" and !hasExpect(example.code)) return "The example needs an expect";
            const command = if (example.mode == .check) "check" else "test";
            if (!repo.succeeds(roc.commandLine(repo, command, main, if (example.mode == .check) &.{} else &.{"--no-cache"}), repo.root, .inherit)) return "The compiler refused the example";
        },
    }
    return null;
}

/// `text` with every run of whitespace turned into one space.
fn collapse(arena: std.mem.Allocator, text: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var words = std.mem.tokenizeAny(u8, text, " \t\r\n");
    while (words.next()) |word| {
        if (out.items.len > 0) out.append(arena, ' ') catch oom();
        out.appendSlice(arena, word) catch oom();
    }
    return out.items;
}

fn hasExpect(code: []const u8) bool {
    var lines = std.mem.splitScalar(u8, code, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "expect")) continue;
        if (line.len == "expect".len or std.ascii.isWhitespace(line["expect".len])) return true;
    }
    return false;
}

/// The .md and .roc files at `path`, sorted.
fn files(repo: Repo, path: []const u8) []const []const u8 {
    const cwd = std.Io.Dir.cwd();
    const stat = cwd.statFile(repo.io, path, .{}) catch |err| fail("Cannot read {s}: {t}", .{ path, err });
    if (stat.kind != .directory) return repo.arena.dupe([]const u8, &.{path}) catch oom();
    var found: std.ArrayList([]const u8) = .empty;
    var dir = cwd.openDir(repo.io, path, .{ .iterate = true }) catch |err| fail("Cannot read {s}: {t}", .{ path, err });
    defer dir.close(repo.io);
    var walker = dir.walk(repo.arena) catch oom();
    defer walker.deinit();
    while (walker.next(repo.io) catch |err| fail("Cannot read {s}: {t}", .{ path, err })) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.basename, ".md") and !std.mem.endsWith(u8, entry.basename, ".roc")) continue;
        found.append(repo.arena, std.fs.path.join(repo.arena, &.{ path, entry.path }) catch oom()) catch oom();
    }
    std.mem.sort([]const u8, found.items, {}, lessThan);
    return found.items;
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

test "examples in Markdown and in Roc doc comments" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var message: []const u8 = "";
    const roc_doc = try find(arena.allocator(), &message, "Example.roc", "    ## ```roc test\n    ## expect True\n    ## ```\n");
    try std.testing.expectEqual(1, roc_doc.len);
    try std.testing.expectEqual(Mode.@"test", roc_doc[0].mode);
    try std.testing.expectEqualStrings("expect True\n", roc_doc[0].code);
    const markdown = try find(arena.allocator(), &message, "page.md", "Text\n```roc compile_fail TYPE MISMATCH\nx = 1\n```\n```roc\nfragment\n```\n");
    try std.testing.expectEqual(1, markdown.len);
    try std.testing.expectEqualStrings("TYPE MISMATCH", markdown[0].diagnostic);
    try std.testing.expectEqual(2, markdown[0].line);
}

test "refused examples" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "## ```roc compile_fail\n## bad = ???\n## ```\n", "## ```roc run\n## ```\n", "## ```roc check\n## x = 1\n" }) |text| {
        var message: []const u8 = "";
        try std.testing.expectError(error.Refused, find(arena.allocator(), &message, "Example.roc", text));
    }
    try std.testing.expect(hasExpect("x = 1\nexpect x == 1\n"));
    try std.testing.expect(!hasExpect("    expect x\nexpected = 1\n"));
}
