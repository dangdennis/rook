//! The steps of platforms/web, added by build.zig.
//!
//! The native Rook web platform built from source, and the checks of the
//! "Rook native PostgreSQL" and "Rook native platform package" workflows. Each
//! variant is staged as a worktree of HEAD under .cache/web/ by `zig build repo --
//! web-prepare --replace`, which keeps the previous stage's Cargo builds, so a
//! rerun recompiles only what changed. Rook's own steps then run inside the
//! stage with `zig build`, against the host prepared there.
//!
//! Linux x86-64 or macOS on Apple silicon; the DBOS and Temporal variants are
//! Linux only. Needs rustup, git, curl, tar, openssl, and the
//! PostgreSQL and Temporal tools Rook's steps use.
const std = @import("std");
const BuildGraph = @import("BuildGraph.zig");
const Step = std.Build.Step;

const Variant = enum {
    postgres,
    dbos,
    temporal,
    package,

    fn stage(variant: Variant) []const u8 {
        return switch (variant) {
            .postgres => ".cache/web/stage",
            .dbos => ".cache/web/stage-dbos",
            .temporal => ".cache/web/stage-temporal",
            .package => ".cache/web/stage-package",
        };
    }

    fn flags(variant: Variant) []const []const u8 {
        return switch (variant) {
            .postgres, .package => &.{},
            .dbos => &.{"--dbos"},
            .temporal => &.{"--temporal"},
        };
    }
};

const bundle = ".cache/web/bundle";
const results = ".cache/web/results";

const steps = [_]struct { []const u8, []const u8 }{
    .{ "web/toolchain", "Install the Roc nightly (.tools/roc-nightly) and Rust toolchain (rustup) the native web platform builds with" },
    .{ "web/prepare", "Stage HEAD in .cache/web/stage with the native web platform built from source, and run its Rust tests" },
    .{ "web/native-postgres", "CI's native postgres job: Rook's tests, jobs worked in the server, native pool TLS, PostgreSQL and DBOS on the native host" },
    .{ "web/native-bench", "Benchmark Rook on the native PostgreSQL pool into .cache/web/results (CI's native postgres job's benchmarks)" },
    .{ "web/native-dbos", "CI's native dbos job: the Rust DBOS SDK effects, the worker, and recovery after a crash" },
    .{ "web/native-temporal", "CI's native temporal job: native Temporal replay and service DNS over TLS" },
    .{ "web/package", "Bundle the native web platform for Linux x86-64 and macOS on Apple silicon with build.json and SHA256SUMS into .cache/web/bundle" },
    .{ "web/package-verify", "Package, then build and run an external app on the bundle against PostgreSQL over TLS" },
    .{ "web/native", "Every native web platform check, one variant after another (what ci runs)" },
    .{ "web/verify-bundle", "Verify an existing web platform bundle over PostgreSQL TLS (pass its directory after --)" },
};

pub fn add(r: *BuildGraph) void {
    if (!r.builds_web) {
        const reason = "the native web platform builds on Linux x86-64 and macOS on Apple silicon only.";
        const fail = r.unsupported(reason);
        r.ciSkip("web/native", reason);
        for (steps) |step| r.top(step[0], step[1], &.{fail});
        return;
    }
    const variant_reason = "the DBOS and Temporal variants of the native web platform build on Linux x86-64 only.";
    const linux_only = if (r.is_linux_x64) null else r.unsupported(variant_reason);
    if (linux_only != null) for ([_][]const u8{ "web/native-dbos", "web/native-temporal" }) |name| r.ciSkip(name, variant_reason);
    const toolchain = &r.runTool(&.{"web-toolchain"}).step;
    r.top(steps[0][0], steps[0][1], &.{toolchain});
    r.top(steps[1][0], steps[1][1], &.{prepare(r, toolchain, .postgres)});
    r.top(steps[2][0], steps[2][1], &.{nativePostgres(r, toolchain)});
    r.top(steps[3][0], steps[3][1], &.{nativeBench(r, toolchain)});
    r.top(steps[4][0], steps[4][1], &.{linux_only orelse nativeDbos(r, toolchain, null)});
    r.top(steps[5][0], steps[5][1], &.{linux_only orelse nativeTemporal(r, toolchain, null)});
    const standalone = package(r, prepare(r, toolchain, .package), .package);
    r.top(steps[6][0], steps[6][1], &.{standalone});
    r.top(steps[7][0], steps[7][1], &.{packageVerify(r, standalone)});

    // One variant at a time: each builds the host with every core, and Rook's
    // timing-sensitive checks should not run beside another variant's build.
    const postgres = nativePostgres(r, toolchain);
    // The CLI test driver is independent of the web host in each worktree.
    const harness = stagePath(r, .postgres, ".build/rook-tests");
    const variants = if (r.is_linux_x64) nativeTemporal(r, nativeDbos(r, postgres, harness), harness) else postgres;
    const all = packageVerify(r, package(r, variants, .postgres));
    r.top(steps[8][0], steps[8][1], &.{all});
    r.ci(all);
    r.top(steps[9][0], steps[9][1], &.{packageVerify(r, null)});
}

