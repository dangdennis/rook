//! A Rook app directory and its rook.toml: where the entry point is, where
//! its build goes, how it is built, served and inspected. Every setting is
//! checked when the file is read, so the commands only see valid ones.
const std = @import("std");
const builtin = @import("builtin");
const Repo = @import("repo.zig");
const roc = @import("roc.zig");
const toml = @import("toml.zig");
const fail = Repo.fail;
const oom = Repo.oom;

const Project = @This();

/// What a Rook app can print and exit with when run with ROOK_INSPECT set.
pub const Hook = enum { routes, doctor, migrate };

/// Absolute paths.
root: []const u8,
entry: []const u8,
target: []const u8,
queries: []const u8,
/// Roc optimization flags only.
options: []const []const u8,
/// The same for `rook dev`, whose build goes to `dev_target`.
dev_options: []const []const u8,
dev_target: []const u8,
hooks: std.EnumSet(Hook),
/// Paths relative to `root` that `rook dev` watches.
watch: []const []const u8,
port: ?u16,
port_env: []const u8,

/// The app in the absolute directory `root`, configured by its rook.toml if it has one.
pub fn load(repo: Repo, root: []const u8) Project {
    var c: toml.Context = .{ .arena = repo.arena };
    const config = std.fs.path.join(repo.arena, &.{ root, "rook.toml" }) catch oom();
    const text = repo.readFile(config, 1 << 20) orelse "";
    const s = settings(&c, text) catch |err| switch (err) {
        error.Refused => fail("{s}", .{c.message}),
        error.OutOfMemory => oom(),
    };
    const at = struct {
        fn f(r: Repo, base: []const u8, name: []const u8) []const u8 {
            return std.fs.path.resolve(r.arena, &.{ base, name }) catch oom();
        }
    }.f;
    const project: Project = .{
        .root = root,
        .entry = at(repo, root, s.entry),
        .target = at(repo, root, s.output),
        .queries = at(repo, root, s.queries),
        .options = s.options,
        .dev_options = s.dev_options,
        .dev_target = at(repo, root, dev_output),
        .hooks = s.hooks,
        .watch = s.watch,
        .port = s.port,
        .port_env = s.port_env,
    };
    if (!isFile(repo, project.entry)) fail("No {s}. Set [app].entry in rook.toml or use -C DIR.", .{project.entry});
    if (std.mem.eql(u8, project.target, project.entry)) fail("rook.toml: [app].output would overwrite the entry point", .{});
    return project;
}

fn isFile(repo: Repo, name: []const u8) bool {
    const stat = std.Io.Dir.cwd().statFile(repo.io, name, .{}) catch return false;
    return stat.kind == .file;
}

/// Apart from `Settings.output`, so that a deployment never picks up a build made for speed
/// of compiling.
const dev_output = ".rook/dev";

/// What rook.toml says, with defaults for what it leaves out. Paths are
/// relative to the app's directory.
pub const Settings = struct {
    entry: []const u8 = "main.roc",
    output: []const u8 = ".rook/server",
    queries: []const u8 = "queries",
    options: []const []const u8 = &.{"--opt=speed"},
    dev_options: []const []const u8 = &.{"--opt=dev"},
    hooks: std.EnumSet(Hook) = .initOne(.routes),
    watch: []const []const u8 = &.{"."},
    port: ?u16 = null,
    port_env: []const u8 = "ROOK_PORT",
};

/// The settings of the rook.toml `text`, refusing unknown or invalid ones.
pub fn settings(c: *toml.Context, text: []const u8) toml.Problem!Settings {
    var s: Settings = .{};
    for (try toml.parse(c, text)) |table| {
        const known = [_][]const u8{ "app", "server", "development", "database" };
        for (known) |name| {
            if (is(table.name, name)) break;
        } else return refuse(c, table.line, "unknown table [{s}]; expected [app], [server], [development] or [database]", .{table.name});
        for (table.entries) |entry| try setting(c, &s, table.name, entry);
    }
    return s;
}

