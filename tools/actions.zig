//! Native operations for the Roc CLI in tools/cli.
const std = @import("std");
const Repo = @import("repo.zig");
const roc = @import("roc.zig");
const Project = @import("project.zig");
const resource = @import("resource.zig");
const routes = @import("routes.zig");
const bench = @import("bench.zig");
const dbos = @import("dbos.zig");
const dev = @import("dev.zig");
const examples = @import("examples.zig");
const sql = @import("sql.zig");
const fail = Repo.fail;
const oom = Repo.oom;

/// Operations called by tools/cli. Each has a fixed argument shape. Public
/// flags, defaults and policy decisions belong to the Roc command parser.
pub fn run(repo: Repo, op: []const u8, args: []const []const u8) void {
    if (args.len == 0) {
        if (is(op, "root")) return repo.out(repo.root);
        if (is(op, "app-check")) roc.run(repo, "check", app(repo).entry, &.{"--no-cache"});
        if (is(op, "app-test")) roc.run(repo, "test", app(repo).entry, &.{"--no-cache"});
        if (is(op, "app-build")) return buildApp(repo, false);
        if (is(op, "app-build-dev")) return buildApp(repo, true);
        if (is(op, "app-serve")) dev.run(repo, app(repo));
        if (is(op, "app-doctor")) return doctor(repo, app(repo), false);
        if (is(op, "app-production")) return doctor(repo, app(repo), true);
        if (is(op, "app-routes")) return catalog(repo, app(repo), .table);
        if (is(op, "app-public")) return catalog(repo, app(repo), .public);
        if (is(op, "app-openapi")) return catalog(repo, app(repo), .openapi);
        if (is(op, "manual")) return docs(repo);
        if (is(op, "bench-build")) return bench.builds(repo);
        if (is(op, "dbos-worker")) return dbos.worker(repo, false);
        if (is(op, "dbos-test")) return dbos.worker(repo, true);
    }
    if (args.len == 1) {
        if (is(op, "app-migrate")) return migrate(repo, repo.absolute(args[0]));
        if (is(op, "catalog")) return openapiStdin(repo, args[0]);
        if (is(op, "bench-chapters")) return bench.chapters(repo, args[0]);
        if (is(op, "dbos-codegen")) return dbos.codegen(repo, args[0], false);
        if (is(op, "dbos-check")) return dbos.codegen(repo, args[0], true);
    }
    if (args.len == 2) {
        if (is(op, "export")) return exportManual(repo, args[0], args[1]);
        if (is(op, "bench")) return bench.loopback(repo, args[0], args[1], false);
        if (is(op, "bench-pg")) return bench.loopback(repo, args[0], args[1], true);
    }
    if (is(op, "examples")) return examples.check(repo, args);
    if (is(op, "sql-schema")) return checkSql(repo, null, args);
    if (is(op, "sql-file") and args.len >= 1) return checkSql(repo, repo.absolute(args[0]), args[1..]);
    if (is(op, "feature") and (args.len == 4 or args.len == 5)) return generate(repo, .{
        .singular = args[0],
        .layout = std.meta.stringToEnum(resource.Options.Layout, args[1]) orelse invalid(),
        .access = std.meta.stringToEnum(resource.Options.Access, args[2]) orelse invalid(),
        .api = if (is(args[3], "json")) true else if (is(args[3], "html")) false else invalid(),
        .plural = if (args.len == 5) args[4] else null,
    });
    invalid();
}

fn invalid() noreturn {
    fail("Invalid operation. Install rook and rocky from the same release.", .{});
}

fn buildApp(repo: Repo, dev_build: bool) void {
    const project = app(repo);
    if (dev_build) project.buildForDevelopment(repo) else project.build(repo);
    repo.out(std.fmt.allocPrint(repo.arena, "{s}\n", .{if (dev_build) project.dev_target else project.target}) catch oom());
}

fn migrate(repo: Repo, database: []const u8) void {
    _ = app(repo).inspect(repo, .migrate, &.{.{ "ROOK_SQL_PATH", database }});
    repo.out(std.fmt.allocPrint(repo.arena, "Applied migration plan to {s}\n", .{database}) catch oom());
}

