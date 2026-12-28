//! Building and bundling the native web platform's hosts from the staged upstream
//! source: the Rust glue, a host archive for each shipped target and the Roc
//! platform bundle.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Dir = Io.Dir;
const Repo = @import("repo.zig");
const Regex = @import("regex.zig").Regex;
const notices = @import("notices.zig");

test {
    _ = notices;
}
const fail = Repo.fail;
const oom = Repo.oom;

/// A target Rook's platform ships. Any machine that builds the platform can
/// build every one: C dependencies cross-compile with `zig cc`.
pub const Target = struct {
    /// Roc's name, as in platform/main.roc.
    roc: []const u8,
    rust: []const u8,
    /// Rust's name in the variables cc-rs reads, such as CC_x86_64_unknown_linux_musl.
    cc_key: []const u8,
    /// macOS 11 is the oldest release Rust and Roc build Apple silicon programs for.
    zig: []const u8,
    /// How llvm-strip drops what linking does not need. `--strip-unneeded` is
    /// for ELF only, and Roc 0.1.0 crashes on a Mach-O archive stripped with
    /// `-x`, so the macOS one loses only its debug data.
    strip: []const u8,
};

pub const shipped = [_]Target{
    .{ .roc = "x64musl", .rust = "x86_64-unknown-linux-musl", .cc_key = "x86_64_unknown_linux_musl", .zig = "x86_64-linux-musl", .strip = "--strip-unneeded" },
    .{ .roc = "arm64mac", .rust = "aarch64-apple-darwin", .cc_key = "aarch64_apple_darwin", .zig = "aarch64-macos.11.0", .strip = "-S" },
};

/// The shipped target this machine runs, or null where the platform does not build.
pub const native: ?Target = switch (builtin.os.tag) {
    .linux => if (builtin.cpu.arch == .x86_64) shipped[0] else null,
    .macos => if (builtin.cpu.arch == .aarch64) shipped[1] else null,
    else => null,
};

fn isShipped(roc_target: []const u8) bool {
    for (shipped) |target| if (std.mem.eql(u8, target.roc, roc_target)) return true;
    return false;
}

/// Every target upstream's platform/main.roc declares, with its link inputs.
/// A bundle of one target still needs the others' files to exist.
const target_inputs = [_]struct { []const u8, []const []const u8 }{
    .{ "x64mac", &.{"libhost.a"} },
    .{ "arm64mac", &.{"libhost.a"} },
    .{ "x64musl", &.{ "rcrt1.o", "libhost.a", "libunwind.a", "libc.a" } },
    .{ "arm64musl", &.{ "rcrt1.o", "libhost.a", "libunwind.a", "libc.a" } },
    .{ "x64win", &.{ "host.lib", "windows_support.lib" } },
};

/// Roc's default limit on a package's unpacked size.
const max_platform_bytes = 100 * 1024 * 1024;

fn join(repo: Repo, parts: []const []const u8) []const u8 {
    return std.fs.path.join(repo.arena, parts) catch oom();
}

fn capture(repo: Repo, argv: []const []const u8, cwd: ?[]const u8) std.process.RunResult {
    return std.process.run(repo.arena, repo.io, .{
        .argv = argv,
        .cwd = if (cwd) |dir| .{ .path = dir } else .inherit,
        .environ_map = repo.environ,
    }) catch |err| fail("Cannot run {s}: {t}", .{ argv[0], err });
}

fn succeeded(result: std.process.RunResult) bool {
    return result.term == .exited and result.term.exited == 0;
}

// The Rust glue

