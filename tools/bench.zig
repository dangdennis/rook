//! Rook's benchmarks: the request benchmark, build times, and chapter latency. Each
//! writes JSON in the format of benchmarks/*.json, so results stay comparable.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const json = std.json;
const Value = json.Value;
const Repo = @import("repo.zig");
const http = @import("http.zig");
const report_json = @import("report.zig");
const fail = Repo.fail;
const oom = Repo.oom;

/// A JSON object under construction, in insertion order.
const Object = struct {
    arena: Allocator,
    map: json.ObjectMap = .empty,

    fn put(self: *Object, key: []const u8, item: Value) void {
        self.map.put(self.arena, key, item) catch oom();
    }

    fn value(self: Object) Value {
        return .{ .object = self.map };
    }
};

fn float(x: f64, places: f64) Value {
    const scale = std.math.pow(f64, 10, places);
    return .{ .float = @round(x * scale) / scale };
}

fn int(x: anytype) Value {
    return .{ .integer = @intCast(x) };
}

fn str(s: []const u8) Value {
    return .{ .string = s };
}

/// The system as benchmarks/*.json name it: "Linux-RELEASE-MACHINE-with-glibcX.Y" or
/// "macOS-VERSION-MACHINE-PROCESSOR-64bit-Mach-O".
fn environment(repo: Repo) []const u8 {
    const u = std.posix.uname();
    const system = std.mem.sliceTo(&u.sysname, 0);
    const release = std.mem.sliceTo(&u.release, 0);
    if (std.mem.eql(u8, system, "Darwin")) {
        const version = commandOutput(repo, &.{ "sw_vers", "-productVersion" }) orelse release;
        const processor = commandOutput(repo, &.{ "uname", "-p" }) orelse machine();
        return std.fmt.allocPrint(repo.arena, "macOS-{s}-{s}-{s}-64bit-Mach-O", .{ version, machine(), processor }) catch oom();
    }
    const base = std.fmt.allocPrint(repo.arena, "{s}-{s}-{s}", .{ system, release, machine() }) catch oom();
    const libc = commandOutput(repo, &.{ "getconf", "GNU_LIBC_VERSION" }) orelse return base;
    const space = std.mem.indexOfScalar(u8, libc, ' ') orelse return base;
    return std.fmt.allocPrint(repo.arena, "{s}-with-{s}{s}", .{ base, libc[0..space], libc[space + 1 ..] }) catch oom();
}

/// The trimmed stdout of `argv`, or null when it fails.
fn commandOutput(repo: Repo, argv: []const []const u8) ?[]const u8 {
    const result = std.process.run(repo.arena, repo.io, .{ .argv = argv }) catch return null;
    if (result.term != .exited or result.term.exited != 0) return null;
    const text = std.mem.trim(u8, result.stdout, " \t\n");
    return if (text.len == 0) null else text;
}

/// The machine's architecture as `uname -m` prints it.
fn machine() []const u8 {
    return switch (builtin.cpu.arch) {
        .aarch64 => if (builtin.os.tag == .macos) "arm64" else "aarch64",
        else => @tagName(builtin.cpu.arch),
    };
}

fn now(io: Io) Io.Timestamp {
    return Io.Timestamp.now(io, .awake);
}

fn ms(from: Io.Timestamp, to: Io.Timestamp) f64 {
    return @as(f64, @floatFromInt(from.durationTo(to).nanoseconds)) / 1e6;
}

/// `n` sequential requests on one connection: elapsed time, throughput and
/// percentiles. With `numbered`, each path ends with the request's index.
fn sample(repo: Repo, connection: *http.Connection, method: []const u8, base: []const u8, numbered: bool, body: ?[]const u8, n: usize, expect: u16) Value {
    const times = repo.arena.alloc(f64, n) catch oom();
    const begin = now(repo.io);
    for (times, 0..) |*time, index| {
        var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer scratch.deinit();
        const path = if (numbered) std.fmt.allocPrint(scratch.allocator(), "{s}{d}", .{ base, index }) catch oom() else base;
        const start = now(repo.io);
        const res = connection.request(scratch.allocator(), method, path, body, &.{}) catch |err| fail("{s} {s} failed: {t}", .{ method, path, err });
        if (res.status != expect) fail("{s} {s} returned {d}", .{ method, path, res.status });
        time.* = ms(start, now(repo.io));
    }
    const seconds = ms(begin, now(repo.io)) / 1000;
    std.mem.sort(f64, times, {}, std.sort.asc(f64));
    var result: Object = .{ .arena = repo.arena };
    result.put("n", int(n));
    result.put("elapsed_s", float(seconds, 4));
    result.put("requests_per_s", float(@as(f64, @floatFromInt(n)) / seconds, 1));
    for ([_]struct { []const u8, usize }{ .{ "p50_ms", 50 }, .{ "p95_ms", 95 }, .{ "p99_ms", 99 } }) |p| {
        const rank = std.math.divCeil(usize, n * p[1], 100) catch unreachable;
        result.put(p[0], float(times[rank - 1], 3));
    }
    return result.value();
}

