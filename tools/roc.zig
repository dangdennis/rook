//! Run the pinned compiler on an app with its pinned packages, and build apps
//! only when something they read has changed.
//!
//! Packages come from SHA-256-pinned release archives, unpacked once into the
//! compiler's own cache (.cache/roc/packages) and passed to the compiler with
//! --replace-dep. The Rook web platform comes from the archive cached in
//! platforms/web/dist (or its release), or from a host prepared in
//! place by `zig build web/prepare`.
const std = @import("std");
const builtin = @import("builtin");
const Repo = @import("repo.zig");
const host = @import("host.zig");
const packages = @import("packages.zig");
const fail = Repo.fail;
const oom = Repo.oom;

const Package = struct { url: []const u8, sha256: []const u8 };

const http: Package = .{
    .url = "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
    .sha256 = "e9efaa950e72f6f76cdf6eaf00424572fa69b04ba612732357ac0453678f02b4",
};
const basic_cli: Package = .{
    .url = "https://github.com/roc-lang/basic-cli/releases/download/0.29.0/9WyaGWRAjfxQYBS6Q1BkXR3F1mauDvLUzQDaQmLVAWWC.tar.zst",
    .sha256 = "56fe75a1fa52bc45427231ccf098ee877483db6b31c77101482f6d67797d55aa",
};

/// platforms/web/package.json: the Rook web platform release apps pin.
const Release = struct { repository: []const u8, tag: []const u8, asset: []const u8, sha256: []const u8, targets: []const []const u8 };

/// `zig build repo -- roc COMMAND SOURCE [OPTIONS...]`: replace this process with the compiler.
pub fn run(repo: Repo, command: []const u8, source: []const u8, options: []const []const u8) noreturn {
    const err = std.process.replace(repo.io, .{ .argv = commandLine(repo, command, source, options), .environ_map = repo.environ });
    fail("Cannot run the compiler: {t}", .{err});
}

/// The pinned compiler's command line for `roc COMMAND SOURCE OPTIONS...`.
pub fn commandLine(repo: Repo, command: []const u8, source: []const u8, options: []const []const u8) []const []const u8 {
    var args: std.ArrayList([]const u8) = .empty;
    args.appendSlice(repo.arena, &.{ repo.compiler(), command, source }) catch oom();
    // fmt reads no packages and rejects --replace-dep.
    if (!std.mem.eql(u8, command, "fmt")) {
        const deps = overrides(repo, repo.absolute(source), targetOption(options), !std.mem.eql(u8, command, "check"));
        args.appendSlice(repo.arena, deps.args) catch oom();
    }
    args.appendSlice(repo.arena, options) catch oom();
    return args.items;
}

/// `zig build repo -- build SOURCE OUTPUT [OPTIONS...]`: `roc build`, skipped when OUTPUT was
/// built from the same compiler, options, packages and sources.
pub fn build(repo: Repo, source: []const u8, output: []const u8, options: []const []const u8) void {
    tryBuild(repo, source, output, options) catch fail("Cannot build {s}", .{source});
}

/// `build`, reporting a compiler failure instead of exiting.
pub fn tryBuild(repo: Repo, source: []const u8, output: []const u8, options: []const []const u8) error{BuildFailed}!void {
    const app = repo.absolute(source);
    const binary = repo.absolute(output);
    const parent = std.fs.path.dirname(binary) orelse fail("Bad output path {s}", .{output});
    std.Io.Dir.cwd().createDirPath(repo.io, parent) catch |err| fail("Cannot create {s}: {t}", .{ parent, err });
    const held = repo.lock(concat(repo, binary, ".lock"));
    defer repo.unlock(held);

    const compiler = repo.compiler();
    const deps = overrides(repo, app, targetOption(options), true);
    const key = buildKey(repo, compiler, app, deps.args, options, deps.graph);
    const stamp = concat(repo, binary, ".sha256");
    if (repo.exists(binary)) if (repo.readFile(stamp, 128)) |old| if (std.mem.eql(u8, old, &key)) return;

    const scratch = Repo.Scratch.create(repo, parent);
    defer scratch.remove(repo);
    const result = std.fs.path.join(repo.arena, &.{ scratch.path, std.fs.path.basename(binary) }) catch oom();
    var args: std.ArrayList([]const u8) = .empty;
    args.appendSlice(repo.arena, &.{ compiler, "build", app, concat(repo, "--output=", result) }) catch oom();
    args.appendSlice(repo.arena, deps.args) catch oom();
    args.appendSlice(repo.arena, options) catch oom();
    // The compiler's report goes to stderr, keeping stdout for what the caller prints.
    if (!repo.succeeds(args.items, null, .{ .file = std.Io.File.stderr() })) return error.BuildFailed;
    std.Io.Dir.renameAbsolute(result, binary, repo.io) catch |err| fail("Cannot move {s} into place: {t}", .{ binary, err });
    const new_stamp = std.fs.path.join(repo.arena, &.{ scratch.path, "key" }) catch oom();
    std.Io.Dir.cwd().writeFile(repo.io, .{ .sub_path = new_stamp, .data = &key }) catch |err| fail("Cannot write {s}: {t}", .{ stamp, err });
    std.Io.Dir.renameAbsolute(new_stamp, stamp, repo.io) catch |err| fail("Cannot write {s}: {t}", .{ stamp, err });
}

