// One request per process. The caller supplies a clean environment and an
// eight-second deadline. No URLs, keys, response bodies or errors go to logs.
const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Str = []const u8;
const Aes = std.crypto.aead.aes_gcm.Aes256Gcm;
const Hmac = std.crypto.auth.hmac.sha2.HmacSha256;
const base64 = std.base64.standard;
const Host = Io.net.HostName;

const Destination = struct { url: Str, secret: Str, previous: ?Str = null, until: i64 = 0 };
const Request = struct {
    sid: Str,
    verify: ?struct { url: Str, secret: Str } = null,
    previous: Str = "",
    sealed: Str = "",
    event: Str = "",
    payload: Str = "",
};
const Response = struct { status: u16, body: Str };

pub fn main(init: std.process.Init) void {
    run(init) catch std.process.exit(1);
}

fn run(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const input = init.environ_map.get("CALLBACK_INPUT") orelse return error.Missing;
    const hex = init.environ_map.get("WEBHOOK_ENCRYPTION_KEY") orelse return error.Missing;
    if (hex.len != 64 or input.len > 65536) return error.Invalid;
    var key: [32]u8 = undefined;
    _ = try std.fmt.hexToBytes(&key, hex);
    const req = try std.json.parseFromSliceLeaky(Request, a, input, .{});
    const result = try execute(a, init.io, key, req, post);
    try Io.File.stdout().writeStreamingAll(init.io, result);
}

fn encode(a: Allocator, data: Str) !Str {
    return base64.Encoder.encode(try a.alloc(u8, base64.Encoder.calcSize(data.len)), data);
}

fn decode(a: Allocator, text: Str) !Str {
    const buf = try a.alloc(u8, try base64.Decoder.calcSizeForSlice(text));
    try base64.Decoder.decode(buf, text);
    return buf;
}

// Existing on-disk format: base64(nonce || ciphertext || tag), subscription
// ID as associated data. Never open a callback for another subscription.
fn seal(a: Allocator, io: Io, key: [32]u8, sid: Str, dest: Destination) !Str {
    const data = try std.json.Stringify.valueAlloc(a, dest, .{ .emit_null_optional_fields = false });
    const buf = try a.alloc(u8, 12 + data.len + 16);
    try io.randomSecure(buf[0..12]);
    Aes.encrypt(buf[12..][0..data.len], buf[12 + data.len ..][0..16], data, sid, buf[0..12].*, key);
    return encode(a, buf);
}

fn open(a: Allocator, key: [32]u8, sid: Str, value: Str) !Destination {
    const buf = try decode(a, value);
    if (buf.len < 28) return error.Invalid;
    const end = buf.len - 16;
    const data = try a.alloc(u8, end - 12);
    try Aes.decrypt(data, buf[12..end], buf[end..][0..16].*, sid, buf[0..12].*, key);
    return std.json.parseFromSliceLeaky(Destination, a, data, .{});
}

fn headerId(text: Str) bool {
    if (text.len == 0 or text.len > 256) return false;
    for (text) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return false;
    return true;
}

fn sign(a: Allocator, secret: Str, input: Str) !Str {
    if (!std.mem.startsWith(u8, secret, "whsec_")) return error.Invalid;
    const key = try decode(a, secret[6..]);
    if (key.len < 24 or key.len > 64) return error.Invalid;
    var mac: [32]u8 = undefined;
    Hmac.create(&mac, input, key);
    return std.fmt.allocPrint(a, "v1,{s}", .{try encode(a, &mac)});
}