fn setting(c: *toml.Context, s: *Settings, table: []const u8, e: toml.Entry) toml.Problem!void {
    const key = try std.fmt.allocPrint(c.arena, "{s}.{s}", .{ table, e.key });
    if (is(key, "app.entry")) {
        s.entry = try path(c, e, key);
    } else if (is(key, "app.output")) {
        s.output = try path(c, e, key);
    } else if (is(key, "app.options")) {
        s.options = try optimization(c, e, key);
    } else if (is(key, "app.inspect")) {
        s.hooks = .empty;
        for (try strings(c, e, key)) |name| s.hooks.insert(std.meta.stringToEnum(Hook, name) orelse
            return refuse(c, e.line, "app.inspect takes routes, doctor and migrate, not {s}", .{name}));
    } else if (is(key, "development.options")) {
        s.dev_options = try optimization(c, e, key);
    } else if (is(key, "development.watch")) {
        s.watch = try strings(c, e, key);
    } else if (is(key, "database.queries")) {
        s.queries = try path(c, e, key);
    } else if (is(key, "server.port")) {
        if (e.value != .integer or e.value.integer < 1 or e.value.integer > 65535)
            return refuse(c, e.line, "server.port must be an integer from 1 to 65535", .{});
        s.port = @intCast(e.value.integer);
    } else if (is(key, "server.port_env")) {
        const name = try string(c, e, key);
        if (name.len == 0 or std.mem.indexOfScalar(u8, name, '=') != null)
            return refuse(c, e.line, "server.port_env must be an environment variable name", .{});
        s.port_env = name;
    } else return refuse(c, e.line, "unknown setting {s}", .{key});
}

fn refuse(c: *toml.Context, line: usize, comptime format: []const u8, args: anytype) toml.Problem {
    c.message = try std.fmt.allocPrint(c.arena, "rook.toml:{d}: " ++ format, .{line} ++ args);
    return error.Refused;
}