/// Regenerate upstream's src/roc_platform_abi.rs from platform/main.roc with
/// the pinned Roc nightly (ROC) and its RustGlue.roc (ROC_GLUE_SPEC, or ROC_SRC).
pub fn glue(repo: Repo, upstream: []const u8) void {
    const rooted = struct {
        fn f(r: Repo, base: []const u8, value: []const u8) []const u8 {
            return std.fs.path.resolve(r.arena, &.{ base, value }) catch oom();
        }
    }.f;
    const wanted = repo.environ.get("ROC") orelse "roc";
    const roc = repo.which(wanted) orelse if (repo.exists(rooted(repo, upstream, wanted))) rooted(repo, upstream, wanted) else fail("Could not find roc executable '{s}'. Set ROC=/path/to/roc.", .{wanted});

    const tag = std.mem.trim(u8, repo.readFile(join(repo, &.{ upstream, ".roc-version" }), 1024) orelse fail("Missing {s}/.roc-version", .{upstream}), " \n");
    const revision = nightlyRevision(tag) orelse fail("Invalid Roc nightly tag in .roc-version: '{s}'", .{tag});
    const version = capture(repo, &.{ roc, "version" }, null);
    if (!succeeded(version)) fail("{s} version failed", .{roc});
    if (std.mem.indexOf(u8, version.stdout, revision) == null and std.mem.indexOf(u8, version.stderr, revision) == null)
        fail("Rust glue must be generated with the pinned Roc compiler {s}, but `roc version` reported:\n{s}", .{ tag, std.mem.trim(u8, version.stdout, " \n") });

    var candidates: std.ArrayList([]const u8) = .empty;
    if (repo.environ.get("ROC_GLUE_SPEC") orelse repo.environ.get("ROC_RUST_GLUE")) |explicit| {
        const spec = rooted(repo, upstream, explicit);
        if (!repo.exists(spec)) fail("Rust glue spec not found: {s}", .{spec});
        candidates.append(repo.arena, spec) catch oom();
    }
    if (repo.environ.get("ROC_SRC")) |source| candidates.append(repo.arena, join(repo, &.{ rooted(repo, upstream, source), "src/glue/src/RustGlue.roc" })) catch oom();
    const bin = std.fs.path.dirname(std.Io.Dir.cwd().realPathFileAlloc(repo.io, roc, repo.arena) catch roc) orelse ".";
    candidates.append(repo.arena, join(repo, &.{ bin, "..", "src/glue/src/RustGlue.roc" })) catch oom();
    const spec = for (candidates.items) |candidate| {
        if (repo.exists(candidate)) break candidate;
    } else fail("Could not find RustGlue.roc. Set ROC_SRC=/path/to/roc or ROC_GLUE_SPEC=/path/to/RustGlue.roc.", .{});

    std.debug.print("Using roc: {s}\nUsing glue spec: {s}\n", .{ roc, spec });
    const ran = std.process.spawn(repo.io, .{ .argv = &.{ roc, "glue", "--no-cache", spec, "src", "platform/main.roc" }, .cwd = .{ .path = upstream }, .environ_map = repo.environ }) catch |err| fail("Cannot run {s}: {t}", .{ roc, err });
    var child = ran;
    const term = child.wait(repo.io) catch |err| fail("roc glue failed: {t}", .{err});
    if (term != .exited or term.exited != 0)
        fail("Glue generation failed.\nUse matching Roc and RustGlue.roc revisions; {s} is the pinned compiler.", .{tag});
}

/// The commit of a `nightly-YYYY-MM-DD-abcdef1` tag (the month may be a name).
fn nightlyRevision(tag: []const u8) ?[]const u8 {
    var parts = std.mem.splitScalar(u8, tag, '-');
    if (!std.mem.eql(u8, parts.next() orelse return null, "nightly")) return null;
    const year = parts.next() orelse return null;
    const month = parts.next() orelse return null;
    const day = parts.next() orelse return null;
    const revision = parts.next() orelse return null;
    if (parts.next() != null) return null;
    const digits = struct {
        fn f(text: []const u8, n: usize) bool {
            if (text.len != n) return false;
            for (text) |c| if (!std.ascii.isDigit(c)) return false;
            return true;
        }
    }.f;
    const named = month.len > 0 and for (month) |c| {
        if (!std.ascii.isAlphabetic(c)) break false;
    } else true;
    if (!digits(year, 4) or !(named or digits(month, 2)) or !digits(day, 2) or revision.len != 7) return null;
    for (revision) |c| if (!std.ascii.isDigit(c) and !(c >= 'a' and c <= 'f')) return null;
    return revision;
}

// The host

