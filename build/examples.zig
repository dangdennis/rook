//! The steps of examples/: the gallery apps, the small examples and their
//! suites, in tests/ and examples/tests/. Apps build into examples/.build/,
//! and the suites run from examples/.
const std = @import("std");
const Step = std.Build.Step;
const Rocky = @import("Rocky.zig");
const no_host = @import("rook.zig").no_host;

const dir = "examples";

/// The gallery apps the gallery suite builds, tests and runs.
const gallery = [_][]const u8{ "tempo", "phrasebook", "guestbook", "toolcrib" };

/// Every owning root `examples/check` type-checks.
pub const check_roots = [_][]const u8{
    "apps/tempo/main.roc",      "apps/phrasebook/main.roc",
    "apps/guestbook/main.roc",  "apps/toolcrib/main.roc",
    "apps/storefront/main.roc", "hello/main.roc",
    "todo/main.roc",            "todo/tests.roc",
    "http/main.roc",            "plain/main.roc",
    "agents/main.roc",          "agents/tests.roc",
    "tests/main.roc",
};

const Steps = struct {
    r: *Rocky,

    /// Build examples/SOURCE into examples/.build/NAME.
    fn app(s: *Steps, name: []const u8, source: []const u8) *Step {
        const b = s.r.b;
        return s.r.buildApp(b.fmt("{s}/{s}", .{ dir, source }), b.fmt("{s}/.build/{s}", .{ dir, name }), &.{"--opt=speed"});
    }

    /// A rook-tests suite, given the rocky tool when `tool`; `needs` run first.
    fn suite(s: *Steps, name: []const u8, postgres: bool, tool: bool, needs: []const *Step) *Step {
        const driver = "../.build/rook-tests";
        const command = if (postgres) s.r.pg(dir, &.{driver}) else s.r.runIn(dir, &.{driver});
        command.addArg(name);
        if (tool) command.addArtifactArg2(s.r.tool, .{ .make_absolute = true });
        command.step.dependOn(&s.r.setup.step);
        command.step.dependOn(s.r.buildApp("tests/main.roc", ".build/rook-tests", &.{"--opt=speed"}));
        for (needs) |need| command.step.dependOn(need);
        return &command.step;
    }

    /// A subcommand of the examples/tests app; `needs` run first.
    fn http(s: *Steps, args: []const []const u8, passthrough: bool, needs: []const *Step) *Step {
        const command = s.r.runIn(dir, &.{".build/http-tests"});
        command.addArgs(args);
        if (passthrough) command.addPassthruArgs();
        command.step.dependOn(s.app("http-tests", "tests/main.roc"));
        for (needs) |need| command.step.dependOn(need);
        return &command.step;
    }

    /// Serve examples/.build/NAME from examples/ until Ctrl-C.
    fn serve(s: *Steps, name: []const u8, source: []const u8) *Step.Run {
        const command = s.r.runIn(dir, &.{s.r.b.fmt(".build/{s}", .{name})});
        command.step.dependOn(s.app(name, source));
        return command;
    }
};