fn sqlWorkload(repo: Repo, binary: []const u8, env: []const [2][]const u8, n: usize) Value {
    const server = http.Server.start(repo, &.{binary}, repo.root, env, 25);
    defer server.stop();
    var connection: http.Connection = undefined;
    connection.open(repo.io, server.port) catch |err| fail("Cannot connect: {t}", .{err});
    defer connection.close();
    _ = sample(repo, &connection, "POST", "/counters/bench/increments/warm", false, "1", 1, 201);
    var result: Object = .{ .arena = repo.arena };
    result.put("write_and_checkpoint", sample(repo, &connection, "POST", "/counters/bench/increments/op-", true, "1", n, 201));
    result.put("replay", sample(repo, &connection, "POST", "/counters/bench/increments/op-", true, "1", n, 200));
    result.put("read", sample(repo, &connection, "GET", "/counters/bench", false, null, n, 200));
    return result.value();
}

fn fileSize(repo: Repo, path: []const u8) u64 {
    const stat = std.Io.Dir.cwd().statFile(repo.io, path, .{}) catch |err| fail("Cannot read {s}: {t}", .{ path, err });
    return stat.size;
}

/// The size of `bytes` after `gzip -9 -n`.
fn gzipSize(repo: Repo, bytes: []const u8) usize {
    var child = std.process.spawn(repo.io, .{ .argv = &.{ "gzip", "-9", "-n", "-c" }, .stdin = .pipe, .stdout = .pipe }) catch |err| fail("Cannot run gzip: {t}", .{err});
    const input = child.stdin.?;
    child.stdin = null;
    // gzip's output for a page fits the pipe, so write everything before reading.
    const writer_thread = std.Thread.spawn(.{}, struct {
        fn f(io: Io, file: Io.File, data: []const u8) void {
            file.writeStreamingAll(io, data) catch {};
            file.close(io);
        }
    }.f, .{ repo.io, input, bytes }) catch |err| fail("Cannot start a thread: {t}", .{err});
    var buffer: [16 * 1024]u8 = undefined;
    var reader = child.stdout.?.readerStreaming(repo.io, &buffer);
    const compressed = reader.interface.allocRemaining(repo.arena, .unlimited) catch |err| fail("Cannot read gzip output: {t}", .{err});
    writer_thread.join();
    const term = child.wait(repo.io) catch |err| fail("gzip failed: {t}", .{err});
    if (term != .exited or term.exited != 0) fail("gzip failed", .{});
    return compressed.len;
}

fn compilerVersion(repo: Repo) []const u8 {
    const result = std.process.run(repo.arena, repo.io, .{ .argv = &.{ repo.compiler(), "version" } }) catch |err| fail("Cannot run the compiler: {t}", .{err});
    return std.mem.trim(u8, result.stdout, " \n");
}