fn is(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn string(c: *toml.Context, e: toml.Entry, key: []const u8) toml.Problem![]const u8 {
    if (e.value != .string) return refuse(c, e.line, "{s} must be a string", .{key});
    return e.value.string;
}

fn path(c: *toml.Context, e: toml.Entry, key: []const u8) toml.Problem![]const u8 {
    const value = try string(c, e, key);
    if (value.len == 0) return refuse(c, e.line, "{s} must not be empty", .{key});
    return value;
}

fn strings(c: *toml.Context, e: toml.Entry, key: []const u8) toml.Problem![]const []const u8 {
    if (e.value != .strings) return refuse(c, e.line, "{s} must be a list of strings", .{key});
    return e.value.strings;
}

fn optimization(c: *toml.Context, e: toml.Entry, key: []const u8) toml.Problem![]const []const u8 {
    const options = try strings(c, e, key);
    for (options) |option| if (!std.mem.startsWith(u8, option, "--opt="))
        return refuse(c, e.line, "{s} must contain only Roc optimization flags (--opt=...)", .{key});
    return options;
}

/// Build the app into `target`, or exit.
pub fn build(self: Project, repo: Repo) void {
    self.tryBuild(repo) catch fail("Cannot build {s}", .{self.entry});
}

/// Build the app into `dev_target`, or exit. Roc 0.1.0's fast compiler crashes on some
/// apps, and those get the options of `rook build`.
pub fn buildForDevelopment(self: Project, repo: Repo) void {
    roc.tryBuild(repo, self.entry, self.dev_target, self.dev_options) catch |failure| {
        if (failure == error.CompilerCrashed) {
            std.debug.print("The compiler crashed. Building with [app].options instead, which takes longer.\n", .{});
            if (roc.tryBuild(repo, self.entry, self.dev_target, self.options)) |_| return else |_| {}
        }
        fail("Cannot build {s}", .{self.entry});
    };
}

pub fn tryBuild(self: Project, repo: Repo) roc.Failure!void {
    return roc.tryBuild(repo, self.entry, self.target, self.options);
}

/// Build the app, run it with ROOK_INSPECT=`hook` and `extra` variables, and
/// return what it printed: the route catalog, or `[]` for the other hooks.
pub fn inspect(self: Project, repo: Repo, hook: Hook, extra: []const [2][]const u8) []const u8 {
    if (!self.hooks.contains(hook)) fail("Declare {t} in [app].inspect in rook.toml and implement that inspection hook", .{hook});
    quietly(repo, self);
    const output = inspectBinary(repo, self.target, self.root, hook, extra);
    if (hook != .routes and !std.mem.eql(u8, output, "[]")) fail("Invalid {t} response from {s}: {s}", .{ hook, self.entry, output });
    return output;
}

/// Run the built app `binary` in `cwd` with ROOK_INSPECT=`hook` and return what it printed.
pub fn inspectBinary(repo: Repo, binary: []const u8, cwd: []const u8, hook: Hook, extra: []const [2][]const u8) []const u8 {
    var environ = repo.environ.clone(repo.arena) catch oom();
    environ.put("ROOK_INSPECT", @tagName(hook)) catch oom();
    for (extra) |pair| environ.put(pair[0], pair[1]) catch oom();
    const result = std.process.run(repo.arena, repo.io, .{
        .argv = &.{binary},
        .cwd = .{ .path = cwd },
        .environ_map = &environ,
        .timeout = .{ .duration = .{ .raw = .fromSeconds(15), .clock = .awake } },
    }) catch |err| fail("Cannot inspect {s}: {t}", .{ binary, err });
    if (result.term != .exited or result.term.exited != 0) fail("{s} failed: {f}\n{s}", .{ binary, result.term, result.stderr });
    const output = std.mem.trim(u8, result.stdout, " \t\r\n");
    if (output.len == 0) fail("No {t} metadata from {s}", .{ hook, binary });
    return output;
}

/// Build with the compiler's output on stderr, keeping stdout for what we print.
fn quietly(repo: Repo, self: Project) void {
    const stdout = dup(1);
    dup2(2, 1);
    const built = self.tryBuild(repo);
    dup2(stdout, 1);
    built catch fail("Cannot build {s}", .{self.entry});
}

fn dup(fd: i32) i32 {
    const result = if (builtin.os.tag == .linux) std.os.linux.dup(fd) else std.c.dup(fd);
    if (builtin.os.tag == .linux) return @intCast(result);
    return result;
}

fn dup2(old: i32, new: i32) void {
    if (builtin.os.tag == .linux) _ = std.os.linux.dup2(old, new) else _ = std.c.dup2(old, new);
}

test "defaults and the settings of a rook.toml" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: toml.Context = .{ .arena = arena.allocator() };
    const defaults = try settings(&c, "");
    try std.testing.expectEqualStrings("main.roc", defaults.entry);
    try std.testing.expect(defaults.hooks.contains(.routes) and !defaults.hooks.contains(.migrate));
    try std.testing.expectEqual(null, defaults.port);
    const custom = try settings(&c,
        \\[app]
        \\entry = "app/main.roc"
        \\options = []
        \\inspect = ["routes", "doctor", "migrate"]
        \\[server]
        \\port_env = "PORT"
        \\port = 3000
        \\[development]
        \\options = ["--opt=speed"]
    );
    try std.testing.expectEqual(0, custom.options.len);
    try std.testing.expectEqualStrings("--opt=dev", defaults.dev_options[0]);
    try std.testing.expectEqualStrings("--opt=speed", custom.dev_options[0]);
    try std.testing.expect(custom.hooks.contains(.migrate));
    try std.testing.expectEqual(3000, custom.port);
    try std.testing.expectEqualStrings("PORT", custom.port_env);
}

test "invalid settings are refused" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const cases = [_][2][]const u8{
        .{ "[app]\ninspect = \"migrate\"", "app.inspect" },
        .{ "[app]\ninspect = [\"deploy\"]", "app.inspect" },
        .{ "[app]\noptions = [\"--emit=llvm\"]", "app.options" },
        .{ "[development]\noptions = [\"--target=x64musl\"]", "development.options" },
        .{ "[server]\nport = 0", "server.port" },
        .{ "[server]\nport = \"80\"", "server.port" },
        .{ "[server]\nport_env = \"A=B\"", "server.port_env" },
        .{ "[app]\nentyr = \"main.roc\"", "app.entyr" },
        .{ "[deploy]", "[deploy]" },
    };
    for (cases) |case| {
        var c: toml.Context = .{ .arena = arena.allocator() };
        try std.testing.expectError(error.Refused, settings(&c, case[0]));
        try std.testing.expect(std.mem.indexOf(u8, c.message, case[1]) != null);
    }
}