/// `zig build repo -- platform`: unpack the pinned Rook web platform and print its main.roc.
pub fn platform(repo: Repo) void {
    const directory = nativePackage(repo, release(repo) orelse fail("Missing platforms/web/package.json", .{}));
    repo.out(std.fmt.allocPrint(repo.arena, "{s}\n", .{std.fs.path.join(repo.arena, &.{ directory, "main.roc" }) catch oom()}) catch oom());
}

const Overrides = struct {
    args: []const []const u8,
    /// `roc deps` output for the app with `args`.
    graph: []const u8,
};

/// The --replace-dep arguments for the app at the absolute path `app`.
fn overrides(repo: Repo, app: []const u8, target: ?[]const u8, linking: bool) Overrides {
    const text = repo.readFile(app, 16 << 20) orelse fail("Cannot read {s}", .{app});
    const header = appHeader(repo, text);
    const manifest = platformOf(header);
    var args: std.ArrayList([]const u8) = .empty;

    // Command-line apps: the pinned basic-cli and http.
    if (std.mem.indexOf(u8, header, basic_cli.url) != null) {
        replace(repo, &args, http.url, packageMain(repo, http));
        replace(repo, &args, basic_cli.url, packageMain(repo, basic_cli));
        const graph = resolve(repo, app, &args);
        return .{ .args = args.items, .graph = graph };
    }

    const prepared = repo.path(&.{ "platforms", "web", "upstream", "platform" });
    const pinned = release(repo);
    const url = if (pinned) |r| releaseUrl(repo, r) else null;
    var native: ?[]const u8 = null;
    if (repo.exists(join(repo, prepared, "Pg.roc"))) {
        native = prepared;
    } else if (manifest) |m| {
        if (url != null and std.mem.eql(u8, m, url.?)) {
            if (linking) checkTarget(repo, pinned.?.targets, target);
            native = nativePackage(repo, pinned.?);
        } else if (std.mem.indexOf(u8, m, "://") == null) {
            const local = std.fs.path.resolve(repo.arena, &.{ std.fs.path.dirname(app).?, m }) catch oom();
            const dir = std.fs.path.dirname(local).?;
            if (repo.exists(local) and repo.exists(join(repo, dir, "Pg.roc"))) {
                native = dir;
                if (pinned != null and linking and std.mem.eql(u8, dir, nativeDir(repo, pinned.?))) checkTarget(repo, pinned.?.targets, target);
            }
        }
    }

    replace(repo, &args, http.url, packageMain(repo, http));
    if (native) |dir| if (url != null) replace(repo, &args, url.?, join(repo, dir, "main.roc"));
    const graph = resolve(repo, app, &args);
    return .{ .args = args.items, .graph = graph };
}

/// `roc deps` for the app with `args`, after dropping the replacements of
/// packages nothing in its dependency graph uses (the compiler rejects those).
fn resolve(repo: Repo, app: []const u8, args: *std.ArrayList([]const u8)) []const u8 {
    const compiler = repo.compiler();
    while (true) {
        const graph = dependencyGraph(repo, compiler, app, args.items);
        if (graph.passed) return graph.text;
        if (std.mem.indexOf(u8, graph.text, "unused dependency replacement") == null) fail("{s}", .{graph.text});
        // The complaint names the unused source, wrapped across lines.
        var compact: std.ArrayList(u8) = .empty;
        for (graph.text) |c| if (!std.ascii.isWhitespace(c)) compact.append(repo.arena, c) catch oom();
        var kept: std.ArrayList([]const u8) = .empty;
        var i: usize = 0;
        while (i + 2 < args.items.len) : (i += 3) {
            if (std.mem.indexOf(u8, compact.items, args.items[i + 1]) == null) kept.appendSlice(repo.arena, args.items[i .. i + 3]) catch oom();
        }
        if (kept.items.len == args.items.len) fail("{s}", .{graph.text});
        args.* = kept;
    }
}