/// Build `target`'s host archive into platform/targets/TARGET/libhost.a,
/// stripped of what linking doesn't need. C dependencies compile with `zig
/// cc` when Zig is on PATH.
pub fn build(repo: Repo, upstream: []const u8, target: Target) void {
    std.debug.print("Building for {s} ({s})...\n", .{ target.roc, target.rust });

    var environ = repo.environ.clone(repo.arena) catch oom();
    if (repo.which("zig") != null) {
        const self = std.process.executablePathAlloc(repo.io, repo.arena) catch |err| fail("Cannot find the repository build process path: {t}", .{err});
        const ar = llvmTool(repo, upstream, "llvm-ar");
        for ([_][2][]const u8{
            .{ "CC", linkTool(repo, upstream, "zig-cc", self) },
            // openssl-src runs the first word of AR and RANLIB, so each names one
            // program. The system's cannot read the other system's objects; LLVM's
            // archiver reads both, and is ranlib when run under that name.
            .{ "AR", ar },
            .{ "RANLIB", linkTool(repo, upstream, "llvm-ranlib", ar) },
            .{ "CFLAGS", "-Wno-error" },
        }) |pair| environ.put(std.fmt.allocPrint(repo.arena, "{s}_{s}", .{ pair[0], target.cc_key }) catch oom(), pair[1]) catch oom();
        environ.put("ZIG_CC_TARGET", target.zig) catch oom();
        std.debug.print("  (using zig cc for {s})\n", .{target.rust});
    } else {
        std.debug.print("  (zig was not found; {s} needs a C compiler for it)\n", .{target.rust});
    }
    var child = std.process.spawn(repo.io, .{
        .argv = &.{ repo.onPath("cargo"), "build", "--locked", "--release", "--lib", "--target", target.rust },
        .cwd = .{ .path = upstream },
        .environ_map = &environ,
    }) catch |err| fail("Cannot run cargo: {t}", .{err});
    const term = child.wait(repo.io) catch |err| fail("cargo failed: {t}", .{err});
    if (term != .exited or term.exited != 0) fail("cargo build failed: {f}", .{term});

    const destination = join(repo, &.{ upstream, "platform", "targets", target.roc, "libhost.a" });
    Dir.copyFileAbsolute(join(repo, &.{ upstream, "target", target.rust, "release", "libhost.a" }), destination, repo.io, .{ .make_path = true }) catch |err| fail("Cannot copy libhost.a: {t}", .{err});
    const before = size(repo, destination);
    // Keep every symbol a relocation references while dropping debug data and
    // unused archive symbols, so the bundle stays under Roc's size limit.
    repo.exec(&.{ llvmTool(repo, upstream, "llvm-strip"), target.strip, destination }, upstream);
    std.debug.print("  -> {s}\nStripped {s} libhost.a: {d} -> {d} bytes\n", .{ destination, target.roc, before, size(repo, destination) });
}

/// target/NAME in the staged source, a link to `program`.
fn linkTool(repo: Repo, upstream: []const u8, name: []const u8, program: []const u8) []const u8 {
    const link = join(repo, &.{ upstream, "target", name });
    Dir.cwd().createDirPath(repo.io, std.fs.path.dirname(link).?) catch |err| fail("Cannot create {s}: {t}", .{ link, err });
    Dir.cwd().deleteFile(repo.io, link) catch {};
    Dir.cwd().symLink(repo.io, program, link, .{}) catch |err| fail("Cannot link {s}: {t}", .{ link, err });
    return link;
}

fn size(repo: Repo, path: []const u8) u64 {
    const stat = Dir.cwd().statFile(repo.io, path, .{}) catch |err| fail("Cannot read {s}: {t}", .{ path, err });
    return stat.size;
}

/// An LLVM tool on PATH or in the toolchain's llvm-tools component.
fn llvmTool(repo: Repo, upstream: []const u8, name: []const u8) []const u8 {
    if (repo.which(name)) |path| return path;
    const sysroot = capture(repo, &.{ repo.onPath("rustc"), "--print", "sysroot" }, upstream);
    const version = capture(repo, &.{ repo.onPath("rustc"), "-vV" }, upstream);
    var lines = std.mem.splitScalar(u8, version.stdout, '\n');
    const host = while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "host: ")) break line["host: ".len..];
    } else fail("rustc -vV printed no host", .{});
    const path = join(repo, &.{ std.mem.trim(u8, sysroot.stdout, " \n"), "lib", "rustlib", host, "bin", name });
    if (!repo.exists(path)) fail("{s} was not found; install it with `rustup component add llvm-tools-preview`", .{name});
    return path;
}