/// `zig build repo -- bench MANUAL COUNTER [--postgres]`: the manual and the SQLite
/// counter over loopback HTTP, and the PostgreSQL counter when run inside
/// `zig build repo -- pg` with --postgres. Writes .build/bench.json or .build/bench-all.json.
pub fn loopback(repo: Repo, manual_path: []const u8, counter_path: []const u8, postgres: bool) void {
    const docs = repo.absolute(manual_path);
    const counter = repo.absolute(counter_path);
    const n_text = repo.environ.get("ROOK_BENCH_N") orelse "200";
    const n = std.fmt.parseInt(usize, std.mem.trim(u8, n_text, " \t\n"), 10) catch 0;
    if (n < 1 or n > 100000) fail("ROOK_BENCH_N must be between 1 and 100000.", .{});
    var result: Object = .{ .arena = repo.arena };
    result.put("environment", str(environment(repo)));
    result.put("machine", str(machine()));
    result.put("compiler", str(compilerVersion(repo)));
    result.put("profile", str("speed"));
    result.put("workload", str("One loopback HTTP/1.1 connection, sequential, identity encoding. Warmup excluded; DB fixtures start empty."));
    var sizes: Object = .{ .arena = repo.arena };
    sizes.put("manual", int(fileSize(repo, docs)));
    sizes.put("counter", int(fileSize(repo, counter)));
    result.put("binary_bytes", sizes.value());
    const root = repo.root;
    {
        const server = http.Server.start(repo, &.{docs}, root, &.{}, 25);
        defer server.stop();
        var connection: http.Connection = undefined;
        connection.open(repo.io, server.port) catch |err| fail("Cannot connect: {t}", .{err});
        defer connection.close();
        _ = sample(repo, &connection, "GET", "/", false, null, 5, 200);
        result.put("docs_get", sample(repo, &connection, "GET", "/", false, null, n, 200));
        const index = connection.request(repo.arena, "GET", "/", null, &.{}) catch |err| fail("GET / failed: {t}", .{err});
        var pages: Object = .{ .arena = repo.arena };
        pages.put("index.html", pageBytes(repo, index.body));
        const assets = repo.path(&.{ "docs", "assets" });
        var names: std.ArrayList([]const u8) = .empty;
        var dir = std.Io.Dir.cwd().openDir(repo.io, assets, .{ .iterate = true }) catch |err| fail("Cannot read {s}: {t}", .{ assets, err });
        defer dir.close(repo.io);
        var entries = dir.iterate();
        while (entries.next(repo.io) catch null) |entry| names.append(repo.arena, repo.arena.dupe(u8, entry.name) catch oom()) catch oom();
        std.mem.sort([]const u8, names.items, {}, lessThan);
        for (names.items) |name| {
            const full = std.fs.path.join(repo.arena, &.{ assets, name }) catch oom();
            pages.put(name, pageBytes(repo, repo.readFile(full, 64 << 20) orelse fail("Cannot read {s}", .{full})));
        }
        result.put("page_bytes", pages.value());
    }
    {
        const tmp = Repo.Scratch.create(repo, repo.environ.get("TMPDIR") orelse "/tmp");
        defer tmp.remove(repo);
        const db = std.fs.path.join(repo.arena, &.{ tmp.path, "bench.sqlite" }) catch oom();
        result.put("sqlite", sqlWorkload(repo, counter, &.{ .{ "ROOK_BACKEND", "sqlite" }, .{ "ROOK_DB", db } }, n));
    }
    if (postgres) {
        const psql = repo.environ.get("PSQL") orelse fail("Run bench --postgres inside zig build repo -- pg.", .{});
        result.put("postgres_transport", str("native"));
        const version = std.process.run(repo.arena, repo.io, .{ .argv = &.{ psql, "-XAtc", "SHOW server_version" }, .environ_map = repo.environ }) catch |err| fail("Cannot run psql: {t}", .{err});
        if (version.term != .exited or version.term.exited != 0) fail("psql failed: {s}", .{version.stderr});
        result.put("postgres_server", str(std.mem.trim(u8, version.stdout, " \t\n")));
        result.put("postgres", sqlWorkload(repo, counter, &.{.{ "ROOK_BACKEND", "postgres" }}, n));
    }
    writeReport(repo, if (postgres) "bench-all.json" else "bench.json", result.value());
}

fn pageBytes(repo: Repo, bytes: []const u8) Value {
    var sizes: Object = .{ .arena = repo.arena };
    sizes.put("raw", int(bytes.len));
    sizes.put("gzip_9", int(gzipSize(repo, bytes)));
    return sizes.value();
}

/// Write `report` to .build/NAME as indented JSON and print it.
fn writeReport(repo: Repo, name: []const u8, report: Value) void {
    var out: std.ArrayList(u8) = .empty;
    report_json.write(repo.arena, &out, report, 0) catch oom();
    out.append(repo.arena, '\n') catch oom();
    const dir = repo.path(&.{".build"});
    std.Io.Dir.cwd().createDirPath(repo.io, dir) catch |err| fail("Cannot create {s}: {t}", .{ dir, err });
    const path = std.fs.path.join(repo.arena, &.{ dir, name }) catch oom();
    std.Io.Dir.cwd().writeFile(repo.io, .{ .sub_path = path, .data = out.items }) catch |err| fail("Cannot write {s}: {t}", .{ path, err });
    repo.out(out.items);
}