const Graph = struct {
    passed: bool,
    /// The graph, or the compiler's complaint.
    text: []const u8,
};

/// `roc deps` for the app.
fn dependencyGraph(repo: Repo, compiler: []const u8, app: []const u8, args: []const []const u8) Graph {
    var argv: std.ArrayList([]const u8) = .empty;
    argv.appendSlice(repo.arena, &.{ compiler, "deps", app }) catch oom();
    argv.appendSlice(repo.arena, args) catch oom();
    const result = std.process.run(repo.arena, repo.io, .{ .argv = argv.items, .environ_map = repo.environ }) catch |err| fail("Cannot run roc deps: {t}", .{err});
    if (result.term == .exited and result.term.exited == 0) return .{ .passed = true, .text = result.stdout };
    return .{ .passed = false, .text = if (result.stderr.len > 0) result.stderr else result.stdout };
}

/// What a build reads: the compiler, the options, the packages chosen, and every
/// source file of the app and of each package in its dependency graph,
/// including files they embed with `import "file" as` and platform host libraries.
fn buildKey(repo: Repo, compiler: []const u8, app: []const u8, args: []const []const u8, options: []const []const u8, graph: []const u8) [64]u8 {
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    // The compiler, by version: repo.compiler() has checked it against .roc-version.
    update(&hasher, compiler);
    update(&hasher, repo.readFile(repo.path(&.{".roc-version"}), 1024) orelse "");
    hasher.update(@tagName(builtin.os.tag));
    hasher.update(@tagName(builtin.cpu.arch));
    hasher.update(app);
    for (args) |arg| update(&hasher, arg);
    for (options) |option| update(&hasher, option);

    var dirs: std.ArrayList([]const u8) = .empty;
    dirs.append(repo.arena, std.fs.path.dirname(app).?) catch oom();
    var lines = std.mem.splitScalar(u8, graph, '\n');
    while (lines.next()) |line| {
        // A package's main.roc appears as `(path)` or `[replaced by path]`.
        inline for (.{ .{ "(", ")" }, .{ "[replaced by ", "]" } }) |delimiters| {
            if (std.mem.indexOf(u8, line, delimiters[0])) |start| {
                const rest = line[start + delimiters[0].len ..];
                if (std.mem.indexOf(u8, rest, delimiters[1])) |end| {
                    const main = rest[0..end];
                    if (std.fs.path.isAbsolute(main)) dirs.append(repo.arena, std.fs.path.dirname(main).?) catch oom();
                }
            }
        }
    }

    var files: std.StringArrayHashMapUnmanaged(void) = .empty;
    for (dirs.items) |dir| collect(repo, dir, &files);
    const names = files.keys();
    std.mem.sort([]const u8, names, {}, lessThan);
    for (names) |name| {
        update(&hasher, name);
        const digest: [32]u8 = repo.sha256File(name) orelse @splat(0);
        hasher.update(&digest);
    }
    return std.fmt.bytesToHex(hasher.finalResult(), .lower);
}

/// Every .roc file below `dir`, the files they embed, and built host libraries.
fn collect(repo: Repo, dir: []const u8, files: *std.StringArrayHashMapUnmanaged(void)) void {
    var handle = std.Io.Dir.openDirAbsolute(repo.io, dir, .{ .iterate = true }) catch return;
    defer handle.close(repo.io);
    var walker = handle.walk(repo.arena) catch oom();
    defer walker.deinit();
    while (walker.next(repo.io) catch null) |entry| {
        if (entry.kind == .directory) {
            const name = entry.basename;
            if (name[0] == '.' or std.mem.eql(u8, name, "node_modules") or std.mem.eql(u8, name, "target") or std.mem.eql(u8, name, "zig-out"))
                walker.leave(repo.io);
            continue;
        }
        if (entry.kind != .file) continue;
        const full = join(repo, dir, entry.path);
        const host_file = std.mem.startsWith(u8, entry.path, "targets" ++ std.fs.path.sep_str) and
            (std.mem.endsWith(u8, entry.path, ".a") or std.mem.endsWith(u8, entry.path, ".o"));
        if (host_file) files.put(repo.arena, full, {}) catch oom();
        if (!std.mem.endsWith(u8, entry.path, ".roc")) continue;
        files.put(repo.arena, full, {}) catch oom();
        const text = repo.readFile(full, 16 << 20) orelse continue;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\r");
            if (!std.mem.startsWith(u8, line, "import \"")) continue;
            const rest = line["import \"".len..];
            const end = std.mem.indexOfScalar(u8, rest, '"') orelse continue;
            if (!std.mem.startsWith(u8, std.mem.trimStart(u8, rest[end + 1 ..], " \t"), "as")) continue;
            const embedded = std.fs.path.resolve(repo.arena, &.{ std.fs.path.dirname(full).?, rest[0..end] }) catch oom();
            files.put(repo.arena, embedded, {}) catch oom();
        }
    }
}