/// The private build task also runs as `zig-cc` to invoke Zig's C compiler
/// as Cargo's cross compiler. cc-rs passes Rust's target triple, which Zig
/// does not understand, so this gives Zig ZIG_CC_TARGET's instead, and turns
/// off the debug info zig cc emits by default unless cc-rs asks for it.
pub fn zigCc(init: std.process.Init, args: []const []const u8) noreturn {
    const arena = init.arena.allocator();
    const target = init.environ_map.get("ZIG_CC_TARGET") orelse fail("ZIG_CC_TARGET must be set", .{});
    var argv: std.ArrayList([]const u8) = .empty;
    argv.appendSlice(arena, &.{ init.environ_map.get("ZIG") orelse "zig", "cc", "-target", target }) catch oom();
    var kept: std.ArrayList([]const u8) = .empty;
    var skip = false;
    var debug = false;
    for (args) |arg| {
        if (skip) {
            skip = false;
        } else if (std.mem.eql(u8, arg, "-target")) {
            skip = true;
        } else if (!std.mem.startsWith(u8, arg, "--target=")) {
            kept.append(arena, arg) catch oom();
            debug = debug or std.mem.startsWith(u8, arg, "-g");
        }
    }
    if (!debug) argv.append(arena, "-g0") catch oom();
    argv.appendSlice(arena, kept.items) catch oom();
    const err = std.process.replace(init.io, .{ .argv = argv.items });
    fail("Cannot run {s}: {t}", .{ argv.items[0], err });
}

// The bundle