fn execute(a: Allocator, io: Io, key: [32]u8, req: Request, comptime send: anytype) !Str {
    if (!headerId(req.sid)) return error.Invalid;
    const now = Io.Clock.real.now(io).toSeconds();
    const dest: Destination = if (req.verify) |v| .{ .url = v.url, .secret = v.secret } else try open(a, key, req.sid, req.sealed);
    const uri = try endpoint(dest.url);
    var event = req.event;
    var payload = req.payload;
    var challenge: [43]u8 = undefined;
    if (req.verify != null) {
        var bytes: [48]u8 = undefined;
        try io.randomSecure(&bytes);
        _ = std.base64.url_safe_no_pad.Encoder.encode(&challenge, bytes[0..32]);
        event = try std.fmt.allocPrint(a, "verify_{x}", .{bytes[32..]});
        payload = try std.json.Stringify.valueAlloc(a, .{ .type = "verification", .challenge = @as(Str, &challenge) }, .{});
    }
    if (!headerId(event) or payload.len == 0 or payload.len > 16384) return error.Invalid;
    const stamp = try std.fmt.allocPrint(a, "{d}", .{now});
    const input = try std.fmt.allocPrint(a, "{s}.{s}.{s}", .{ event, stamp, payload });
    var signature = try sign(a, dest.secret, input);
    if (dest.until > now) {
        const prior = try sign(a, dest.previous orelse return error.Invalid, input);
        signature = try std.fmt.allocPrint(a, "{s} {s}", .{ signature, prior });
    }
    const res = try send(a, io, uri, payload, &.{
        .{ .name = "Content-Type", .value = "application/json" },
        .{ .name = "webhook-id", .value = event },
        .{ .name = "webhook-timestamp", .value = stamp },
        .{ .name = "webhook-signature", .value = signature },
        .{ .name = "X-MCP-Subscription-Id", .value = req.sid },
    });
    if (req.verify == null) return std.fmt.allocPrint(a, "{d}", .{res.status});
    if (res.status < 200 or res.status >= 300 or res.body.len > 4096) return error.Rejected;
    const answer = try std.json.parseFromSliceLeaky(struct { challenge: Str }, a, res.body, .{ .ignore_unknown_fields = true });
    if (answer.challenge.len != 43 or !std.crypto.timing_safe.eql([43]u8, challenge, answer.challenge[0..43].*)) return error.Rejected;
    var next = dest;
    if (req.previous.len != 0) {
        const old = try open(a, key, req.sid, req.previous);
        if (!std.mem.eql(u8, old.url, dest.url)) return error.Invalid;
        if (!std.mem.eql(u8, old.secret, dest.secret)) {
            next.previous = old.secret;
            next.until = now + 300;
        } else if (old.until > now) {
            next.previous = old.previous;
            next.until = old.until;
        }
    }
    return seal(a, io, key, req.sid, next);
}

fn endpoint(url: Str) !std.Uri {
    if (!std.mem.startsWith(u8, url, "https://") or url.len > 4096) return error.Invalid;
    for (url) |c| if (c <= 32 or c >= 127 or c == '#' or c == '\\') return error.Invalid;
    const authority = std.mem.sliceTo(url[8..], '/');
    if (std.mem.findScalar(u8, std.mem.sliceTo(authority, '?'), '%') != null) return error.Invalid;
    const uri = try std.Uri.parse(url);
    if (uri.user != null or uri.password != null or (uri.port orelse 443) != 443) return error.Invalid;
    var buffer: [Host.max_len]u8 = undefined;
    _ = try Host.fromUri(uri, &buffer);
    return uri;
}

fn allowed(ip: Io.net.IpAddress) bool {
    switch (ip) {
        .ip4 => |v| {
            const b = v.bytes;
            return switch (b[0]) {
                0, 10, 127, 224...255 => false,
                100 => b[1] < 64 or b[1] >= 128,
                169 => b[1] != 254,
                172 => b[1] < 16 or b[1] > 31,
                192 => b[1] != 168 and !(b[1] == 0 and (b[2] == 0 or b[2] == 2)) and !(b[1] == 88 and b[2] == 99),
                198 => b[1] != 18 and b[1] != 19 and !(b[1] == 51 and b[2] == 100),
                203 => !(b[1] == 0 and b[2] == 113),
                else => true,
            };
        },
        .ip6 => |v| {
            // Only native global unicast. Exclude special-use, documentation,
            // Teredo and 6to4 prefixes, including IPv4 transition mechanisms.
            const n = std.mem.readInt(u32, v.bytes[0..4], .big);
            return n >> 29 == 1 and n & 0xfffffe00 != 0x20010000 and n != 0x20010db8 and n >> 16 != 0x2002 and n >> 12 != 0x3fff0;
        },
    }
}

