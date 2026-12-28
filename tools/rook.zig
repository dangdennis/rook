//! `rook`: the Rook command line, also reachable as `rocky rook`. App
//! commands work on the app in the current directory, or in DIR with -C; the
//! repository commands build, benchmark and generate parts of Rook itself.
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
const Regex = @import("regex.zig").Regex;
const fail = Repo.fail;
const oom = Repo.oom;

const overview =
    \\usage: rook [-C DIR] COMMAND
    \\
    \\Start an app
    \\  setup                  Install the pinned Roc compiler and packages
    \\  new NAME               Create a starter app
    \\  dev                    Serve the app and reload on edits
    \\  generate Singular      Add a database-backed feature
    \\
    \\Check and build
    \\  check | test | build | doctor
    \\  routes | openapi | migrate | sql check | docs
    \\
    \\Use rook help generate for feature options or rook help all for every command.
    \\
;

const generate_help =
    \\usage: rook generate Singular [OPTIONS]
    \\
    \\  rook generate Order        Add an order form with writes disabled
    \\  rook generate Note --json  Also expose JSON endpoints
    \\
    \\  --plural NAME              Override the plural module name
    \\  --layout feature|context   Keep one module (default) or split out the store
    \\  --scope owner              Authenticate and scope data to its owner
    \\  --write-access policy      Leave writes disabled until you edit the policy (default)
    \\  --write-access public      Allow anyone to write. Incompatible with --scope owner
    \\  --write-access owner       Allow owners to write. Requires --scope owner
    \\
;

const usage =
    \\usage: rook [-C DIR] COMMAND
    \\
    \\  setup                       Install the pinned Roc compiler and packages
    \\
    \\App commands, for the app in DIR (default: the current directory):
    \\  new NAME                    Create NAME here from the starter (apps/NAME in a Rook checkout)
    \\  generate Singular [--json] [--plural P] [--write-access public|policy|owner]
    \\           [--layout feature|context] [--scope owner]
    \\                              Add a database-backed feature to the app
    \\  check | test                Run the compiler's checks or the app's expectations
    \\  build [--dev]               Build the app and print where it went; --dev compiles in
    \\                              seconds, into a slower program
    \\  dev                         Serve the app, rebuilding and restarting on edits
    \\  doctor [--production]       Check the compiler and the app, or its production settings
    \\  routes [--public]           Print the app's routes
    \\  openapi                     Print the app's OpenAPI document
    \\  migrate --database FILE     Apply the app's migrations to FILE
    \\  sql check [--database FILE] [PATH...]
    \\                              Prepare the app's SQL files against its schema
    \\  docs [build|check] [PATH...]
    \\                              Export the manual, or check the marked Roc examples
    \\
    \\For any Roc file, with no rook.toml:
    \\  build SOURCE OUTPUT [OPTIONS...]
    \\                              Build SOURCE unless nothing it reads has changed
    \\  roc COMMAND SOURCE [OPTIONS...]
    \\                              Run the pinned compiler with the pinned packages
    \\
    \\Repository commands:
    \\  openapi --stdin TITLE       Print the OpenAPI document of a catalog on stdin
    \\  export HARNESS MANUAL       Export the manual with the built harness and server
    \\  bench MANUAL COUNTER [--postgres] | bench-build | bench-chapters BINARY
    \\  dbos-codegen MANIFEST [--check] | dbos-worker [--test]
    \\
;