/// Bundle the platform for every shipped target into `output` with `roc`: the
/// platform's .roc files, the targets' link inputs and the license notices.
pub fn bundle(repo: Repo, upstream: []const u8, output: []const u8, roc: []const u8) void {
    const platform = join(repo, &.{ upstream, "platform" });
    checkManifest(repo, platform);
    Dir.cwd().createDirPath(repo.io, output) catch |err| fail("Cannot create {s}: {t}", .{ output, err });

    var files: std.ArrayList([]const u8) = .empty;
    var dir = Dir.cwd().openDir(repo.io, platform, .{ .iterate = true }) catch |err| fail("Cannot open {s}: {t}", .{ platform, err });
    var entries = dir.iterate();
    while (entries.next(repo.io) catch null) |entry| {
        if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".roc")) files.append(repo.arena, repo.arena.dupe(u8, entry.name) catch oom()) catch oom();
    }
    dir.close(repo.io);
    std.mem.sort([]const u8, files.items, {}, struct {
        fn f(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.f);
    for (target_inputs) |t| {
        if (!isShipped(t[0])) continue;
        for (t[1]) |name| {
            const relative = join(repo, &.{ "targets", t[0], name });
            if (!repo.exists(join(repo, &.{ platform, relative }))) fail("Missing release target input: {s}", .{relative});
            files.append(repo.arena, relative) catch oom();
        }
    }

    const sysroot = std.mem.trim(u8, capture(repo, &.{ repo.onPath("rustc"), "--print", "sysroot" }, upstream).stdout, " \n");
    const rust_licenses = join(repo, &.{ sysroot, "share", "doc", "rust", "COPYRIGHT-library.html" });
    if (!repo.exists(rust_licenses)) fail("Rust standard library notices are missing; install them with `rustup component add rust-docs`", .{});
    const licenses = [_][2][]const u8{
        .{ "LICENSE", join(repo, &.{ upstream, "LICENSE" }) },
        .{ "ROOK_LICENSE", join(repo, &.{ upstream, "ROOK_LICENSE" }) },
        .{ "THIRD_PARTY_LICENSES.md", join(repo, &.{ upstream, "THIRD_PARTY_LICENSES.md" }) },
        .{ notices.rust_library_licenses, rust_licenses },
    };

    var total: u64 = 0;
    for (files.items) |name| total += size(repo, join(repo, &.{ platform, name }));
    for (licenses) |license| total += size(repo, license[1]);
    if (total > max_platform_bytes) fail("Platform inputs exceed Roc's 100 MiB package limit: {d} bytes", .{total});
    std.debug.print("Bundling {d} files ({d} bytes unpacked)\n", .{ files.items.len + licenses.len, total });

    // `roc bundle` wants every declared target's inputs to exist; the others
    // get empty placeholders, which are not bundled. The license files sit
    // beside main.roc only for the bundle.
    var created: std.ArrayList([]const u8) = .empty;
    for (target_inputs) |t| {
        if (isShipped(t[0])) continue;
        const target_dir = join(repo, &.{ platform, "targets", t[0] });
        if (!repo.exists(target_dir)) {
            Dir.cwd().createDirPath(repo.io, target_dir) catch |err| fail("Cannot create {s}: {t}", .{ target_dir, err });
            created.append(repo.arena, target_dir) catch oom();
        }
        for (t[1]) |name| {
            const path = join(repo, &.{ target_dir, name });
            if (repo.exists(path)) continue;
            Dir.cwd().writeFile(repo.io, .{ .sub_path = path, .data = "" }) catch |err| fail("Cannot create {s}: {t}", .{ path, err });
            created.append(repo.arena, path) catch oom();
        }
    }
    var backups: [licenses.len]?[]const u8 = undefined;
    for (licenses, 0..) |license, i| {
        const destination = join(repo, &.{ platform, license[0] });
        backups[i] = Dir.cwd().readFileAlloc(repo.io, destination, repo.arena, .unlimited) catch null;
        Dir.copyFileAbsolute(license[1], destination, repo.io, .{}) catch |err| fail("Cannot copy {s}: {t}", .{ license[1], err });
    }

    var argv: std.ArrayList([]const u8) = .empty;
    argv.appendSlice(repo.arena, &.{ roc, "bundle" }) catch oom();
    argv.appendSlice(repo.arena, files.items) catch oom();
    for (licenses) |license| argv.append(repo.arena, license[0]) catch oom();
    argv.appendSlice(repo.arena, &.{ "--output-dir", output }) catch oom();
    const status: ?std.process.Child.Term = status: {
        var child = std.process.spawn(repo.io, .{ .argv = argv.items, .cwd = .{ .path = platform }, .environ_map = repo.environ }) catch break :status null;
        break :status child.wait(repo.io) catch null;
    };

    for (licenses, 0..) |license, i| {
        const destination = join(repo, &.{ platform, license[0] });
        if (backups[i]) |bytes| {
            Dir.cwd().writeFile(repo.io, .{ .sub_path = destination, .data = bytes }) catch {};
        } else Dir.cwd().deleteFile(repo.io, destination) catch {};
    }
    var i = created.items.len;
    while (i > 0) {
        i -= 1;
        Dir.cwd().deleteFile(repo.io, created.items[i]) catch Dir.cwd().deleteDir(repo.io, created.items[i]) catch {};
    }
    const term = status orelse fail("Cannot run {s} bundle", .{roc});
    if (term != .exited or term.exited != 0) fail("roc bundle failed: {f}", .{term});
}

/// The targets and inputs platform/main.roc declares must be the ones above.
fn checkManifest(repo: Repo, platform: []const u8) void {
    const source = repo.readFile(join(repo, &.{ platform, "main.roc" }), 1 << 20) orelse fail("Cannot read {s}/main.roc", .{platform});
    const entry = Regex.compile(repo.arena, "^\\s*([a-zA-Z0-9_]+):\\s*\\{\\s*inputs:\\s*\\[(.*?)\\]\\s*\\},?\\s*$", .{ .multiline = true }) catch unreachable;
    const quoted = Regex.compile(repo.arena, "\"([^\"]+)\"", .{}) catch unreachable;
    var declared: usize = 0;
    for (entry.all(repo.arena, source) catch oom()) |m| {
        const name = m.group(1).?;
        const expected = for (target_inputs) |t| {
            if (std.mem.eql(u8, t[0], name)) break t[1];
        } else fail("platform/main.roc declares target {s}, which the bundler does not know", .{name});
        const found = quoted.all(repo.arena, m.group(2).?) catch oom();
        const same = found.len == expected.len and for (found, expected) |f, e| {
            if (!std.mem.eql(u8, f.group(1).?, e)) break false;
        } else true;
        if (!same) fail("Release target manifest is out of sync with platform/main.roc for {s}", .{name});
        declared += 1;
    }
    if (declared != target_inputs.len) fail("Release target manifest is out of sync with platform/main.roc: {d} targets declared", .{declared});
}

test "every shipped target is one the platform declares and notices cover" {
    for (shipped) |target| {
        for (target_inputs) |t| {
            if (std.mem.eql(u8, t[0], target.roc)) break;
        } else return error.Undeclared;
        for (notices.rust_targets) |t| {
            if (std.mem.eql(u8, t[0], target.roc)) break try std.testing.expectEqualStrings(t[1], target.rust);
        } else return error.WithoutNotices;
    }
}

test "nightly tags name their commit" {
    try std.testing.expectEqualStrings("f25da45", nightlyRevision("nightly-2026-11-15-f25da45").?);
    try std.testing.expectEqualStrings("f25da45", nightlyRevision("nightly-2026-November-15-f25da45").?);
    try std.testing.expect(nightlyRevision("nightly-2026-11-15-F25DA45") == null);
    try std.testing.expect(nightlyRevision("0.1.0") == null);
}