// One HTTP client per process. Intercept resolution itself so the connector
// only receives checked addresses and still authenticates the original name.
var system_io: Io = undefined;
fn publicLookup(_: ?*anyopaque, host: Host, output: *Io.Queue(Host.LookupResult), opts: Host.LookupOptions) Host.LookupError!void {
    const io = system_io;
    defer output.close(io);
    var buf: [32]Host.LookupResult = undefined;
    var queue: Io.Queue(Host.LookupResult) = .init(&buf);
    try host.lookup(io, &queue, opts);
    var addrs: [32]Io.net.IpAddress = undefined;
    var count: usize = 0;
    while (queue.getOneUncancelable(io)) |result| switch (result) {
        .canonical_name => {},
        .address => |ip| {
            if (!allowed(ip)) return error.UnknownHostName;
            addrs[count] = ip;
            count += 1;
        },
    } else |_| {}
    if (count == 0) return error.NoAddressReturned;
    for (addrs[0..count]) |ip| output.putOneUncancelable(io, .{ .address = ip }) catch unreachable;
}

fn publicConnect(_: ?*anyopaque, ip: *const Io.net.IpAddress, opts: Io.net.IpAddress.ConnectOptions) Io.net.IpAddress.ConnectError!Io.net.Socket {
    if (!allowed(ip.*) or ip.getPort() != 443) return error.AccessDenied;
    return system_io.vtable.netConnectIp(system_io.userdata, ip, opts);
}

fn post(a: Allocator, io: Io, uri: std.Uri, payload: Str, headers: []const std.http.Header) !Response {
    system_io = io;
    var vtable = io.vtable.*;
    vtable.netLookup = publicLookup;
    vtable.netConnectIp = publicConnect;
    var client: std.http.Client = .{ .allocator = a, .io = .{ .userdata = io.userdata, .vtable = &vtable } };
    defer client.deinit();
    const buf = try a.alloc(u8, 4096);
    var writer = Io.Writer.fixed(buf);
    const response = try client.fetch(.{
        .location = .{ .uri = uri },
        .method = .POST,
        .payload = payload,
        .extra_headers = headers,
        .headers = .{ .accept_encoding = .{ .override = "identity" } },
        .redirect_behavior = .unhandled,
        .keep_alive = false,
        .response_writer = &writer,
    });
    return .{ .status = @backingInt(response.status), .body = writer.buffered() };
}

const testing = std.testing;
const fixture_secret = "whsec_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
const fixture_url = "https://events.example/test";
const fixture_key: [32]u8 = @splat(0);

test "legacy AES-GCM envelope, subscription binding and Standard Webhooks signature" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const legacy = "AAECAwQFBgcICQoL8+lGIGzftdngECaRjXDkI3sJ3v/R6fzYqrOFZv1ZakCYks/RbksR3ku1rvjLyWw4FNbgkpTo7oHtuBwCU8vy58F1q5LSAVvtB5ro1LAZ/XY+tKZB70SVAXaT7ixtn8BX4EH6HPbOtjZhqvNRt+n4tZaPVaZ7IQ==";
    const found = try open(a, fixture_key, "sid", legacy);
    try testing.expectEqualStrings(fixture_url, found.url);
    try testing.expectEqualStrings(fixture_secret, found.secret);
    try testing.expectError(error.AuthenticationFailed, open(a, fixture_key, "other", legacy));
    try testing.expectEqualStrings("v1,gYOehwQmMCBIA/KWIJhyhXG9jvv9CWRklSE5rWF/5Vk=", try sign(a, fixture_secret, "evt.123.{}"));
    try testing.expectError(error.Invalid, sign(a, "whsec_AAAA", "{}"));
}

test "only HTTPS port 443, no credentials or header injection" {
    _ = try endpoint(fixture_url);
    for ([_]Str{ "http://a.test", "https://a.test:99", "https://user@a.test", "https://a.test/#fragment", "https://a.test/\r\n", "https://a%20b.test", "https://a.test\\foo" }) |url| {
        if (endpoint(url)) |_| return error.ShouldReject else |_| {}
    }
    try testing.expect(!headerId("one\nheader"));
}