fn is(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// The app in the current directory.
fn app(repo: Repo) Project {
    return Project.load(repo, repo.absolute("."));
}

fn generate(repo: Repo, options: resource.Options) void {
    // The generator edits main.roc, so it must be the entry the app builds.
    const root = repo.absolute(".");
    const starter = std.fs.path.join(repo.arena, &.{ root, "main.roc" }) catch oom();
    if (repo.exists(starter) and !is(Project.load(repo, root).entry, starter))
        fail("Use generate in a Rook starter app: rook.toml sets [app].entry to something other than main.roc", .{});
    var context: resource.Context = .{ .arena = repo.arena };
    resource.generate(repo, &context, root, options) catch |err| switch (err) {
        error.Refused => fail("{s}", .{context.message}),
        error.OutOfMemory => oom(),
    };
}

fn doctor(repo: Repo, app_project: Project, production: bool) void {
    repo.exec(&.{ repo.compiler(), "version" }, null);
    if (production) {
        _ = app_project.inspect(repo, .doctor, &.{});
        repo.out("Application settings validated\n");
    } else roc.run(repo, "check", app_project.entry, &.{});
}

const View = enum { table, public, openapi };

fn catalog(repo: Repo, app_project: Project, view: View) void {
    const text = app_project.inspect(repo, .routes, &.{});
    var c: routes.Context = .{ .arena = repo.arena };
    const output = switch (view) {
        .table, .public => routes.table(&c, text, view == .public),
        .openapi => routes.openapi(&c, std.fs.path.basename(app_project.root), text),
    } catch |err| switch (err) {
        error.Refused => fail("{s}", .{c.message}),
        error.OutOfMemory => oom(),
    };
    repo.out(output);
}

fn openapiStdin(repo: Repo, title: []const u8) void {
    var buffer: [64 * 1024]u8 = undefined;
    var reader = std.Io.File.stdin().readerStreaming(repo.io, &buffer);
    const text = reader.interface.allocRemaining(repo.arena, .unlimited) catch |err| fail("Cannot read stdin: {t}", .{err});
    var c: routes.Context = .{ .arena = repo.arena };
    const output = routes.openapi(&c, title, text) catch |err| switch (err) {
        error.Refused => fail("{s}", .{c.message}),
        error.OutOfMemory => oom(),
    };
    repo.out(output);
}

/// An existing database and explicit paths need no project or migrations.
fn checkSql(repo: Repo, existing: ?[]const u8, paths: []const []const u8) void {
    const project = if (existing == null or paths.len == 0) app(repo) else null;
    var files: std.ArrayList([]const u8) = .empty;
    if (paths.len == 0) {
        sqlFiles(repo, project.?.queries, &files);
    } else for (paths) |path| sqlFiles(repo, repo.absolute(path), &files);
    if (files.items.len == 0) fail("No .sql files found", .{});
    std.mem.sort([]const u8, files.items, {}, lessThan);
    var unique: std.ArrayList([]const u8) = .empty;
    for (files.items) |file| if (unique.items.len == 0 or !is(unique.items[unique.items.len - 1], file)) unique.append(repo.arena, file) catch oom();

    var scratch: ?Repo.Scratch = null;
    const database = existing orelse disposable: {
        scratch = Repo.Scratch.create(repo, project.?.root);
        const path = std.fs.path.join(repo.arena, &.{ scratch.?.path, "schema.sqlite" }) catch oom();
        _ = project.?.inspect(repo, .migrate, &.{.{ "ROOK_SQL_PATH", path }});
        break :disposable path;
    };
    const problems = prepareAll(repo, database, unique.items);
    if (scratch) |s| s.remove(repo);
    if (problems.len > 0) fail("{s}", .{problems});
}

/// The problems of `files` against `database`, one line each; empty when all prepare.
fn prepareAll(repo: Repo, database: []const u8, files: []const []const u8) []const u8 {
    const path = repo.arena.dupeSentinel(u8, database, 0) catch oom();
    if (!repo.exists(database)) return std.fmt.allocPrint(repo.arena, "No database at {s}", .{database}) catch oom();
    const schema = sql.Schema.open(path) catch return std.fmt.allocPrint(repo.arena, "Cannot open {s} read-only", .{database}) catch oom();
    defer schema.close();
    var problems: std.ArrayList(u8) = .empty;
    for (files) |file| {
        const text = repo.readFile(file, 16 << 20) orelse fail("Cannot read {s}", .{file});
        if (schema.problem(repo.arena, text) catch oom()) |problem| {
            if (problems.items.len > 0) problems.append(repo.arena, '\n') catch oom();
            problems.print(repo.arena, "{s}: {s}", .{ file, problem }) catch oom();
        } else repo.out(std.fmt.allocPrint(repo.arena, "OK {s}\n", .{file}) catch oom());
    }
    return problems.items;
}

/// `path` if it is a file, or every .sql file below it.
fn sqlFiles(repo: Repo, path: []const u8, files: *std.ArrayList([]const u8)) void {
    const cwd = std.Io.Dir.cwd();
    const stat = cwd.statFile(repo.io, path, .{}) catch |err| fail("Cannot read {s}: {t}", .{ path, err });
    if (stat.kind != .directory) {
        files.append(repo.arena, path) catch oom();
        return;
    }
    var dir = cwd.openDir(repo.io, path, .{ .iterate = true }) catch |err| fail("Cannot read {s}: {t}", .{ path, err });
    defer dir.close(repo.io);
    var walker = dir.walk(repo.arena) catch oom();
    defer walker.deinit();
    while (walker.next(repo.io) catch |err| fail("Cannot read {s}: {t}", .{ path, err })) |entry| {
        if (entry.kind == .file and std.mem.endsWith(u8, entry.basename, ".sql"))
            files.append(repo.arena, std.fs.path.join(repo.arena, &.{ path, entry.path }) catch oom()) catch oom();
    }
}

fn docs(repo: Repo) void {
    roc.build(repo, repo.path(&.{ "docs", "main.roc" }), repo.path(&.{ ".build", "manual" }), &.{"--opt=speed"});
    roc.build(repo, repo.path(&.{ "tests", "main.roc" }), repo.path(&.{ ".build", "rook-tests" }), &.{"--opt=speed"});
    return exportManual(repo, repo.path(&.{ ".build", "rook-tests" }), repo.path(&.{ ".build", "manual" }));
}

fn exportManual(repo: Repo, harness_path: []const u8, manual_path: []const u8) void {
    const harness = repo.absolute(harness_path);
    const manual = repo.absolute(manual_path);
    const root = repo.root;
    const scratch = Repo.Scratch.create(repo, root);
    defer scratch.remove(repo);
    const result = std.process.run(repo.arena, repo.io, .{
        .argv = &.{ harness, "manual", manual, scratch.path },
        .cwd = .{ .path = root },
        .environ_map = repo.environ,
    }) catch |err| {
        scratch.remove(repo);
        fail("Cannot run {s}: {t}", .{ harness, err });
    };
    // `fail` exits without running deferred code, so clean up first.
    if (result.term != .exited or result.term.exited != 0) {
        scratch.remove(repo);
        fail("The manual check failed:\n{s}{s}", .{ result.stdout, result.stderr });
    }
    const last = lastLine(result.stdout);
    const pages = between(last, "Checked ", " manual pages.") orelse fail("Unexpected harness output: {s}", .{last});

    const dest = std.fs.path.join(repo.arena, &.{ root, "dist" }) catch oom();
    const cwd = std.Io.Dir.cwd();
    var dir = cwd.openDir(repo.io, scratch.path, .{ .iterate = true }) catch |err| fail("Cannot read {s}: {t}", .{ scratch.path, err });
    defer dir.close(repo.io);
    var walker = dir.walk(repo.arena) catch oom();
    defer walker.deinit();
    var files: std.ArrayList([]const u8) = .empty;
    while (walker.next(repo.io) catch |err| fail("Cannot read {s}: {t}", .{ scratch.path, err })) |entry| {
        if (entry.kind == .file) files.append(repo.arena, repo.arena.dupe(u8, entry.path) catch oom()) catch oom();
    }
    std.mem.sort([]const u8, files.items, {}, lessThan);
    for (files.items) |file| {
        const out = std.fs.path.join(repo.arena, &.{ dest, file }) catch oom();
        cwd.createDirPath(repo.io, std.fs.path.dirname(out).?) catch |err| fail("Cannot create {s}: {t}", .{ out, err });
        const from = std.fs.path.join(repo.arena, &.{ scratch.path, file }) catch oom();
        std.Io.Dir.renameAbsolute(from, out, repo.io) catch |err| fail("Cannot move {s}: {t}", .{ out, err });
    }
    const guide = std.fs.path.join(repo.arena, &.{ dest, "guide" }) catch oom();
    if (cwd.openDir(repo.io, guide, .{ .iterate = true })) |pages_dir| {
        defer pages_dir.close(repo.io);
        var stale: std.ArrayList([]const u8) = .empty;
        var entries = pages_dir.iterate();
        while (entries.next(repo.io) catch null) |entry| {
            if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".html")) continue;
            const stem = entry.name[0 .. entry.name.len - ".html".len];
            const source = std.fs.path.join(repo.arena, &.{ root, "docs", "pages", std.fmt.allocPrint(repo.arena, "{s}.md", .{stem}) catch oom() }) catch oom();
            if (!repo.exists(source)) stale.append(repo.arena, repo.arena.dupe(u8, entry.name) catch oom()) catch oom();
        }
        for (stale.items) |name| pages_dir.deleteFile(repo.io, name) catch {};
    } else |_| {}
    repo.out(std.fmt.allocPrint(repo.arena, "Exported and link-checked {s} pages to dist/\n", .{pages}) catch oom());
}

fn lastLine(text: []const u8) []const u8 {
    const trimmed = std.mem.trimEnd(u8, text, "\n");
    const start = if (std.mem.lastIndexOfScalar(u8, trimmed, '\n')) |at| at + 1 else 0;
    return trimmed[start..];
}

fn between(text: []const u8, prefix: []const u8, suffix: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, text, prefix) or !std.mem.endsWith(u8, text, suffix) or text.len < prefix.len + suffix.len) return null;
    return text[prefix.len .. text.len - suffix.len];
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

test {
    _ = resource;
    _ = routes;
    _ = bench;
    _ = dbos;
    _ = examples;
    _ = sql;
    _ = dev;
    _ = Project;
    _ = @import("toml.zig");
    _ = @import("regex.zig");
    _ = @import("http.zig");
}
