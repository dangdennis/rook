const std = @import("std");
const Step = std.Build.Step;
const BuildGraph = @import("BuildGraph.zig");

pub fn add(r: *BuildGraph) void {
    var s: Steps = .{ .r = r };
    @import("rook_tests.zig").add(&s);
    s.addAll();
}

/// Why a step that runs a Rook app fails, or is left out of `zig build ci`.
pub const no_host = "needs the native Rook web platform: Linux x86-64, macOS on Apple silicon, or a host built with platforms/web's prepare step.";

pub const Steps = struct {
    r: *BuildGraph,

    fn addAll(s: *Steps) void {
        const r = s.r;

        const setup = s.tool(&.{ "roc", "check", "examples/minimal/main.roc" });
        r.top("rook/setup", "Install the pinned compiler and fetch the packages Rook's apps build with", &.{&setup.step});
        var examples: std.ArrayList(*Step) = .empty;
        for (apps) |entry| examples.append(r.b.allocator, s.app(entry[0], entry[1])) catch @panic("OOM");
        if (exists(r, "platforms/web/upstream/platform/TemporalRpc.roc"))
            examples.append(r.b.allocator, s.app("temporal", "examples/temporal/main.roc")) catch @panic("OOM");
        const build = r.b.step("rook/build", "Build the manual and the example apps into .build/ (temporal too in a stage prepared with --temporal)");
        for (examples.items) |step| build.dependOn(step);
        s.ci("rook/build", build);

        r.top("rook/dev", "Serve the manual (Ctrl-C stops)", &.{s.serve("manual", "docs/main.roc")});
        const shop = s.app("shop", "examples/shop/main.roc");
        const shop_run = r.runIn("examples/shop", &.{"../../.build/shop"});
        shop_run.step.dependOn(shop);
        r.top("rook/shop", "Serve the tutorial shop on loopback (Ctrl-C stops)", &.{&shop_run.step});
        const shop_test = r.runIn(".", &.{ "sh", "examples/shop/smoke.sh", ".build/shop" });
        shop_test.step.dependOn(shop);
        r.top("rook/test-shop", "Check form responses and persistence with the shop defaults", &.{&shop_test.step});
        // The repo smoke suite also uses 8000. Keep this CI check on its own port.
        const shop_ci = r.runIn(".", &.{ "sh", "examples/shop/smoke.sh", ".build/shop", "18193" });
        shop_ci.step.dependOn(shop);
        s.ci("rook/test-shop", &shop_ci.step);

        r.top("rook/counter", "Serve the counter example on SQLite (Ctrl-C stops)", &.{s.serve("counter", "examples/counter/main.roc")});
        r.top("rook/site", "Serve the Rook website (Ctrl-C stops)", &.{s.serve("site", "site/main.roc")});
        const demo = r.pg(".", &.{ "sh", "-c", "echo 'Starting with a disposable PostgreSQL database. Stopping this command removes the demo data.' && exec .build/counter" });
        demo.setEnvironmentVariable("ROOK_BACKEND", "postgres");
        demo.step.dependOn(s.app("counter", "examples/counter/main.roc"));
        r.top("rook/demo-postgres", "Serve the counter example on a throwaway PostgreSQL database (Ctrl-C stops and removes it)", &.{&demo.step});

        const docs = s.tool(&.{ "rook", "export", ".build/rook-tests", ".build/manual" });
        docs.step.dependOn(s.app("manual", "docs/main.roc"));
        docs.step.dependOn(s.app("rook-tests", "tests/main.roc"));
        r.top("rook/docs", "Export the manual into dist/ and check its links", &.{&docs.step});
        s.ci("rook/docs", &docs.step);
        const site_tests = r.chain(&.{
            // Not site/main.roc, which stops the compiler (docs/roc-bugs.md, item 19).
            r.roc(&.{ "test", "site/Export.roc" }),
            r.roc(&.{ "test", "site/Views.roc" }),
            s.app("site-tests", "site/tests.roc"),
            &r.runIn(".", &.{".build/site-tests"}).step,
        });
        r.top("rook/test-site", "Run the website's expectations, then its HTTP checks", &.{site_tests});
        s.ci("rook/test-site", site_tests);
        r.top("rook/site-image", "Build the website's Docker image, rook-site (needs a running Docker daemon)", &.{r.exec(&.{ "docker", "build", "-f", "site/Dockerfile", "-t", "rook-site", "." })});

        const bench = s.tool(&.{ "rook", "bench", ".build/manual", ".build/counter" });
        s.needsBenchApps(&bench.step);
        r.top("rook/bench", "Benchmark the manual and the SQLite counter over loopback into .build/bench.json (ROOK_BENCH_N requests)", &.{&bench.step});
        const bench_all = r.pg(".", &.{});
        r.addToolArg(bench_all);
        bench_all.addArgs(&.{ "rook", "bench", ".build/manual", ".build/counter", "--postgres" });
        s.needsBenchApps(&bench_all.step);
        r.top("rook/bench-all", "Benchmark the manual and the counter on SQLite and a throwaway PostgreSQL into .build/bench-all.json", &.{&bench_all.step});
        r.top("rook/bench-build", "Measure cold builds of the example apps into .build/bench-build.json", &.{&s.tool(&.{ "rook", "bench-build" }).step});
        const chapters = r.pg(".", &.{});
        r.addToolArg(chapters);
        chapters.addArgs(&.{ "rook", "bench-chapters", ".build/chapter-bench" });
        chapters.step.dependOn(s.quietApp("chapter-bench", "tests/chapter/main.roc"));
        r.top("rook/bench-chapters", "Measure the chapter workload on a throwaway PostgreSQL, one JSON line per measurement on stdout", &.{&chapters.step});

        const codegen = s.tool(&.{ "rook", "dbos-codegen" });
        codegen.addPassthruArgs();
        r.top("rook/dbos-codegen", "Generate a DBOS app's Roc and Rust job bindings: zig build rook/dbos-codegen -- MANIFEST [--check]", &.{&codegen.step});
        r.top("rook/dbos-worker", "Link the Roc DBOS handler into the SDK worker (in a stage prepared with --dbos)", &.{&s.tool(&.{ "rook", "dbos-worker" }).step});
        r.top("rook/dbos-worker-test", "Link the DBOS worker and run its protocol tests (in a stage prepared with --dbos)", &.{&s.tool(&.{ "rook", "dbos-worker", "--test" }).step});
    }

    fn tool(s: *Steps, args: []const []const u8) *Step.Run {
        const command = s.r.runTool(args);
        command.setCwd(s.r.b.path("."));
        return command;
    }

    pub fn app(s: *Steps, name: []const u8, source: []const u8) *Step {
        return s.r.buildApp(source, s.r.b.fmt(".build/{s}", .{name}), &.{"--opt=speed"});
    }

    fn quietApp(s: *Steps, name: []const u8, source: []const u8) *Step {
        const r = s.r;
        const command = r.b.addSystemCommand(&.{ "sh", "-c", "exec \"$0\" \"$@\" >&2" });
        command.setCwd(r.b.path("."));
        command.addArtifactArg(r.tool);
        command.addArgs(&.{ "build", source, r.b.fmt(".build/{s}", .{name}), "--opt=speed" });
        command.setName(r.b.fmt("build .build/{s}", .{name}));
        command.step.dependOn(&r.setup.step);
        return &command.step;
    }

    fn serve(s: *Steps, name: []const u8, source: []const u8) *Step {
        const command = s.r.runIn(".", &.{s.r.b.fmt(".build/{s}", .{name})});
        command.step.dependOn(s.app(name, source));
        return &command.step;
    }

    fn needsBenchApps(s: *Steps, step: *Step) void {
        step.dependOn(s.app("manual", "docs/main.roc"));
        step.dependOn(s.app("counter", "examples/counter/main.roc"));
    }

    pub fn hasNative(s: *Steps) bool {
        return s.r.builds_web or exists(s.r, "platforms/web/upstream/platform/Pg.roc");
    }

    fn ci(s: *Steps, name: []const u8, step: *Step) void {
        if (s.hasNative()) s.r.ci(step) else s.r.ciSkip(name, no_host);
    }
};

const apps = [_]struct { []const u8, []const u8 }{
    .{ "manual", "docs/main.roc" },
    .{ "counter", "examples/counter/main.roc" },
    .{ "minimal", "examples/minimal/main.roc" },
    .{ "dbos", "examples/dbos/main.roc" },
};

pub fn exists(r: *BuildGraph, path: []const u8) bool {
    r.b.root.root_dir.handle.access(r.b.graph.io, path, .{}) catch return false;
    return true;
}
