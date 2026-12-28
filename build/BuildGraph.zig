//! The helpers build.zig and build/*.zig use to declare steps. Commands run from the
//! repository root unless a step sets another directory.
const std = @import("std");
const Build = std.Build;
const Step = Build.Step;

const BuildGraph = @This();

b: *Build,
/// tools/rook-helper.zig, built for this machine.
tool: *Step.Compile,
/// The installed pair. Only callers of `rook-helper rook` need the Roc executable.
tools: *Step,
/// `rook-helper setup`: installs the pinned compiler and caches the Roc packages
/// the sources name, each only when it is missing.
setup: *Step.Run,
is_mac: bool,
is_linux_x64: bool,
/// Linux on x86-64 or macOS on Apple silicon, which can build Rook's native web platform.
builds_web: bool,
/// What `zig build ci` runs: every check that this machine can run.
ci_steps: std.ArrayList(*Step) = .empty,
/// The steps `zig build ci` leaves out here, one "step: reason" line each.
ci_skipped: std.ArrayList(u8) = .empty,

/// The apps this build builds, by output, so steps that share one build it once.
apps: std.StringArrayHashMapUnmanaged(*Step) = .empty,

/// A top-level step that runs `steps`.
pub fn top(r: *BuildGraph, name: []const u8, description: []const u8, steps: []const *Step) void {
    const step = r.b.step(name, description);
    for (steps) |dependency| step.dependOn(dependency);
}

/// A command run from the repository root.
pub fn run(r: *BuildGraph, argv: []const []const u8) *Step.Run {
    const command = r.b.addSystemCommand(argv);
    command.setCwd(r.b.path("."));
    return command;
}

pub fn exec(r: *BuildGraph, argv: []const []const u8) *Step {
    return &r.run(argv).step;
}

/// `scripts/roc ARGS`, after setup.
pub fn roc(r: *BuildGraph, args: []const []const u8) *Step {
    const command = r.run(&.{"./scripts/roc"});
    command.addArgs(args);
    command.step.dependOn(&r.setup.step);
    return &command.step;
}

pub fn toolRun(r: *BuildGraph, args: []const []const u8) *Step.Run {
    const command = r.b.addRunArtifact(r.tool);
    command.setCwd(r.b.path("."));
    command.addArgs(args);
    return command;
}

pub fn mkdir(r: *BuildGraph, path: []const u8) *Step {
    return r.exec(&.{ "mkdir", "-p", path });
}

/// Run `steps` one after another; the result is the last of them.
pub fn chain(r: *BuildGraph, steps: []const *Step) *Step {
    _ = r;
    for (steps[1..], steps[0 .. steps.len - 1]) |step, previous| step.dependOn(previous);
    return steps[steps.len - 1];
}

pub fn after(r: *BuildGraph, step: *Step, dependency: *Step) *Step {
    _ = r;
    step.dependOn(dependency);
    return step;
}

/// Pass the installed helper so it can find its sibling Roc executable.
pub fn addToolArg(r: *BuildGraph, command: *Step.Run) void {
    command.addFileArg2(.{ .relative = .{ .base = .install_bin, .sub_path = "rook-helper" } }, .{ .make_absolute = true });
    command.step.dependOn(r.tools);
}

/// `rook-helper ARGS` from the repository root, after setup.
pub fn runTool(r: *BuildGraph, args: []const []const u8) *Step.Run {
    if (args.len > 0 and std.mem.eql(u8, args[0], "rook")) {
        const cli = Step.Run.create(r.b, "rook");
        cli.setCwd(r.b.path("."));
        cli.addFileArg(.{ .relative = .{ .base = .install_bin, .sub_path = "rook" } });
        cli.addArgs(args[1..]);
        cli.step.dependOn(r.tools);
        return cli;
    }
    const command = r.toolRun(args);
    command.step.dependOn(&r.setup.step);
    return command;
}

/// Zig serializes inherited terminal output. Keep diagnostics on failure.
pub fn captured(r: *BuildGraph) *Step.Run {
    const cmd = r.run(&.{
        "sh",       "-c",
        \\report=$("$@" 2>&1) || { status=$?; printf '%s\n' "$report" >&2; exit "$status"; }
        ,
        "rook-run",
    });
    cmd.has_side_effects = true;
    cmd.expectExitCode(0);
    return cmd;
}

/// Build the Roc app `source` into `output` (both from the repository root) with
/// its pinned packages, unless nothing it reads has changed since the last build.
pub fn buildApp(r: *BuildGraph, source: []const u8, output: []const u8, options: []const []const u8) *Step {
    if (r.apps.get(output)) |step| return step;
    const command = if (r.b.graph.environ_map.get("ROOK_PARALLEL_BUILDS") != null) parallel: {
        const run_app = r.captured();
        run_app.addArtifactArg(r.tool);
        run_app.addArgs(&.{ "build", source, output });
        run_app.step.dependOn(&r.setup.step);
        break :parallel run_app;
    } else r.runTool(&.{ "build", source, output });
    command.addArgs(options);
    command.setName(r.b.fmt("build {s}", .{output}));
    r.apps.put(r.b.allocator, output, &command.step) catch @panic("OOM");
    return &command.step;
}

/// `argv` run from `dir`, a path from the repository root.
pub fn runIn(r: *BuildGraph, dir: []const u8, argv: []const []const u8) *Step.Run {
    const command = r.b.addSystemCommand(argv);
    command.setCwd(r.b.path(dir));
    return command;
}

/// `argv` run from `dir` against a throwaway PostgreSQL cluster (`rook-helper pg`).
pub fn pg(r: *BuildGraph, dir: []const u8, argv: []const []const u8) *Step.Run {
    const command = r.runTool(&.{"pg"});
    command.setCwd(r.b.path(dir));
    command.addArgs(argv);
    return command;
}

/// Add `step` to what `zig build ci` runs.
pub fn ci(r: *BuildGraph, step: *Step) void {
    r.ci_steps.append(r.b.allocator, step) catch @panic("OOM");
}

/// Record that `zig build ci` leaves out `name` on this machine.
pub fn ciSkip(r: *BuildGraph, name: []const u8, reason: []const u8) void {
    r.ci_skipped.appendSlice(r.b.allocator, r.b.fmt("skipped {s}: {s}\n", .{ name, reason })) catch @panic("OOM");
}

/// Whether `program` is in a directory on PATH.
pub fn onPath(r: *BuildGraph, program: []const u8) bool {
    var dirs = std.mem.tokenizeScalar(u8, r.b.graph.environ_map.get("PATH") orelse "", ':');
    while (dirs.next()) |dir| {
        r.b.root.root_dir.handle.access(r.b.graph.io, r.b.pathJoin(&.{ dir, program }), .{}) catch continue;
        return true;
    }
    return false;
}

/// A step that fails with `message`.
pub fn unsupported(r: *BuildGraph, message: []const u8) *Step {
    return &r.b.addFail(message).step;
}