/// `args` follow `rook [-C DIR]`; the caller has entered DIR.
/// `invoked` is what the user typed for `rook`, often a path such as vendor/rook/bin/rook.
pub fn run(repo: Repo, invoked: []const u8, args: []const []const u8) !void {
    if (args.len == 0) return repo.out(overview);
    const command = args[0];
    const rest = args[1..];

    if (rest.len == 0 and (is(command, "help") or helpFlag(command))) return repo.out(overview);
    if (is(command, "help") and rest.len == 1) {
        if (is(rest[0], "all")) return repo.out(usage);
        if (is(rest[0], "generate")) return repo.out(generate_help);
    }
    if (is(command, "generate") and (rest.len == 0 or (rest.len == 1 and helpFlag(rest[0]))))
        return repo.out(generate_help);

    // Repository commands.
    if (is(command, "openapi") and rest.len == 2 and is(rest[0], "--stdin")) return openapiStdin(repo, rest[1]);
    if (is(command, "export") and rest.len == 2) return exportManual(repo, rest[0], rest[1]);
    if (is(command, "bench") and (rest.len == 2 or (rest.len == 3 and is(rest[2], "--postgres"))))
        return bench.loopback(repo, rest[0], rest[1], rest.len == 3);
    if (is(command, "bench-build") and rest.len == 0) return bench.builds(repo);
    if (is(command, "bench-chapters") and rest.len == 1) return bench.chapters(repo, rest[0]);
    if (is(command, "dbos-codegen") and (rest.len == 1 or (rest.len == 2 and is(rest[1], "--check"))))
        return dbos.codegen(repo, rest[0], rest.len == 2);
    if (is(command, "dbos-worker") and (rest.len == 0 or (rest.len == 1 and is(rest[0], "--test"))))
        return dbos.worker(repo, rest.len == 1);

    // Commands that need no app.
    if (is(command, "roc") and rest.len >= 2) roc.run(repo, rest[0], rest[1], rest[2..]);
    if (is(command, "build") and rest.len >= 2) return roc.build(repo, rest[0], rest[1], rest[2..]);
    if (is(command, "new") and rest.len == 1) return new(repo, invoked, rest[0]);
    if (is(command, "generate") and rest.len >= 1) return generate(repo, rest);
    if (is(command, "docs")) return docs(repo, rest);
    if (is(command, "sql") and rest.len >= 1 and is(rest[0], "check")) {
        const options = sqlOptions(repo, rest[1..], false);
        if (options.database != null and options.paths.len > 0) return checkSql(repo, null, options);
        return checkSql(repo, app(repo), options);
    }

    // App commands.
    if ((is(command, "check") or is(command, "test")) and rest.len == 0)
        roc.run(repo, command, app(repo).entry, &.{"--no-cache"});
    if (is(command, "build") and (rest.len == 0 or (rest.len == 1 and is(rest[0], "--dev")))) {
        const project = app(repo);
        const dev_build = rest.len == 1;
        if (dev_build) project.buildForDevelopment(repo) else project.build(repo);
        repo.out(std.fmt.allocPrint(repo.arena, "{s}\n", .{if (dev_build) project.dev_target else project.target}) catch oom());
        return;
    }
    if (is(command, "dev") and rest.len == 0) dev.run(repo, app(repo));
    if (is(command, "doctor") and (rest.len == 0 or (rest.len == 1 and is(rest[0], "--production")))) return doctor(repo, app(repo), rest.len == 1);
    if (is(command, "routes") and (rest.len == 0 or (rest.len == 1 and is(rest[0], "--public")))) return catalog(repo, app(repo), if (rest.len == 1) .public else .table);
    if (is(command, "openapi") and rest.len == 0) return catalog(repo, app(repo), .openapi);
    if (is(command, "migrate")) {
        const options = sqlOptions(repo, rest, true);
        if (options.paths.len > 0) fail("{s}", .{usage});
        const database = options.database.?;
        _ = app(repo).inspect(repo, .migrate, &.{.{ "ROOK_SQL_PATH", database }});
        repo.out(std.fmt.allocPrint(repo.arena, "Applied migration plan to {s}\n", .{database}) catch oom());
        return;
    }
    fail("{s}", .{usage});
}

