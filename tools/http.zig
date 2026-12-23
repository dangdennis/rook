//! HTTP/1.1 against a local server process, for the Rook tools that start an
//! app and talk to it. Requests carry Host, Accept-Encoding: identity and,
//! when there is a body, Content-Length.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Repo = @import("repo.zig");
const fail = Repo.fail;
const oom = Repo.oom;

pub const Header = struct { name: []const u8, value: []const u8 };

pub const Response = struct {
    status: u16,
    headers: []const Header,
    body: []const u8,

    /// The first header named `name`, case-insensitively.
    pub fn header(self: Response, name: []const u8) ?[]const u8 {
        for (self.headers) |h| if (std.ascii.eqlIgnoreCase(h.name, name)) return h.value;
        return null;
    }
};

pub const Error = error{ BadResponse, ConnectionClosed } || Allocator.Error || Io.net.IpAddress.ConnectError || Io.Reader.Error || Io.Writer.Error;

/// One connection to 127.0.0.1:`port`, reused for sequential requests.
pub const Connection = struct {
    io: Io,
    port: u16,
    stream: Io.net.Stream,
    read_buffer: [16 * 1024]u8 = undefined,
    write_buffer: [4 * 1024]u8 = undefined,
    reader: Io.net.Stream.Reader = undefined,
    writer: Io.net.Stream.Writer = undefined,

    /// Connect; the result must not move, since its reader and writer point into it.
    pub fn open(self: *Connection, io: Io, port: u16) Error!void {
        const address = Io.net.IpAddress.parse("127.0.0.1", port) catch unreachable;
        self.* = .{ .io = io, .port = port, .stream = try address.connect(io, .{ .mode = .stream }) };
        self.reader = self.stream.reader(io, &self.read_buffer);
        self.writer = self.stream.writer(io, &self.write_buffer);
    }

    pub fn close(self: *Connection) void {
        self.stream.close(self.io);
    }

    pub fn request(self: *Connection, arena: Allocator, method: []const u8, path: []const u8, body: ?[]const u8, headers: []const Header) Error!Response {
        const w = &self.writer.interface;
        try w.print("{s} {s} HTTP/1.1\r\n", .{ method, path });
        if (!has(headers, "Host")) try w.print("Host: 127.0.0.1:{d}\r\n", .{self.port});
        if (!has(headers, "Accept-Encoding")) try w.writeAll("Accept-Encoding: identity\r\n");
        const sends_body = body != null or std.mem.eql(u8, method, "POST") or std.mem.eql(u8, method, "PUT") or std.mem.eql(u8, method, "PATCH");
        if (sends_body and !has(headers, "Content-Length")) try w.print("Content-Length: {d}\r\n", .{if (body) |b| b.len else 0});
        for (headers) |h| try w.print("{s}: {s}\r\n", .{ h.name, h.value });
        try w.writeAll("\r\n");
        if (body) |b| try w.writeAll(b);
        try w.flush();
        return self.receive(arena, std.mem.eql(u8, method, "HEAD"));
    }

    fn receive(self: *Connection, arena: Allocator, head_only: bool) Error!Response {
        const r = &self.reader.interface;
        const status_line = line(r) catch |err| return if (err == error.EndOfStream) error.ConnectionClosed else err;
        if (!std.mem.startsWith(u8, status_line, "HTTP/1.") or status_line.len < 12) return error.BadResponse;
        const status = std.fmt.parseInt(u16, status_line[9..12], 10) catch return error.BadResponse;
        var headers: std.ArrayList(Header) = .empty;
        var length: ?usize = null;
        var chunked = false;
        while (true) {
            const text = try line(r);
            if (text.len == 0) break;
            const colon = std.mem.indexOfScalar(u8, text, ':') orelse return error.BadResponse;
            const h: Header = .{ .name = try arena.dupe(u8, text[0..colon]), .value = try arena.dupe(u8, std.mem.trim(u8, text[colon + 1 ..], " \t")) };
            try headers.append(arena, h);
            if (std.ascii.eqlIgnoreCase(h.name, "Content-Length")) length = std.fmt.parseInt(usize, h.value, 10) catch return error.BadResponse;
            if (std.ascii.eqlIgnoreCase(h.name, "Transfer-Encoding") and std.ascii.eqlIgnoreCase(std.mem.trim(u8, h.value, " "), "chunked")) chunked = true;
        }
        var body: []u8 = &.{};
        if (head_only or status == 204 or status == 304 or status / 100 == 1) {
            // No body.
        } else if (chunked) {
            var all: std.ArrayList(u8) = .empty;
            while (true) {
                const size_line = try line(r);
                const end = std.mem.indexOfAny(u8, size_line, "; ") orelse size_line.len;
                const size = std.fmt.parseInt(usize, size_line[0..end], 16) catch return error.BadResponse;
                if (size == 0) {
                    while ((try line(r)).len > 0) {}
                    break;
                }
                const start = all.items.len;
                try all.resize(arena, start + size);
                try r.readSliceAll(all.items[start..]);
                _ = try line(r);
            }
            body = all.items;
        } else if (length) |n| {
            body = try arena.alloc(u8, n);
            try r.readSliceAll(body);
        } else {
            body = r.allocRemaining(arena, .unlimited) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return error.ReadFailed,
            };
        }
        return .{ .status = status, .headers = headers.items, .body = body };
    }
};