/// The app header: the text before its first `}`, without full-line comments.
fn appHeader(repo: Repo, text: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, std.mem.trimStart(u8, line, " \t"), "#")) continue;
        out.appendSlice(repo.arena, line) catch oom();
        out.append(repo.arena, '\n') catch oom();
    }
    const end = std.mem.indexOfScalar(u8, out.items, '}') orelse out.items.len;
    return out.items[0..end];
}

/// The `name: platform "..."` entry of an app header.
fn platformOf(header: []const u8) ?[]const u8 {
    var start: usize = 0;
    while (std.mem.indexOfPos(u8, header, start, "platform")) |at| : (start = at + 1) {
        const before = std.mem.trimEnd(u8, header[0..at], " \t\n");
        if (before.len == 0 or before[before.len - 1] != ':') continue;
        const after = header[at + "platform".len ..];
        const trimmed = std.mem.trimStart(u8, after, " \t");
        if (trimmed.len == after.len or trimmed.len == 0 or trimmed[0] != '"') continue;
        const end = std.mem.indexOfScalarPos(u8, trimmed, 1, '"') orelse continue;
        return trimmed[1..end];
    }
    return null;
}

fn release(repo: Repo) ?Release {
    const text = repo.readFile(repo.path(&.{ "platforms", "web", "package.json" }), 1 << 16) orelse return null;
    return std.json.parseFromSliceLeaky(Release, repo.arena, text, .{ .ignore_unknown_fields = true }) catch
        fail("Cannot parse platforms/web/package.json", .{});
}

fn releaseUrl(repo: Repo, r: Release) []const u8 {
    return std.fmt.allocPrint(repo.arena, "https://github.com/{s}/releases/download/{s}/{s}", .{ r.repository, r.tag, r.asset }) catch oom();
}

/// Keep a single verified download for both Roc's cache and native builds.
pub fn cachePlatform(repo: Repo) void {
    const r = release(repo) orelse fail("Missing platforms/web/package.json", .{});
    const root = repo.path(&.{ "platforms", "web", "dist" });
    const archive = join(repo, root, r.asset);
    if (matchesDigest(repo, archive, r.sha256)) return;

    const scratch = Repo.Scratch.create(repo, root);
    defer scratch.remove(repo);
    const tmp = join(repo, scratch.path, r.asset);
    const url = releaseUrl(repo, r);
    std.debug.print("Fetching {s}\n", .{url});
    repo.exec(&.{ "curl", "--fail", "--silent", "--show-error", "--location", "--retry", "3", url, "--output", tmp }, null);
    if (!matchesDigest(repo, tmp, r.sha256)) fail("Checksum mismatch for {s}", .{r.asset});
    std.Io.Dir.renameAbsolute(tmp, archive, repo.io) catch |err| fail("Cannot install {s}: {t}", .{ archive, err });
}

fn matchesDigest(repo: Repo, archive: []const u8, sha256: []const u8) bool {
    const digest = repo.sha256File(archive) orelse return false;
    return std.mem.eql(u8, &std.fmt.bytesToHex(digest, .lower), sha256);
}


fn nativeDir(repo: Repo, r: Release) []const u8 {
    return repo.path(&.{ ".cache", "rook", "packages", "native", r.sha256, stem(r.asset) });
}

/// The native Rook web platform, unpacked from the cached archive or the release.
fn nativePackage(repo: Repo, r: Release) []const u8 {
    var required: std.ArrayList([]const u8) = .empty;
    required.appendSlice(repo.arena, &.{ "main.roc", "Pg.roc", "Password.roc", "Random.roc", "Background.roc" }) catch oom();
    for (r.targets) |target| required.append(repo.arena, std.fmt.allocPrint(repo.arena, "targets/{s}/libhost.a", .{target}) catch oom()) catch oom();
    return unpack(repo, releaseUrl(repo, r), r.sha256, std.fs.path.dirname(nativeDir(repo, r)).?, required.items);
}