/// The example apps rook/build builds, by .build name and source.
pub const apps = [_][2][]const u8{
    .{ "manual", "docs/main.roc" },
    .{ "counter", "examples/counter/main.roc" },
    .{ "minimal", "examples/minimal/main.roc" },
    .{ "dbos", "examples/dbos/main.roc" },
    .{ "temporal", "examples/temporal/main.roc" },
};

/// `zig build repo -- bench-build`: one cold speed build of each example app, its
/// launch time and resident memory. Writes .build/bench-build.json.
pub fn builds(repo: Repo) void {
    const root = repo.root;
    const work_parent = repo.path(&.{".build"});
    std.Io.Dir.cwd().createDirPath(repo.io, work_parent) catch |err| fail("Cannot create {s}: {t}", .{ work_parent, err });
    const work = Repo.Scratch.create(repo, work_parent);
    defer work.remove(repo);
    const self = std.process.executablePathAlloc(repo.io, repo.arena) catch |err| fail("Cannot find the repository build process: {t}", .{err});
    const temporal = repo.exists(repo.path(&.{ "platforms", "web", "upstream", "platform", "TemporalRpc.roc" }));
    var results: Object = .{ .arena = repo.arena };
    for (apps) |entry| {
        const name, const source = entry;
        if (std.mem.eql(u8, name, "temporal") and !temporal) continue;
        const binary = std.fs.path.join(repo.arena, &.{ work.path, name }) catch oom();
        // `zig build repo -- roc` resolves the pinned packages, then becomes the compiler.
        const output = std.fmt.allocPrint(repo.arena, "--output={s}", .{binary}) catch oom();
        const start = now(repo.io);
        var child = std.process.spawn(repo.io, .{
            .argv = &.{ self, "roc", "build", source, "--no-cache", "--opt=speed", "--jobs=2", output },
            .cwd = .{ .path = root },
            .environ_map = repo.environ,
            .stdout = .ignore,
            .request_resource_usage_statistics = true,
        }) catch |err| fail("Cannot build {s}: {t}", .{ source, err });
        const term = child.wait(repo.io) catch |err| fail("Cannot build {s}: {t}", .{ source, err });
        const seconds = ms(start, now(repo.io)) / 1000;
        if (term != .exited or term.exited != 0) fail("Building {s} failed: {f}", .{ source, term });
        var app: Object = .{ .arena = repo.arena };
        app.put("build_seconds", float(seconds, 3));
        app.put("peak_compiler_rss_bytes", int(child.resource_usage_statistics.getMaxRss() orelse 0));
        app.put("binary_bytes", int(fileSize(repo, binary)));
        if (std.mem.eql(u8, name, "minimal") or std.mem.eql(u8, name, "counter") or std.mem.eql(u8, name, "manual")) {
            const db = std.fs.path.join(repo.arena, &.{ work.path, "bench.sqlite" }) catch oom();
            const server = http.Server.start(repo, &.{binary}, root, &.{ .{ "ROOK_BACKEND", "sqlite" }, .{ "ROOK_DB", db } }, 2);
            defer server.stop();
            app.put("launch_to_ready_ms", float(@as(f64, @floatFromInt(server.startup_ns)) / 1e6, 3));
            const pid = std.fmt.allocPrint(repo.arena, "{d}", .{server.pid}) catch oom();
            const ps = std.process.run(repo.arena, repo.io, .{ .argv = &.{ "ps", "-o", "rss=", "-p", pid } }) catch |err| fail("Cannot run ps: {t}", .{err});
            const rss = std.fmt.parseInt(u64, std.mem.trim(u8, ps.stdout, " \t\n"), 10) catch fail("Unexpected ps output: {s}", .{ps.stdout});
            app.put("ready_rss_bytes", int(rss * 1024));
        }
        results.put(name, app.value());
    }
    var report: Object = .{ .arena = repo.arena };
    report.put("environment", str(environment(repo)));
    report.put("compiler", str(std.fmt.allocPrint(repo.arena, "Roc {s}", .{repo.rocVersion()}) catch oom()));
    report.put("method", str("One speed build per app, two jobs, Roc cache disabled, OS file cache retained. Readiness polled every 2 ms. RSS sampled after TCP accept."));
    report.put("apps", results.value());
    writeReport(repo, "bench-build.json", report.value());
}