pub fn add(r: *Rocky, native: bool) void {
    const b = r.b;
    var s: Steps = .{ .r = r };

    const check = b.step("examples/check", "Type-check every example app and its tests");
    for (check_roots) |source| check.dependOn(&r.rocky(&.{ "roc", "check", b.fmt("{s}/{s}", .{ dir, source }) }).step);
    r.ci(check);

    var gallery_needs: [2 * gallery.len]*Step = undefined;
    for (gallery, 0..) |name, i| {
        gallery_needs[2 * i] = s.app(b.fmt("app-{s}", .{name}), b.fmt("apps/{s}/main.roc", .{name}));
        gallery_needs[2 * i + 1] = &r.rocky(&.{ "rook", "-C", b.fmt("{s}/apps/{s}", .{ dir, name }), "test" }).step;
    }
    const gallery_step = if (native) s.suite("gallery", false, true, &gallery_needs) else &b.addFail(no_host).step;
    r.top("examples/gallery", "Test the four gallery apps: expectations, routes, HTTP and restarts on SQLite", &.{gallery_step});
    if (native) r.ci(gallery_step) else r.ciSkip("examples/gallery", no_host);
    const gallery_postgres = if (native) s.suite("gallery-postgres", true, true, &.{s.app("app-toolcrib", "apps/toolcrib/main.roc")}) else &b.addFail(no_host).step;
    r.top("examples/gallery-postgres", "Test Tool Crib's HTTP and restart scenarios on a throwaway PostgreSQL cluster", &.{gallery_postgres});
    if (native) r.ci(gallery_postgres) else r.ciSkip("examples/gallery-postgres", no_host);
    r.top("examples/storefront", "Build the storefront app", &.{s.app("app-storefront", "apps/storefront/main.roc")});

    const tests = s.suite("examples", false, false, &.{
        s.app("http", "http/main.roc"),
        s.app("todo-tests", "todo/tests.roc"),
        s.app("agents-tests", "agents/tests.roc"),
        s.app("agents", "agents/main.roc"),
    });
    r.top("examples/test", "Test the HTTP example and the in-process tests of the todo and agents examples", &.{tests});
    r.ci(tests);

    const todo = s.serve("todo", "todo/main.roc");
    todo.setEnvironmentVariable("TODO_DB", ".build/todo.db");
    r.top("examples/todo", "Serve the todo example on 127.0.0.1:8000, keeping its database in examples/.build/ (Ctrl-C stops)", &.{&todo.step});
    const agents = s.serve("agents", "agents/main.roc");
    agents.setEnvironmentVariable("AGENTS_DB", ".build/agents.sqlite");
    r.top("examples/agents", "Serve the agents example on 127.0.0.1:8000, keeping its database in examples/.build/ (Ctrl-C stops)", &.{&agents.step});
    r.top("examples/hello", "Serve the hello example on 127.0.0.1:8000 (Ctrl-C stops)", &.{&s.serve("hello", "hello/main.roc").step});

    const smoke = s.http(&.{"smoke"}, false, &.{s.app("todo", "todo/main.roc")});
    r.top("examples/smoke", "Check the todo example's routes over real HTTP (needs port 8000 free)", &.{smoke});
    r.ci(smoke);

    // Joy's CLI builds the potluck example's browser bundle and its server.
    const potluck = r.runIn(dir ++ "/potluck", &.{ "./joy.sh", "dev" });
    potluck.setEnvironmentVariable("POTLUCK_DB", "../.build/potluck.db");
    potluck.step.dependOn(&r.setup.step);
    r.top("examples/potluck", "Serve the potluck example, a Joy front end on a Rook server, on localhost:8000 with hot reloading (Ctrl-C stops)", &.{&potluck.step});
    const potluck_build = r.runIn(dir ++ "/potluck", &.{ "./joy.sh", "build" });
    potluck_build.step.dependOn(&r.setup.step);
    const potluck_http = s.http(&.{"potluck"}, false, &.{&potluck_build.step});
    potluck_http.dependOn(smoke); // Both use port 8000.
    const potluck_test: []const *Step = &.{ r.roc(&.{ "test", dir ++ "/potluck/shared/main.roc" }), r.roc(&.{ "test", dir ++ "/potluck/client/app.roc" }), potluck_http };
    r.top("examples/potluck-test", "Test the potluck example: its shared rules and views, then its server over HTTP (needs port 8000 free)", potluck_test);
    for (potluck_test) |test_step| r.ci(test_step);
    r.top("examples/bench", "Measure Rook in-process, then over HTTP with wrk if installed (needs port 8000 free; options after --)", &.{s.http(&.{"bench"}, true, &.{
        s.app("rook-bench", "../libraries/rook/bench/main.roc"),
        s.app("plain", "plain/main.roc"),
        s.app("hello", "hello/main.roc"),
        s.app("todo", "todo/main.roc"),
    })});
}