fn has(headers: []const Header, name: []const u8) bool {
    for (headers) |h| if (std.ascii.eqlIgnoreCase(h.name, name)) return true;
    return false;
}

/// A header line without its line break.
fn line(r: *Io.Reader) (Io.Reader.Error || error{ BadResponse, EndOfStream })![]const u8 {
    const text = r.takeDelimiterInclusive('\n') catch |err| switch (err) {
        error.EndOfStream => return error.EndOfStream,
        error.ReadFailed => return error.ReadFailed,
        error.StreamTooLong => return error.BadResponse,
    };
    return std.mem.trimEnd(u8, text, "\r\n");
}

/// One request on a new connection.
pub fn request(io: Io, arena: Allocator, port: u16, method: []const u8, path: []const u8, body: ?[]const u8, headers: []const Header) Error!Response {
    const connection = try arena.create(Connection);
    try connection.open(io, port);
    defer connection.close();
    return connection.request(arena, method, path, body, headers);
}

/// A server process listening on ROOK_PORT, started from `cwd` and stopped with SIGTERM.
pub const Server = struct {
    repo: Repo,
    child: std.process.Child,
    pid: std.posix.pid_t,
    port: u16,
    /// Set by the waiter thread once the process has exited.
    exited: std.atomic.Value(bool) = .init(false),
    term: std.process.Child.Term = .{ .unknown = 0 },
    waiter: std.Thread = undefined,
    log: []const u8,
    /// From launch to the first accepted connection.
    startup_ns: i96 = 0,

    /// Start `argv` with `env` added to the environment and ROOK_PORT set to a
    /// free port, and wait up to ten seconds for it to accept connections.
    /// `poll_ms` is the pause between connection attempts.
    pub fn start(repo: Repo, argv: []const []const u8, cwd: []const u8, env: []const [2][]const u8, poll_ms: i64) *Server {
        const io = repo.io;
        const self = repo.arena.create(Server) catch oom();
        const port = @import("pg.zig").freePort(repo);
        var environ = repo.environ.clone(repo.arena) catch oom();
        for (env) |pair| environ.put(pair[0], pair[1]) catch oom();
        environ.put("ROOK_PORT", std.fmt.allocPrint(repo.arena, "{d}", .{port}) catch oom()) catch oom();
        var random: [8]u8 = undefined;
        io.random(&random);
        const tmp = repo.environ.get("TMPDIR") orelse "/tmp";
        const log = std.fmt.allocPrint(repo.arena, "{s}/rocky-server-{x}.log", .{ tmp, &random }) catch oom();
        const file = std.Io.Dir.cwd().createFile(io, log, .{}) catch |err| fail("Cannot create {s}: {t}", .{ log, err });
        defer file.close(io);
        const started = Io.Timestamp.now(io, .awake);
        const child = std.process.spawn(io, .{
            .argv = argv,
            .cwd = .{ .path = cwd },
            .environ_map = &environ,
            .stdin = .ignore,
            .stdout = .{ .file = file },
            .stderr = .{ .file = file },
        }) catch |err| fail("Cannot start {s}: {t}", .{ argv[0], err });
        self.* = .{ .repo = repo, .child = child, .pid = child.id.?, .port = port, .log = log };
        self.waiter = std.Thread.spawn(.{}, wait, .{self}) catch |err| fail("Cannot start a thread: {t}", .{err});

        const address = Io.net.IpAddress.parse("127.0.0.1", port) catch unreachable;
        const deadline = started.addDuration(.fromSeconds(10));
        while (true) {
            if (self.exited.load(.acquire)) {
                const output = repo.readFile(log, 2048) orelse "";
                self.waiter.join();
                std.Io.Dir.cwd().deleteFile(io, log) catch {};
                fail("{s} exited with {f}: {s}", .{ std.fs.path.basename(argv[0]), self.term, output[0..@min(output.len, 2048)] });
            }
            if (address.connect(io, .{ .mode = .stream })) |stream| {
                stream.close(io);
                break;
            } else |_| {}
            if (Io.Timestamp.now(io, .awake).nanoseconds > deadline.nanoseconds) {
                self.stop();
                fail("{s} failed to start", .{std.fs.path.basename(argv[0])});
            }
            io.sleep(.fromMilliseconds(poll_ms), .awake) catch {};
        }
        self.startup_ns = started.durationTo(Io.Timestamp.now(io, .awake)).nanoseconds;
        return self;
    }

    fn wait(self: *Server) void {
        self.term = self.child.wait(self.repo.io) catch .{ .unknown = 0 };
        self.exited.store(true, .release);
    }

    /// SIGTERM, then SIGKILL after eight seconds; removes the log.
    pub fn stop(self: *Server) void {
        const io = self.repo.io;
        if (!self.exited.load(.acquire)) {
            std.posix.kill(self.pid, .TERM) catch {};
            var waited: usize = 0;
            while (!self.exited.load(.acquire) and waited < 8000) : (waited += 10) io.sleep(.fromMilliseconds(10), .awake) catch {};
            if (!self.exited.load(.acquire)) std.posix.kill(self.pid, .KILL) catch {};
        }
        self.waiter.join();
        std.Io.Dir.cwd().deleteFile(io, self.log) catch {};
    }
};