fn packageMain(repo: Repo, package: Package) []const u8 {
    const dir = unpack(repo, package.url, package.sha256, packages.cache(repo), &.{"main.roc"});
    return join(repo, dir, "main.roc");
}

/// Download, verify and unbundle a package archive into `root`, once.
fn unpack(repo: Repo, url: []const u8, sha256: []const u8, root: []const u8, required: []const []const u8) []const u8 {
    const filename = std.fs.path.basename(url);
    const directory = join(repo, root, stem(filename));
    std.Io.Dir.cwd().createDirPath(repo.io, root) catch |err| fail("Cannot create {s}: {t}", .{ root, err });
    const held = repo.lock(join(repo, root, concat(repo, filename, ".lock")));
    defer repo.unlock(held);
    if (complete(repo, directory, required)) return directory;

    const scratch = Repo.Scratch.create(repo, root);
    defer scratch.remove(repo);
    const archive = join(repo, scratch.path, filename);
    const cached_archive = repo.path(&.{ "platforms", "web", "dist", filename });
    if (repo.exists(cached_archive)) {
        std.Io.Dir.copyFileAbsolute(cached_archive, archive, repo.io, .{}) catch |err| fail("Cannot copy {s}: {t}", .{ cached_archive, err });
    } else {
        repo.exec(&.{ "curl", "--fail", "--silent", "--show-error", "--location", "--retry", "3", url, "--output", archive }, null);
    }
    if (!matchesDigest(repo, archive, sha256)) fail("Checksum mismatch for {s}", .{filename});
    repo.exec(&.{ repo.compiler(), "unbundle", filename }, scratch.path);
    const unpacked = join(repo, scratch.path, stem(filename));
    if (!complete(repo, unpacked, required)) fail("{s} is missing files the build needs", .{filename});
    std.Io.Dir.cwd().deleteTree(repo.io, directory) catch {};
    std.Io.Dir.renameAbsolute(unpacked, directory, repo.io) catch |err| fail("Cannot move {s} into place: {t}", .{ directory, err });
    return directory;
}

fn complete(repo: Repo, directory: []const u8, required: []const []const u8) bool {
    for (required) |name| {
        const stat = std.Io.Dir.cwd().statFile(repo.io, join(repo, directory, name), .{}) catch return false;
        if (stat.size == 0) return false;
    }
    return true;
}

/// Fail unless the pinned platform has a host for `target`, or for this machine without one.
fn checkTarget(repo: Repo, shipped: []const []const u8, target: ?[]const u8) void {
    const wanted = target orelse if (host.native) |native| native.roc else "";
    for (shipped) |name| if (std.mem.eql(u8, name, wanted)) return;
    const list = std.mem.join(repo.arena, ", ", shipped) catch oom();
    fail("The packaged Rook platform targets {s}. Cross-build with --target=NAME, or build a local host with zig build web/prepare.", .{list});
}

/// The value of a --target=X or --target X option.
fn targetOption(options: []const []const u8) ?[]const u8 {
    for (options, 0..) |option, i| {
        if (std.mem.startsWith(u8, option, "--target=")) return option["--target=".len..];
        if (std.mem.eql(u8, option, "--target") and i + 1 < options.len) return options[i + 1];
    }
    return null;
}

fn replace(repo: Repo, args: *std.ArrayList([]const u8), original: []const u8, local: []const u8) void {
    args.appendSlice(repo.arena, &.{ "--replace-dep", original, local }) catch oom();
}

fn update(hasher: *std.crypto.hash.sha2.Sha256, text: []const u8) void {
    hasher.update(text);
    hasher.update(&.{0});
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn stem(filename: []const u8) []const u8 {
    return if (std.mem.endsWith(u8, filename, ".tar.zst")) filename[0 .. filename.len - ".tar.zst".len] else filename;
}

fn join(repo: Repo, a: []const u8, b: []const u8) []const u8 {
    return std.fs.path.join(repo.arena, &.{ a, b }) catch oom();
}

fn concat(repo: Repo, a: []const u8, b: []const u8) []const u8 {
    return std.mem.concat(repo.arena, u8, &.{ a, b }) catch oom();
}

test platformOf {
    try std.testing.expectEqualStrings("../p/main.roc", platformOf("app [main!] {\n\tpf: platform \"../p/main.roc\",\n").?);
    try std.testing.expectEqual(null, platformOf("app [main!] { rook: \"../platform/x.roc\" "));
}