test "only public addresses may be offered to the TLS client" {
    for ([_]Str{ "0.0.0.0", "127.0.0.1", "169.254.169.254", "100.64.0.1", "192.168.2.1", "10.1.1.1", "172.20.1.1", "198.18.1.1", "224.0.0.1", "::", "::1", "fe80::1", "fc00::1", "::ffff:127.0.0.1", "64:ff9b::1", "2002:7f00:1::", "2001:db8::1", "2001::1" }) |ip| {
        try testing.expect(!allowed(try .parse(ip, 443)));
    }
    try testing.expect(allowed(try .parse("1.1.1.1", 443)));
    try testing.expect(allowed(try .parse("2001:4860:4860::8888", 443)));
}

const Mock = struct {
    var signatures: usize = 0;
    fn respond(_: Allocator, _: Io, _: std.Uri, body: Str, headers: []const std.http.Header) !Response {
        signatures = 1 + std.mem.countScalar(u8, headers[3].value, ' ');
        if (std.mem.startsWith(u8, headers[1].value, "verify_")) return .{ .status = 200, .body = body };
        return .{ .status = 204, .body = "" };
    }
    fn reject(_: Allocator, _: Io, _: std.Uri, _: Str, _: []const std.http.Header) !Response {
        return .{ .status = 200, .body = "{\"challenge\":\"no\"}" };
    }
};

test "verification, rotation, renewal and expiration" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testing.io;
    var req = Request{ .sid = "sid", .verify = .{ .url = fixture_url, .secret = fixture_secret } };
    try testing.expectError(error.Rejected, execute(a, io, fixture_key, req, Mock.reject));
    req.previous = try execute(a, io, fixture_key, req, Mock.respond);
    req.verify.?.secret = "whsec_AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=";
    req.previous = try execute(a, io, fixture_key, req, Mock.respond);
    const renewed = try execute(a, io, fixture_key, req, Mock.respond);
    try testing.expect(!std.mem.eql(u8, req.previous, renewed));
    var event = Request{ .sid = "sid", .sealed = renewed, .event = "evt", .payload = "{}" };
    try testing.expectEqualStrings("204", try execute(a, io, fixture_key, event, Mock.respond));
    try testing.expectEqual(@as(usize, 2), Mock.signatures);
    var dest = try open(a, fixture_key, "sid", renewed);
    dest.until = 1;
    event.sealed = try seal(a, io, fixture_key, "sid", dest);
    _ = try execute(a, io, fixture_key, event, Mock.respond);
    try testing.expectEqual(@as(usize, 1), Mock.signatures);
}

fn mixedLookup(_: ?*anyopaque, _: Host, q: *Io.Queue(Host.LookupResult), _: Host.LookupOptions) Host.LookupError!void {
    defer q.close(testing.io);
    for ([_]Str{ "1.1.1.1", "127.0.0.1" }) |addr| {
        const ip = Io.net.IpAddress.parse(addr, 443) catch unreachable;
        q.putOneUncancelable(testing.io, .{ .address = ip }) catch unreachable;
    }
}

test "reject a mixed answer before offering even its first public IP" {
    var vtable = testing.io.vtable.*;
    vtable.netLookup = mixedLookup;
    system_io = .{ .userdata = testing.io.userdata, .vtable = &vtable };
    defer system_io = undefined;
    var buf: [16]Host.LookupResult = undefined;
    var q: Io.Queue(Host.LookupResult) = .init(&buf);
    try testing.expectError(error.UnknownHostName, publicLookup(null, try Host.init("example.org"), &q, .{ .port = 443 }));
    try testing.expectError(error.Closed, q.getOneUncancelable(testing.io));
    const ip = try Io.net.IpAddress.parse("127.0.0.1", 443);
    try testing.expectError(error.AccessDenied, publicConnect(null, &ip, .{ .mode = .stream }));
}
