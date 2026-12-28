//! Rook's commands. `zig build` alone lists them; `zig build STEP` runs one.
//!
//! Steps that compile Roc first run `setup`, which installs the pinned
//! compiler into .tools/ when it is missing and otherwise does nothing.
//! Steps with independent commands (`check`, `test`) run them in parallel.
const std = @import("std");
const Build = std.Build;
const Step = Build.Step;
const Rocky = @import("build/Rocky.zig");

/// Every owning root `check` type-checks.
const check_roots = [_][]const u8{
    "tools/cli/main.roc",
    "libraries/rook/main.roc",
    "libraries/rook-server/main.roc",
    "libraries/rook-log/main.roc",
    "libraries/rook-sql/main.roc",
    "libraries/rook-sql/check/main.roc",
    "libraries/rook-sql/plan/main.roc",
    "libraries/rook-jobs/main.roc",
    "libraries/rook-jobs/plan/main.roc",
    "libraries/rook-auth/main.roc",
    "libraries/rook-auth-sqlite/main.roc",
    "libraries/rook-auth-postgres/main.roc",
    "libraries/rook-s3/main.roc",
    "libraries/rook-dbos/main.roc",
    "libraries/rook-mail/main.roc",
    "libraries/rook-trace/main.roc",
    "libraries/rook-mcp/main.roc",
    "libraries/llm/main.roc",
    "libraries/llm/example/main.roc",
    "libraries/stripe/main.roc",
    "libraries/stripe/generate/main.roc",
    "libraries/stripe/tests/main.roc",
    "libraries/sdkgen/main.roc",
    "platforms/web/tests/main.roc",
    "tests/mcp/main.roc",
};

/// The roots whose expectations `test` runs. Not rook-auth-postgres, which stops
/// the compiler (docs/roc-bugs.md, item 19).
const test_roots = [_][]const u8{
    "tools/cli/main.roc",
    "libraries/rook/main.roc",
    "libraries/rook-server/main.roc",
    "libraries/rook-log/main.roc",
    "libraries/rook-sql/main.roc",
    "libraries/rook-sql/check/main.roc",
    "libraries/rook-sql/plan/main.roc",
    "libraries/rook-jobs/main.roc",
    "libraries/rook-jobs/plan/main.roc",
    "libraries/rook-auth/main.roc",
    "libraries/rook-auth-sqlite/main.roc",
    "libraries/rook-s3/main.roc",
    "libraries/rook-dbos/main.roc",
    "libraries/rook-mail/main.roc",
    "libraries/rook-trace/main.roc",
    "libraries/llm/main.roc",
    "libraries/stripe/main.roc",
    "libraries/sdkgen/main.roc",
    "tests/mcp/main.roc",
};

const roc_dirs = [_][]const u8{ "benchmarks", "docs", "examples", "libraries", "platforms", "site", "tests", "tools" };

/// The systems a release packs `rook` for; the names are in the archives' names.
const kit_targets = [_]struct { name: []const u8, roc: []const u8, query: std.Target.Query }{
    .{ .name = "linux-x86_64", .roc = "x64musl", .query = .{ .cpu_arch = .x86_64, .os_tag = .linux, .abi = .musl } },
    .{ .name = "macos-arm64", .roc = "arm64mac", .query = .{ .cpu_arch = .aarch64, .os_tag = .macos, .os_version_min = .{ .semver = .{ .major = 11, .minor = 0, .patch = 0 } } } },
};

/// tools/rocky.zig built for `target`.
fn addTool(b: *Build, target: Build.ResolvedTarget) *Step.Compile {
    const tool = b.addExecutable(.{
        .name = "rocky",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/rocky.zig"),
            .target = target,
            .optimize = .ReleaseSafe,
            .link_libc = true,
        }),
    });
    const sqlite = b.dependency("sqlite", .{});
    const sqlite_api = b.addTranslateC(.{ .root_source_file = sqlite.path("sqlite3.h"), .target = target, .optimize = .ReleaseSafe });
    tool.root_module.addImport("sqlite3", sqlite_api.createModule());
    tool.root_module.addCSourceFile(.{ .file = sqlite.path("sqlite3.c"), .flags = &.{ "-DSQLITE_THREADSAFE=0", "-DSQLITE_OMIT_LOAD_EXTENSION" } });
    return tool;
}