/// CI's "Native postgres" job, without its benchmarks.
fn nativePostgres(r: *BuildGraph, toolchain: *Step) *Step {
    const live_pool = inStage(r, .postgres, "platforms/web/upstream", &.{ "pg-tls", "cargo", "test", "--locked", "--lib", "postgres::tests::live_pool", "--", "--ignored" });
    return r.chain(&.{
        prepare(r, toolchain, .postgres),
        &r.runTool(&.{ "web-outbound-cleanup", Variant.postgres.stage() }).step,
        zigBuild(r, .postgres, "rook/test"),
        zigBuild(r, .postgres, "rook/test-jobs"),
        &live_pool.step,
        zigBuild(r, .postgres, "rook/test-postgres"),
        zigBuild(r, .postgres, "rook/test-dbos"),
    });
}

/// The benchmarks of CI's "Native postgres" job, written where its artifact came from.
fn nativeBench(r: *BuildGraph, toolchain: *Step) *Step {
    const chapters = r.runIn(".", &.{ "sh", "-c", "mkdir -p \"$2\" && cd \"$3\" && \"$1\" build rook/bench-chapters > \"$2/chapters-native.jsonl\"", "sh", r.b.graph.zig_exe, fromRoot(r, results), stagePath(r, .postgres, ".") });
    const all = zigBuildRun(r, .postgres, "rook/bench-all");
    all.setEnvironmentVariable("ROOK_BENCH_N", "500");
    return r.chain(&.{
        prepare(r, toolchain, .postgres),
        &chapters.step,
        &all.step,
        r.exec(&.{ "cp", stagePath(r, .postgres, ".build/bench-all.json"), r.b.fmt("{s}/native.json", .{results}) }),
    });
}

/// CI's "Native dbos" job.
fn nativeDbos(r: *BuildGraph, toolchain: *Step, harness: ?[]const u8) *Step {
    const probe = stagePath(r, .dbos, ".build/dbos-sdk-probe");
    const worker = stagePath(r, .dbos, "platforms/web/upstream/target/debug/examples/rook_dbos_worker");
    const verify = inStage(r, .dbos, "platforms/web/upstream", &.{ "pg-tls", fromRoot(r, "dist/web-tests"), "dbos", probe, worker });
    // Not in the chain: every caller shares this step, so an order given here would
    // make `web/native-dbos` wait for all of `web/native`.
    verify.step.dependOn(r.buildApp("platforms/web/tests/main.roc", "dist/web-tests", &.{}));
    return r.chain(&.{
        prepare(r, toolchain, .dbos),
        &inStage(r, .dbos, ".", &.{"setup"}).step,
        &inStage(r, .dbos, ".", &.{ "build", "examples/dbos-sdk/main.roc", ".build/dbos-sdk-probe", "--opt=speed" }).step,
        stagedTest(r, .dbos, "rook/test-dbos-contract", harness),
        zigBuild(r, .dbos, "rook/dbos-worker-test"),
        &verify.step,
    });
}