/// `zig build repo -- bench-chapters BINARY`, inside `zig build repo -- pg`: seed 100 chapters of
/// 24 pages, then time 100 chapter reads with one client and with eight.
pub fn chapters(repo: Repo, binary_path: []const u8) void {
    const binary = repo.absolute(binary_path);
    const psql = repo.environ.get("PSQL") orelse fail("Run bench-chapters inside zig build repo -- pg.", .{});
    const sql =
        \\CREATE TABLE chapter_images(manga_id text, chapter_number text, page_number int, s3_key text,
        \\                            PRIMARY KEY(manga_id,chapter_number,page_number));
        \\INSERT INTO chapter_images SELECT 'fixture',chapter::text,page,'fixture/'||chapter||'/'||page||'.png'
        \\FROM generate_series(1,100) chapter, generate_series(1,24) page;
        \\ANALYZE chapter_images;
    ;
    const seeded = std.process.run(repo.arena, repo.io, .{ .argv = &.{ psql, "-X", "-v", "ON_ERROR_STOP=1", "-qc", sql }, .environ_map = repo.environ }) catch |err| fail("Cannot run psql: {t}", .{err});
    if (seeded.term != .exited or seeded.term.exited != 0) fail("Seeding failed: {s}", .{seeded.stderr});
    const server = http.Server.start(repo, &.{binary}, repo.root, &.{}, 25);
    defer server.stop();
    for ([_]usize{ 1, 8 }) |clients| {
        _ = fetchAll(repo, server.port, clients, clients);
        const start = now(repo.io);
        const samples = fetchAll(repo, server.port, clients, 100);
        const duration = ms(start, now(repo.io)) / 1000;
        std.mem.sort(f64, samples, {}, std.sort.asc(f64));
        var line: Object = .{ .arena = repo.arena };
        line.put("transport", str("native"));
        line.put("clients", int(clients));
        line.put("requests", int(samples.len));
        line.put("requests_per_second", float(@as(f64, @floatFromInt(samples.len)) / duration, 1));
        line.put("p50_ms", float(samples[49], 2));
        line.put("p95_ms", float(samples[94], 2));
        var out: std.ArrayList(u8) = .empty;
        report_json.write(repo.arena, &out, line.value(), null) catch oom();
        out.append(repo.arena, '\n') catch oom();
        repo.out(out.items);
    }
}

const Pool = struct {
    io: Io,
    port: u16,
    next: std.atomic.Value(usize) = .init(0),
    samples: []f64,
    failure: std.atomic.Value(bool) = .init(false),

    fn work(pool: *Pool) void {
        while (true) {
            const i = pool.next.fetchAdd(1, .monotonic);
            if (i >= pool.samples.len) return;
            pool.samples[i] = fetch(pool, i) catch |err| {
                std.debug.print("chapter request {d} failed: {t}\n", .{ i, err });
                pool.failure.store(true, .release);
                return;
            };
        }
    }

    /// One chapter read on a new connection, checked; its time in milliseconds.
    fn fetch(pool: *Pool, i: usize) !f64 {
        var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer scratch.deinit();
        const arena = scratch.allocator();
        const chapter = i % 100 + 1;
        const path = try std.fmt.allocPrint(arena, "/chapters/{d}", .{chapter});
        const start = now(pool.io);
        const res = try http.request(pool.io, arena, pool.port, "GET", path, null, &.{});
        const elapsed = ms(start, now(pool.io));
        const rows = try json.parseFromSliceLeaky(Value, arena, res.body, .{});
        if (res.status != 200 or rows != .array or rows.array.items.len != 24) return error.UnexpectedRows;
        const last = rows.array.items[23];
        const key = if (last == .object) last.object.get("s3_key") else null;
        const expected = try std.fmt.allocPrint(arena, "fixture/{d}/24.png", .{chapter});
        if (key == null or key.? != .string or !std.mem.eql(u8, key.?.string, expected)) return error.UnexpectedRows;
        return elapsed;
    }
};

/// `count` chapter reads spread over `clients` threads; each read's time.
fn fetchAll(repo: Repo, port: u16, clients: usize, count: usize) []f64 {
    var pool: Pool = .{ .io = repo.io, .port = port, .samples = repo.arena.alloc(f64, count) catch oom() };
    const threads = repo.arena.alloc(std.Thread, clients) catch oom();
    for (threads) |*thread| thread.* = std.Thread.spawn(.{}, Pool.work, .{&pool}) catch |err| fail("Cannot start a thread: {t}", .{err});
    for (threads) |thread| thread.join();
    if (pool.failure.load(.acquire)) fail("A chapter request failed.", .{});
    return pool.samples;
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}