pub fn build(b: *Build) void {
    // Steps depend on PATH and ROCKY_PARALLEL_BUILDS, which Zig's cache of this
    // function's result ignores.
    b.graph.poisonCache();
    const tool = addTool(b, b.graph.host);
    const tool_tests = b.addTest(.{ .root_module = tool.root_module });

    const host = b.graph.host.result;
    var r: Rocky = .{
        .b = b,
        .tool = tool,
        .tools = b.step("tools", "Install rocky and rook into zig-out/bin"),
        .setup = undefined,
        .is_mac = host.os.tag == .macos,
        .is_linux_x64 = host.os.tag == .linux and host.cpu.arch == .x86_64,
        .builds_web = (host.os.tag == .linux and host.cpu.arch == .x86_64) or (host.os.tag == .macos and host.cpu.arch == .aarch64),
    };
    r.setup = r.toolRun(&.{"setup"});

    // `zig build` alone lists the steps, as `zig build -l` does.
    const list = b.addSystemCommand(&.{ b.graph.zig_exe, "build", "-l" });
    list.setCwd(b.path("."));
    b.default_step.dependOn(&list.step);

    // Setup
    r.top("setup", "Install the pinned Roc compiler locally", &.{&r.setup.step});
    const tools_test = &b.addRunArtifact(tool_tests).step;
    r.top("tools-test", "Run the unit tests of the Zig build helpers in tools/", &.{tools_test});
    // Bootstrap with just rocky. Container builds only need this part.
    const install_rocky = &b.addInstallArtifact(tool, .{}).step;
    r.top("rocky", "Install the native build helper", &.{install_rocky});
    r.tools.dependOn(install_rocky);
    const cli = r.buildApp("tools/cli/main.roc", ".build/rook", &.{"--opt=speed"});
    r.tools.dependOn(r.after(&b.addInstallBinFile(b.path(".build/rook"), "rook").step, cli));

    // What an app in its own repository downloads: the libraries and a prebuilt `rook`.
    const kit = r.exec(&.{ "scripts/kit", "zig-out/kit" });
    for (kit_targets) |target| {
        const program = addTool(b, b.resolveTargetQuery(target.query));
        program.root_module.strip = true;
        kit.dependOn(&b.addInstallFile(program.getEmittedBin(), b.fmt("kit/{s}/rocky", .{target.name})).step);
        const output = b.fmt(".build/rook-{s}", .{target.name});
        const build_cli = r.buildApp("tools/cli/main.roc", output, &.{ "--opt=speed", b.fmt("--target={s}", .{target.roc}) });
        kit.dependOn(r.after(&b.addInstallFile(b.path(output), b.fmt("kit/{s}/rook", .{target.name})).step, build_cli));
    }
    r.top("kit", "Pack the libraries and the rook command of HEAD for each system into zig-out/kit", &.{kit});
    const kit_test = r.exec(&.{ "scripts/test-kit", "zig-out/kit" });
    kit_test.dependOn(kit);
    r.top("kit-test", "Create, build and serve an app outside the repository with the packed kit (needs the network)", &.{kit_test});

    // The libraries that need no platform, for any Roc app to import by URL.
    const packages = r.exec(&.{ "scripts/packages", "zig-out/packages" });
    packages.dependOn(&r.setup.step);
    r.top("packages", "Bundle each library of HEAD that needs no platform into zig-out/packages, to import by URL", &.{packages});
    const packages_test = r.exec(&.{ "scripts/test-packages", "zig-out/packages" });
    packages_test.dependOn(packages);
    r.top("packages-test", "Test each bundled library from its archive, and run its example from examples/packages", &.{packages_test});

    r.top("rook-docs", "Generate the Rook API docs into dist/docs/rook (open its index.html)", &.{r.roc(&.{ "docs", "--output=dist/docs/rook", "libraries/rook/main.roc" })});

    // Quality
    var checks: std.ArrayList(*Step) = .empty;
    for (check_roots) |root| checks.append(b.allocator, r.roc(&.{ "check", root })) catch @panic("OOM");
    const check_step = r.b.step("check", "Type-check all Roc sources");
    for (checks.items) |step| check_step.dependOn(step);
    var tests: std.ArrayList(*Step) = .empty;
    for (test_roots) |root| tests.append(b.allocator, r.roc(&.{ "test", root })) catch @panic("OOM");
    const test_step = r.b.step("test", "Run the Roc expectations of the libraries");
    for (tests.items) |step| test_step.dependOn(step);
    r.top("fmt", "Format all Roc sources", &.{r.roc(&([_][]const u8{"fmt"} ++ roc_dirs))});
    r.top("fmt-check", "Check formatting without changing files", &.{r.roc(&([_][]const u8{ "fmt", "--check" } ++ roc_dirs))});

    // Stripe: the generated resource modules, the generator and the fixture tests
    const stripe_generator = r.buildApp("libraries/stripe/generate/main.roc", "dist/stripe-generate", &.{});
    r.top("stripe/generate", "Regenerate the Stripe package's resource modules from Stripe's pinned OpenAPI spec (downloads it once)", &.{r.after(r.exec(&.{ "./dist/stripe-generate", "write" }), stripe_generator)});
    const stripe_check = r.after(r.exec(&.{ "./dist/stripe-generate", "check" }), stripe_generator);
    r.top("stripe/check", "Fail if the Stripe package's generated modules differ from what the spec and config make", &.{stripe_check});
    const stripe_test = r.after(r.exec(&.{"./dist/stripe-tests"}), r.buildApp("libraries/stripe/tests/main.roc", "dist/stripe-tests", &.{}));
    r.top("stripe/test", "Run the Stripe package's calls against Stripe's fixtures through a fake send function", &.{stripe_test});

    // The manual, website, examples and their suites
    @import("build/rook.zig").add(&r);
    // The gallery apps, the small examples and their suites
    const native = r.builds_web or @import("build/rook.zig").exists(&r, "platforms/web/upstream/platform/Pg.roc");
    @import("build/examples.zig").add(&r, native);

    // The linked worker and the lockfiles
    const durable = r.exec(&.{"scripts/durable"});
    r.top("durable", "Lint and test platforms/durable, then recover its workflows on throwaway DBOS and Temporal servers", &.{durable});
    const audit = r.exec(&.{"scripts/audit"});
    r.top("audit", "Check the Cargo and npm lockfiles against published security advisories (needs the network)", &.{audit});

    // Every check this machine can run, so a pull request passes here before it merges.
    for ([_]*Step{ tools_test, check_step, test_step, stripe_test, stripe_check, packages_test }) |step| r.ci(step);
    if (r.builds_web) r.ci(kit_test) else r.ciSkip("kit-test", "the kit runs on Linux x86-64 and macOS on Apple silicon only.");
    const missing = for ([_][]const u8{ "rustup", "cargo", "protoc", "pg_ctl", "temporal" }) |program| {
        if (!r.onPath(program)) break program;
    } else null;
    if (missing) |program| r.ciSkip("durable", b.fmt("{s} is not on PATH (mise run setup:platform)", .{program})) else r.ci(durable);
    if (r.onPath("cargo") and r.onPath("npm")) r.ci(audit) else r.ciSkip("audit", "needs cargo and npm on PATH (mise run setup:ci)");
    r.top("ci-core", "Run `ci` except web/native", r.ci_steps.items);
    @import("build/web.zig").add(&r);
    r.top("ci", "Run every check this machine supports (`mise run ci` also installs the tools and reports what was left out)", r.ci_steps.items);
    const skipped = r.run(&.{ "printf", "%s", r.ci_skipped.items });
    r.top("ci-skipped", "List the checks `ci` leaves out on this machine, with the reason", &.{&skipped.step});
}