/// CI's "Native temporal" job.
fn nativeTemporal(r: *BuildGraph, toolchain: *Step, harness: ?[]const u8) *Step {
    return r.chain(&.{
        prepare(r, toolchain, .temporal),
        stagedTest(r, .temporal, "rook/test-temporal", harness),
        stagedTest(r, .temporal, "rook/test-temporal-tls", harness),
    });
}

fn package(r: *BuildGraph, ready: *Step, variant: Variant) *Step {
    return r.chain(&.{
        ready,
        r.exec(&.{ "rm", "-rf", bundle }),
        &r.runTool(&.{ "web-package", variant.stage(), bundle }).step,
    });
}

fn packageVerify(r: *BuildGraph, packaged: ?*Step) *Step {
    const verify = r.runTool(&.{"pg-tls"});
    r.addToolArg(verify);
    verify.addArg("web-package-verify");
    if (packaged) |step| {
        verify.addArg(bundle);
        verify.step.dependOn(step);
    } else {
        verify.addPassthruArgs();
    }
    return &verify.step;
}

/// `zig build repo -- web-prepare --replace` for `variant`, with the pinned nightly unless
/// ROC_SRC or ROC_GLUE_SPEC names another glue source.
fn prepare(r: *BuildGraph, toolchain: *Step, variant: Variant) *Step {
    const command = r.runTool(&.{ "web-prepare", "--replace", variant.stage() });
    command.addArgs(variant.flags());
    const environ = &r.b.graph.environ_map;
    if (environ.get("ROC_SRC") == null and environ.get("ROC_GLUE_SPEC") == null) {
        command.setEnvironmentVariable("ROC", fromRoot(r, ".tools/roc-nightly/roc"));
        command.setEnvironmentVariable("ROC_SRC", fromRoot(r, ".tools/roc-nightly/source"));
    }
    command.setName(r.b.fmt("web-prepare {s}", .{variant.stage()}));
    return r.after(&command.step, toolchain);
}

/// `zig build STEP` with the stage's own build.zig. From the stage's root: Zig
/// 0.17 rejects build.zig's project imports when a fresh cache is built from a
/// subdirectory.
fn zigBuild(r: *BuildGraph, variant: Variant, step: []const u8) *Step {
    return &zigBuildRun(r, variant, step).step;
}

fn stagedTest(r: *BuildGraph, variant: Variant, step: []const u8, harness: ?[]const u8) *Step {
    const command = zigBuildRun(r, variant, step);
    if (harness) |path| command.addArg(r.b.fmt("-Drook-test-driver={s}", .{path}));
    return &command.step;
}

fn zigBuildRun(r: *BuildGraph, variant: Variant, step: []const u8) *Step.Run {
    const command = r.b.addSystemCommand(&.{ r.b.graph.zig_exe, "build", step });
    if (r.b.graph.environ_map.get("ROOK_PARALLEL_BUILDS") != null) command.addArg("-j4");
    command.setCwd(r.b.path(variant.stage()));
    command.setName(r.b.fmt("{s} in {s}", .{ step, variant.stage() }));
    return command;
}

/// `rook ARGS` from `dir` in the stage.
fn inStage(r: *BuildGraph, variant: Variant, dir: []const u8, args: []const []const u8) *Step.Run {
    const command = r.runTool(args);
    command.setCwd(r.b.path(r.b.pathJoin(&.{ variant.stage(), dir })));
    return command;
}

/// The absolute path of `sub` in the stage of `variant`.
fn stagePath(r: *BuildGraph, variant: Variant, sub: []const u8) []const u8 {
    return fromRoot(r, r.b.pathJoin(&.{ variant.stage(), sub }));
}

/// The absolute path of `sub`, a path from the repository root.
fn fromRoot(r: *BuildGraph, sub: []const u8) []const u8 {
    return r.b.pathJoin(&.{ r.b.root.root_dir.path orelse ".", r.b.root.sub_path, sub });
}