fn is(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// The app in the current directory.
fn app(repo: Repo) Project {
    return Project.load(repo, repo.absolute("."));
}

fn new(repo: Repo, invoked: []const u8, name: []const u8) void {
    const valid = Regex.compile(repo.arena, "[a-z][a-z0-9_-]{0,62}", .{}) catch oom();
    if (valid.fullMatch(repo.arena, name) == null) fail("Supply an app name using lowercase letters, numbers, hyphens or underscores.", .{});
    const here = repo.absolute(".");
    const dir = if (within(repo.root, here)) repo.path(&.{ "apps", name }) else repo.absolute(name);
    const libraries = std.fs.path.relativeAlloc(repo.arena, here, repo.environ, dir, repo.path(&.{"libraries"})) catch oom();
    if (repo.exists(dir)) fail("{s} already exists.", .{dir});
    const cwd = std.Io.Dir.cwd();
    cwd.createDirPath(repo.io, dir) catch |err| fail("Cannot create {s}: {t}", .{ dir, err });
    const template = repo.path(&.{ "tools", "templates", "simple.roc" });
    const text = repo.readFile(template, 1 << 20) orelse fail("Cannot read {s}", .{template});
    const named = std.mem.replaceOwned(u8, repo.arena, text, "__APP__", name) catch oom();
    const main = std.mem.replaceOwned(u8, repo.arena, named, "../../libraries", libraries) catch oom();
    const files = [_][2][]const u8{ .{ "main.roc", main }, .{ "rook.toml", "[app]\nentry = \"main.roc\"\n\n[server]\nport = 3000\n" } };
    for (files) |file| {
        const path = std.fs.path.join(repo.arena, &.{ dir, file[0] }) catch oom();
        cwd.writeFile(repo.io, .{ .sub_path = path, .data = file[1] }) catch |err| fail("Cannot write {s}: {t}", .{ path, err });
    }
    repo.out(std.fmt.allocPrint(repo.arena, "Created {s}. Serve it with:\n\n  {s} -C {s} dev\n\nThen open http://127.0.0.1:3000/hello/you\n", .{ dir, invoked, dir }) catch oom());
}

/// Whether the absolute path `dir` is `root` or below it.
fn within(root: []const u8, dir: []const u8) bool {
    return std.mem.startsWith(u8, dir, root) and (dir.len == root.len or dir[root.len] == '/');
}

test within {
    try std.testing.expect(within("/a/rook", "/a/rook"));
    try std.testing.expect(within("/a/rook", "/a/rook/apps/shop"));
    try std.testing.expect(!within("/a/rook", "/a/rook-shop"));
    try std.testing.expect(!within("/a/rook", "/a"));
}

fn helpFlag(arg: []const u8) bool {
    return is(arg, "-h") or is(arg, "--help");
}

const WriteAccess = enum { policy, public, owner };

fn accessPolicy(write: WriteAccess, scoped: bool) ?resource.Options.Access {
    return switch (write) {
        .policy => if (scoped) .owner_policy else .policy,
        .public => if (scoped) null else .public,
        .owner => if (scoped) .owner else null,
    };
}

test "generation only enables owner writes with owner scope" {
    const Access = resource.Options.Access;
    try std.testing.expectEqual(Access.policy, accessPolicy(.policy, false).?);
    try std.testing.expectEqual(Access.owner_policy, accessPolicy(.policy, true).?);
    try std.testing.expectEqual(Access.public, accessPolicy(.public, false).?);
    try std.testing.expectEqual(Access.owner, accessPolicy(.owner, true).?);
    try std.testing.expect(accessPolicy(.public, true) == null);
    try std.testing.expect(accessPolicy(.owner, false) == null);
}

fn generate(repo: Repo, args: []const []const u8) void {
    var options: resource.Options = .{};
    var write: WriteAccess = .policy;
    var scoped = false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (is(arg, "--json")) {
            options.api = true;
            continue;
        }
        if (!std.mem.startsWith(u8, arg, "-")) {
            if (options.singular.len != 0 or arg.len == 0) fail("{s}", .{generate_help});
            options.singular = arg;
            continue;
        }
        const end = std.mem.indexOfScalar(u8, arg, '=') orelse arg.len;
        const name = arg[0..end];
        const Flag = enum { @"--plural", @"--write-access", @"--layout", @"--scope" };
        const flag = std.meta.stringToEnum(Flag, name) orelse fail("unrecognized arguments: {s}", .{arg});
        const value = if (end < arg.len) arg[end + 1 ..] else blk: {
            i += 1;
            if (i == args.len) fail("argument {s}: expected one argument", .{name});
            break :blk args[i];
        };
        switch (flag) {
            .@"--plural" => options.plural = value,
            .@"--write-access" => write = choice(WriteAccess, name, value),
            .@"--layout" => options.layout = choice(resource.Options.Layout, name, value),
            .@"--scope" => {
                if (!is(value, "owner")) fail("--scope accepts only owner", .{});
                scoped = true;
            },
        }
    }
    if (options.singular.len == 0) fail("{s}", .{generate_help});
    options.access = accessPolicy(write, scoped) orelse
        fail("{s}", .{if (scoped) "Public writes are incompatible with --scope owner" else "Owner writes require --scope owner"});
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

fn choice(comptime T: type, flag: []const u8, value: []const u8) T {
    return std.meta.stringToEnum(T, value) orelse fail("argument {s}: invalid choice: '{s}'", .{ flag, value });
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

const SqlOptions = struct { database: ?[]const u8, paths: []const []const u8 };

/// `[--database FILE] [PATH...]`, with every path made absolute.
fn sqlOptions(repo: Repo, args: []const []const u8, needs_database: bool) SqlOptions {
    var database: ?[]const u8 = null;
    var paths: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (is(args[i], "--database")) {
            i += 1;
            if (i == args.len or database != null) fail("{s}", .{usage});
            database = repo.absolute(args[i]);
        } else if (std.mem.startsWith(u8, args[i], "--database=")) {
            if (database != null) fail("{s}", .{usage});
            database = repo.absolute(args[i]["--database=".len..]);
        } else if (std.mem.startsWith(u8, args[i], "-")) {
            fail("unrecognized arguments: {s}", .{args[i]});
        } else paths.append(repo.arena, repo.absolute(args[i])) catch oom();
    }
    if (needs_database and database == null) fail("Pass the database to write: --database FILE", .{});
    return .{ .database = database, .paths = paths.items };
}

/// Prepare every .sql file in `options.paths` (default: the app's queries)
/// against the given database, or against the app's migrations applied to a
/// disposable one.
fn checkSql(repo: Repo, app_project: ?Project, options: SqlOptions) void {
    const roots: []const []const u8 = if (options.paths.len > 0) options.paths else &.{app_project.?.queries};
    var files: std.ArrayList([]const u8) = .empty;
    for (roots) |path| sqlFiles(repo, path, &files);
    if (files.items.len == 0) fail("No .sql files found", .{});
    std.mem.sort([]const u8, files.items, {}, lessThan);
    var unique: std.ArrayList([]const u8) = .empty;
    for (files.items) |file| if (unique.items.len == 0 or !is(unique.items[unique.items.len - 1], file)) unique.append(repo.arena, file) catch oom();

    var scratch: ?Repo.Scratch = null;
    const database = options.database orelse disposable: {
        scratch = Repo.Scratch.create(repo, app_project.?.root);
        const path = std.fs.path.join(repo.arena, &.{ scratch.?.path, "schema.sqlite" }) catch oom();
        _ = app_project.?.inspect(repo, .migrate, &.{.{ "ROOK_SQL_PATH", path }});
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

/// `docs build` exports the manual into dist; `docs check` checks examples.
fn docs(repo: Repo, args: []const []const u8) void {
    if (args.len == 0 or is(args[0], "build")) {
        if (args.len > 1) fail("{s}", .{usage});
        roc.build(repo, repo.path(&.{ "docs", "main.roc" }), repo.path(&.{ ".build", "manual" }), &.{"--opt=speed"});
        roc.build(repo, repo.path(&.{ "tests", "main.roc" }), repo.path(&.{ ".build", "rook-tests" }), &.{"--opt=speed"});
        return exportManual(repo, repo.path(&.{ ".build", "rook-tests" }), repo.path(&.{ ".build", "manual" }));
    }
    if (is(args[0], "check")) return examples.check(repo, args[1..]);
    fail("{s}", .{usage});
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
