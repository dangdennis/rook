//! Put every Roc package the repository's sources name, and every package those
//! name in turn, into the compiler's package cache (.cache/roc/packages).
//!
//! The compiler downloads a missing package itself but ignores HTTPS_PROXY and
//! custom CA bundles, so behind a proxy every first build failed. Here curl
//! downloads instead, which honors HTTPS_PROXY, NO_PROXY and CURL_CA_BUNDLE.
//! A package URL ends in the BLAKE3 hash of its archive, and `roc unbundle`
//! refuses an archive whose content does not match that name, so a download
//! from any source is checked against the pin in the source that named it.
//! Once every package is cached, Roc steps need no network.
const std = @import("std");
const Repo = @import("repo.zig");
const fail = Repo.fail;
const oom = Repo.oom;

/// The directories whose .roc files and shell scripts name packages; apps/ holds what `roc run rook new` creates.
const source_dirs = [_][]const u8{ "apps", "benchmarks", "docs", "examples", "libraries", "platforms", "site", "tests", "tools" };

const suffix = ".tar.zst";

/// The compiler's package cache: XDG_CACHE_HOME/roc/packages, with Repo's
/// XDG_CACHE_HOME.
pub fn cache(repo: Repo) []const u8 {
    return repo.path(&.{ ".cache", "roc", "packages" });
}

/// `zig build setup`'s last part: fetch what is missing, print what was fetched.
pub fn fetchAll(repo: Repo) void {
    const root = cache(repo);
    std.Io.Dir.cwd().createDirPath(repo.io, root) catch |err| fail("Cannot create {s}: {t}", .{ root, err });
    const held = repo.lock(join(repo, root, ".fetch.lock"));
    defer repo.unlock(held);

    var urls: std.StringArrayHashMapUnmanaged(void) = .empty;
    for (source_dirs) |dir| collect(repo, repo.path(&.{dir}), &urls);
    var fetched: usize = 0;
    // `urls` grows while this runs: a fetched package's own packages join it.
    var i: usize = 0;
    while (i < urls.count()) : (i += 1) {
        const url = urls.keys()[i];
        const directory = join(repo, root, stem(url));
        if (!repo.exists(join(repo, directory, "main.roc"))) {
            fetch(repo, url, root);
            fetched += 1;
        }
        collect(repo, directory, &urls);
    }
    const text = if (fetched == 0)
        std.fmt.allocPrint(repo.arena, "Already cached: {d} Roc packages\n", .{urls.count()}) catch oom()
    else
        std.fmt.allocPrint(repo.arena, "Cached {d} Roc packages ({d} fetched) in .cache/roc/packages\n", .{ urls.count(), fetched }) catch oom();
    std.debug.print("{s}", .{text});
}

/// Download `url`, let the compiler check and unpack it, and move it into `root`.
fn fetch(repo: Repo, url: []const u8, root: []const u8) void {
    const filename = std.fs.path.basename(url);
    const scratch = Repo.Scratch.create(repo, root);
    defer scratch.remove(repo);
    const archive = join(repo, scratch.path, filename);
    // The setup step caches the Rook web platform's archive under the same name.
    const cached_archive = repo.path(&.{ "platforms", "web", "dist", filename });
    if (repo.exists(cached_archive)) {
        std.Io.Dir.copyFileAbsolute(cached_archive, archive, repo.io, .{}) catch |err| fail("Cannot copy {s}: {t}", .{ cached_archive, err });
    } else {
        std.debug.print("Fetching {s}\n", .{url});
        repo.exec(&.{ "curl", "--fail", "--silent", "--show-error", "--location", "--retry", "3", url, "--output", archive }, null);
    }
    // Fails unless the archive's BLAKE3 hash matches its name.
    repo.exec(&.{ repo.compiler(), "unbundle", filename }, scratch.path);
    const directory = join(repo, root, stem(url));
    std.Io.Dir.cwd().deleteTree(repo.io, directory) catch {};
    std.Io.Dir.renameAbsolute(join(repo, scratch.path, stem(url)), directory, repo.io) catch |err|
        fail("Cannot move {s} into place: {t}", .{ directory, err });
}

/// Every package URL named in a .roc file or a shell script below `dir`.
fn collect(repo: Repo, dir: []const u8, urls: *std.StringArrayHashMapUnmanaged(void)) void {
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
        if (!std.mem.endsWith(u8, entry.path, ".roc") and !std.mem.endsWith(u8, entry.path, ".sh")) continue;
        const text = repo.readFile(join(repo, dir, entry.path), 16 << 20) orelse continue;
        var rest = text;
        while (std.mem.indexOf(u8, rest, "\"https://")) |start| {
            rest = rest[start + 1 ..];
            const end = std.mem.indexOfAny(u8, rest, "\"\n") orelse break;
            const url = rest[0..end];
            rest = rest[end..];
            if (isPackage(url)) urls.put(repo.arena, repo.arena.dupe(u8, url) catch oom(), {}) catch oom();
        }
    }
}

/// A package URL: an https URL whose file is `HASH.tar.zst`. A BLAKE3 hash in
/// base 58 is 43 or 44 characters, rarely fewer, which tells it from a made-up
/// name in a package's own tests.
fn isPackage(url: []const u8) bool {
    if (!std.mem.endsWith(u8, url, suffix)) return false;
    const name = std.fs.path.basename(url);
    if (name.len < 40 + suffix.len) return false;
    for (name[0 .. name.len - suffix.len]) |c| if (!std.ascii.isAlphanumeric(c)) return false;
    return true;
}

/// The hash a package URL ends in, which names its directory in the cache.
fn stem(url: []const u8) []const u8 {
    const name = std.fs.path.basename(url);
    return name[0 .. name.len - suffix.len];
}

fn join(repo: Repo, a: []const u8, b: []const u8) []const u8 {
    return std.fs.path.join(repo.arena, &.{ a, b }) catch oom();
}

test isPackage {
    try std.testing.expect(isPackage("https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst"));
    try std.testing.expect(!isPackage("https://example.com/notes.md"));
    try std.testing.expect(!isPackage("https://example.com/.tar.zst"));
    try std.testing.expect(!isPackage("https://example.com/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4c-4sS.tar.zst"));
    try std.testing.expect(!isPackage("https://example.com/releases/${tag}/P.tar.zst"));
    try std.testing.expectEqualStrings("abc", stem("https://example.com/x/abc.tar.zst"));
}
