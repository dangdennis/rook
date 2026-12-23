//! Rook's route catalog as a table or an OpenAPI 3.1 document. A Rook app run with
//! ROOK_INSPECT=routes prints its catalog as JSON and exits.
const std = @import("std");
const Allocator = std.mem.Allocator;
const json = std.json;
const Value = json.Value;
const ObjectMap = json.ObjectMap;

/// A catalog or schema the document cannot describe; `message` says why.
pub const Problem = error{Refused} || Allocator.Error;

pub const Context = struct {
    arena: Allocator,
    message: []const u8 = "",

    fn refuse(self: *Context, comptime format: []const u8, args: anytype) Problem {
        self.message = try std.fmt.allocPrint(self.arena, format, args);
        return error.Refused;
    }

    fn object(self: *Context) ObjectMap {
        _ = self;
        return .empty;
    }
};

/// A `METHOD GUARD PATH NAME` table, padded into columns. GUARD is `yes` for a
/// route behind an unconditional guard; `public` leaves those out.
pub fn table(c: *Context, catalog_text: []const u8, public: bool) Problem![]const u8 {
    const catalog = try parse(c, catalog_text, true);
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(c.arena, "METHOD  GUARD  PATH                             NAME\n");
    for (try items(c, catalog)) |action| {
        const method = try text(c, try field(c, action, "method"));
        const path = try text(c, try field(c, action, "path"));
        const name = try text(c, try field(c, action, "name"));
        const guarded = try field(c, action, "guarded");
        if (guarded != .bool) return c.refuse("Expected guarded to be true or false in the route catalog", .{});
        if (public and guarded.bool) continue;
        try pad(c, &out, method, 7);
        try out.append(c.arena, ' ');
        try pad(c, &out, if (guarded.bool) "yes" else "none", 6);
        try out.append(c.arena, ' ');
        try pad(c, &out, path, 32);
        try out.print(c.arena, " {s}\n", .{name});
    }
    return out.items;
}

fn pad(c: *Context, out: *std.ArrayList(u8), value: []const u8, width: usize) Allocator.Error!void {
    try out.appendSlice(c.arena, value);
    const length = std.unicode.utf8CountCodepoints(value) catch value.len;
    if (length < width) try out.appendNTimes(c.arena, ' ', width - length);
}

/// The OpenAPI document for the catalog, titled `title`, as indented JSON.
pub fn openapi(c: *Context, title: []const u8, catalog_text: []const u8) Problem![]const u8 {
    const catalog = try parse(c, catalog_text, true);
    var paths = c.object();
    var names: std.StringHashMapUnmanaged(void) = .empty;
    for (try items(c, catalog)) |action| {
        const name_value = try field(c, action, "name");
        const name_key: ?[]const u8 = if (name_value == .string) name_value.string else null;
        if (!truthy(name_value) or (name_key != null and names.contains(name_key.?)))
            return c.refuse("Missing or duplicate operationId: {s}", .{try repr(c, name_value)});
        try names.put(c.arena, name_key orelse try repr(c, name_value), {});
        const operation_id = name_key orelse "";

        var params: std.ArrayList(Value) = .empty;
        const captures = try items(c, try field(c, action, "params"));
        var segments: std.ArrayList([]const u8) = .empty;
        var split = std.mem.splitScalar(u8, try text(c, try field(c, action, "path")), '/');
        while (split.next()) |segment| try segments.append(c.arena, segment);
        for (captures) |item| {
            const key = try text(c, try field(c, item, "name"));
            const star = try std.mem.concat(c.arena, u8, &.{ "*", key });
            const wildcard = indexOf(segments.items, star) != null;
            const wanted = if (wildcard) star else try std.mem.concat(c.arena, u8, &.{ ":", key });
            const at = indexOf(segments.items, wanted) orelse return c.refuse("{s} is not in list", .{try quoted(c, wanted)});
            segments.items[at] = try std.mem.concat(c.arena, u8, &.{ "{", key, "}" });
            var param = c.object();
            try param.put(c.arena, "in", .{ .string = "path" });
            try param.put(c.arena, "name", .{ .string = key });
            try param.put(c.arena, "required", .{ .bool = true });
            try param.put(c.arena, "schema", try parseSchema(c, try text(c, try field(c, item, "schema"))));
            if (wildcard) try param.put(c.arena, "x-rook-wildcard", .{ .bool = true });
            try params.append(c.arena, .{ .object = param });
        }
        const path = try std.mem.join(c.arena, "/", segments.items);
        for (try items(c, try field(c, action, "query"))) |query| {
            var param = c.object();
            try param.put(c.arena, "in", .{ .string = "query" });
            try param.put(c.arena, "name", try field(c, query, "name"));
            try param.put(c.arena, "required", try field(c, query, "required"));
            try param.put(c.arena, "schema", try parseSchema(c, try text(c, try field(c, query, "schema"))));
            try params.append(c.arena, .{ .object = param });
        }
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        for (params.items) |param| {
            const where = try text(c, param.object.get("in").?);
            const pname = try repr(c, param.object.get("name").?);
            try seen.put(c.arena, try std.mem.concat(c.arena, u8, &.{ where, "\x00", pname }), {});
        }
        if (seen.count() != params.items.len) return c.refuse("Duplicate parameter in {s}", .{operation_id});

        var operation = c.object();
        try operation.put(c.arena, "operationId", name_value);
        try operation.put(c.arena, "responses", .null); // filled below, in this position
        var responses = c.object();
        const declared = try items(c, try field(c, action, "responses"));
        if (declared.len == 0) {
            var default = c.object();
            try default.put(c.arena, "description", .{ .string = "Application response" });
            try responses.put(c.arena, "default", .{ .object = default });
        }
        if (params.items.len > 0) {
            var list = json.Array.init(c.arena);
            try list.appendSlice(params.items);
            try operation.put(c.arena, "parameters", .{ .array = list });
        }
        const body = try field(c, action, "body");
        if (truthy(body)) {
            var request = c.object();
            try request.put(c.arena, "required", .{ .bool = true });
            try request.put(c.arena, "content", try content(c, try items(c, body), operation_id));
            try operation.put(c.arena, "requestBody", .{ .object = request });
        }
        for (declared) |declaration| {
            const status_value = try field(c, declaration, "status");
            if (status_value != .integer) return c.refuse("Expected an integer status in {s}", .{operation_id});
            const status = status_value.integer;
            const key = try std.fmt.allocPrint(c.arena, "{d}", .{status});
            if (responses.contains(key)) return c.refuse("Duplicate response status {d} in {s}", .{ status, operation_id });
            var response = c.object();
            const description = if (phrase(status)) |p| p else try std.fmt.allocPrint(c.arena, "HTTP {d}", .{status});
            try response.put(c.arena, "description", .{ .string = description });
            const formats = try field(c, declaration, "content");
            if (truthy(formats)) try response.put(c.arena, "content", try content(c, try items(c, formats), operation_id));
            if (truthy(try field(c, declaration, "location"))) {
                var string = c.object();
                try string.put(c.arena, "type", .{ .string = "string" });
                var schema = c.object();
                try schema.put(c.arena, "schema", .{ .object = string });
                var headers = c.object();
                try headers.put(c.arena, "Location", .{ .object = schema });
                try response.put(c.arena, "headers", .{ .object = headers });
            }
            try responses.put(c.arena, key, .{ .object = response });
        }
        try operation.put(c.arena, "responses", .{ .object = responses });

        const entry = try paths.getOrPut(c.arena, path);
        if (!entry.found_existing) entry.value_ptr.* = .{ .object = c.object() };
        const method = try text(c, try field(c, action, "method"));
        const verb = if (std.mem.eql(u8, method, "*")) "x-rook-any" else try std.ascii.allocLowerString(c.arena, method);
        if (entry.value_ptr.object.contains(verb)) return c.refuse("Duplicate endpoint {s} {s}", .{ verb, path });
        try entry.value_ptr.object.put(c.arena, verb, .{ .object = operation });
    }
    var info = c.object();
    try info.put(c.arena, "title", .{ .string = title });
    try info.put(c.arena, "version", .{ .string = "1.0.0" });
    var document = c.object();
    try document.put(c.arena, "openapi", .{ .string = "3.1.0" });
    try document.put(c.arena, "info", .{ .object = info });
    try document.put(c.arena, "paths", .{ .object = paths });
    var out: std.ArrayList(u8) = .empty;
    try write(c.arena, &out, .{ .object = document }, 0);
    try out.append(c.arena, '\n');
    return out.items;
}

fn content(c: *Context, formats: []const Value, operation_id: []const u8) Problem!Value {
    var result = c.object();
    for (formats) |declaration| {
        const media = try text(c, try field(c, declaration, "media"));
        const semicolon = std.mem.indexOfScalar(u8, media, ';') orelse media.len;
        const normal = try std.mem.concat(c.arena, u8, &.{ try std.ascii.allocLowerString(c.arena, media[0..semicolon]), media[semicolon..] });
        if (result.contains(normal)) return c.refuse("Duplicate media type {s} in {s}", .{ normal, operation_id });
        var entry = c.object();
        try entry.put(c.arena, "schema", try parseSchema(c, try text(c, try field(c, declaration, "schema"))));
        try result.put(c.arena, normal, .{ .object = entry });
    }
    return .{ .object = result };
}

/// A JSON Schema from its text, checked for mistakes the catalog rejects.
pub fn parseSchema(c: *Context, raw: []const u8) Problem!Value {
    const schema = json.parseFromSliceLeaky(Value, c.arena, raw, .{ .parse_numbers = false, .duplicate_field_behavior = .use_last }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return c.refuse("Invalid JSON in schema: {s}", .{raw}),
    };
    try check(c, schema);
    return schema;
}

fn check(c: *Context, schema: Value) Problem!void {
    if (schema == .bool) return;
    if (schema != .object) return c.refuse("Expected a JSON Schema object or boolean", .{});
    const s = schema.object;
    var required: []const Value = &.{};
    if (s.get("required")) |value| {
        if (value != .array) return c.refuse("Schema required must be an array of property names", .{});
        required = value.array.items;
        for (required) |key| if (key != .string) return c.refuse("Schema required must be an array of property names", .{});
        for (required, 0..) |key, i| for (required[0..i]) |earlier| {
            if (std.mem.eql(u8, key.string, earlier.string)) return c.refuse("Duplicate required property", .{});
        };
    }
    const closed = if (s.get("additionalProperties")) |value| value == .bool and !value.bool else false;
    if (closed and !truthy(s.get("patternProperties") orelse .null)) {
        var missing: std.ArrayList([]const u8) = .empty;
        const properties = s.get("properties");
        for (required) |key| {
            const present = if (properties) |p| p == .object and p.object.contains(key.string) else false;
            if (!present) try missing.append(c.arena, key.string);
        }
        if (missing.items.len > 0) {
            std.mem.sort([]const u8, missing.items, {}, lessThan);
            var listed: std.ArrayList(u8) = .empty;
            try listed.append(c.arena, '[');
            for (missing.items, 0..) |key, i| {
                if (i > 0) try listed.appendSlice(c.arena, ", ");
                try listed.appendSlice(c.arena, try quoted(c, key));
            }
            try listed.append(c.arena, ']');
            return c.refuse("Required properties excluded by closed schema: {s}", .{listed.items});
        }
    }
    for ([_][]const u8{ "properties", "patternProperties", "$defs", "dependentSchemas" }) |key| {
        const children = s.get(key) orelse continue;
        if (children != .object) return c.refuse("Schema {s} must be an object", .{key});
        for (children.object.values()) |child| try check(c, child);
    }
    for ([_][]const u8{ "items", "contains", "additionalProperties", "if", "then", "else", "not", "propertyNames", "unevaluatedProperties", "unevaluatedItems" }) |key| {
        if (s.get(key)) |child| try check(c, child);
    }
    for ([_][]const u8{ "allOf", "anyOf", "oneOf", "prefixItems" }) |key| {
        const children = s.get(key) orelse continue;
        switch (children) {
            .array => |list| for (list.items) |child| try check(c, child),
            else => return c.refuse("Schema {s} must be an array", .{key}),
        }
    }
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn parse(c: *Context, raw: []const u8, numbers: bool) Problem!Value {
    return json.parseFromSliceLeaky(Value, c.arena, raw, .{ .parse_numbers = numbers, .duplicate_field_behavior = .use_last }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return c.refuse("Invalid route catalog JSON: {t}", .{err}),
    };
}

fn items(c: *Context, value: Value) Problem![]const Value {
    if (value != .array) return c.refuse("Expected a JSON array in the route catalog", .{});
    return value.array.items;
}

fn field(c: *Context, value: Value, key: []const u8) Problem!Value {
    if (value != .object) return c.refuse("Expected a JSON object in the route catalog", .{});
    return value.object.get(key) orelse c.refuse("Missing {s} in the route catalog", .{try quoted(c, key)});
}

fn text(c: *Context, value: Value) Problem![]const u8 {
    if (value != .string) return c.refuse("Expected a string in the route catalog", .{});
    return value.string;
}

fn indexOf(list: []const []const u8, wanted: []const u8) ?usize {
    for (list, 0..) |item, i| if (std.mem.eql(u8, item, wanted)) return i;
    return null;
}

/// Whether a JSON value is present: not null, false, zero or empty.
fn truthy(value: Value) bool {
    return switch (value) {
        .null => false,
        .bool => |b| b,
        .integer => |i| i != 0,
        .float => |f| f != 0,
        .number_string => |s| (std.fmt.parseFloat(f64, s) catch 1) != 0,
        .string => |s| s.len > 0,
        .array => |a| a.items.len > 0,
        .object => |o| o.count() > 0,
    };
}

/// A JSON value as error messages quote it.
fn repr(c: *Context, value: Value) Allocator.Error![]const u8 {
    return switch (value) {
        .string => |s| quoted(c, s),
        else => blk: {
            var out: std.ArrayList(u8) = .empty;
            try write(c.arena, &out, value, null);
            break :blk out.items;
        },
    };
}

/// `text` in single quotes, or in double quotes when that avoids escaping.
fn quoted(c: *Context, s: []const u8) Allocator.Error![]const u8 {
    const quote: u8 = if (std.mem.indexOfScalar(u8, s, '\'') != null and std.mem.indexOfScalar(u8, s, '"') == null) '"' else '\'';
    var out: std.ArrayList(u8) = .empty;
    try out.append(c.arena, quote);
    for (s) |byte| switch (byte) {
        '\\' => try out.appendSlice(c.arena, "\\\\"),
        '\n' => try out.appendSlice(c.arena, "\\n"),
        '\r' => try out.appendSlice(c.arena, "\\r"),
        '\t' => try out.appendSlice(c.arena, "\\t"),
        else => {
            if (byte == quote) try out.append(c.arena, '\\');
            if (byte < 0x20 or byte == 0x7f) try out.print(c.arena, "\\x{x:0>2}", .{byte}) else try out.append(c.arena, byte);
        },
    };
    try out.append(c.arena, quote);
    return out.items;
}

/// `value` as ASCII JSON: on one line when `indent` is null, otherwise indented two
/// spaces a level from level `indent`.
pub fn write(arena: Allocator, out: *std.ArrayList(u8), value: Value, indent: ?usize) Allocator.Error!void {
    switch (value) {
        .null => try out.appendSlice(arena, "null"),
        .bool => |b| try out.appendSlice(arena, if (b) "true" else "false"),
        .integer => |i| try out.print(arena, "{d}", .{i}),
        .float => |f| if (@floor(f) == f and @abs(f) < 1e16) try out.print(arena, "{d}.0", .{f}) else try out.print(arena, "{d}", .{f}),
        .number_string => |s| try out.appendSlice(arena, s),
        .string => |s| try writeString(arena, out, s),
        .array => |list| {
            if (list.items.len == 0) return out.appendSlice(arena, "[]");
            try out.append(arena, '[');
            for (list.items, 0..) |item, i| {
                if (i > 0) try out.appendSlice(arena, if (indent == null) ", " else ",");
                try newline(arena, out, indent, 1);
                try write(arena, out, item, if (indent) |n| n + 1 else null);
            }
            try newline(arena, out, indent, 0);
            try out.append(arena, ']');
        },
        .object => |map| {
            if (map.count() == 0) return out.appendSlice(arena, "{}");
            try out.append(arena, '{');
            for (map.keys(), map.values(), 0..) |key, item, i| {
                if (i > 0) try out.appendSlice(arena, if (indent == null) ", " else ",");
                try newline(arena, out, indent, 1);
                try writeString(arena, out, key);
                try out.appendSlice(arena, ": ");
                try write(arena, out, item, if (indent) |n| n + 1 else null);
            }
            try newline(arena, out, indent, 0);
            try out.append(arena, '}');
        },
    }
}

fn newline(arena: Allocator, out: *std.ArrayList(u8), indent: ?usize, extra: usize) Allocator.Error!void {
    const level = indent orelse return;
    try out.append(arena, '\n');
    try out.appendNTimes(arena, ' ', 2 * (level + extra));
}

/// A JSON string with everything outside printable ASCII escaped.
pub fn writeString(arena: Allocator, out: *std.ArrayList(u8), s: []const u8) Allocator.Error!void {
    try out.append(arena, '"');
    var view = std.unicode.Utf8View.initUnchecked(s);
    var points = view.iterator();
    while (points.nextCodepoint()) |point| switch (point) {
        '"' => try out.appendSlice(arena, "\\\""),
        '\\' => try out.appendSlice(arena, "\\\\"),
        '\n' => try out.appendSlice(arena, "\\n"),
        '\r' => try out.appendSlice(arena, "\\r"),
        '\t' => try out.appendSlice(arena, "\\t"),
        0x08 => try out.appendSlice(arena, "\\b"),
        0x0c => try out.appendSlice(arena, "\\f"),
        ' '...'!', '#'...'[', ']'...'~' => try out.append(arena, @intCast(point)),
        else => if (point > 0xffff) {
            const v = point - 0x10000;
            try out.print(arena, "\\u{x:0>4}\\u{x:0>4}", .{ 0xd800 + (v >> 10), 0xdc00 + (v & 0x3ff) });
        } else try out.print(arena, "\\u{x:0>4}", .{point}),
    };
    try out.append(arena, '"');
}

/// The standard reason phrase of a status code.
fn phrase(status: i64) ?[]const u8 {
    const phrases = [_]struct { i64, []const u8 }{
        .{ 100, "Continue" },                .{ 101, "Switching Protocols" },             .{ 102, "Processing" },
        .{ 103, "Early Hints" },             .{ 200, "OK" },                              .{ 201, "Created" },
        .{ 202, "Accepted" },                .{ 203, "Non-Authoritative Information" },   .{ 204, "No Content" },
        .{ 205, "Reset Content" },           .{ 206, "Partial Content" },                 .{ 207, "Multi-Status" },
        .{ 208, "Already Reported" },        .{ 226, "IM Used" },                         .{ 300, "Multiple Choices" },
        .{ 301, "Moved Permanently" },       .{ 302, "Found" },                           .{ 303, "See Other" },
        .{ 304, "Not Modified" },            .{ 305, "Use Proxy" },                       .{ 307, "Temporary Redirect" },
        .{ 308, "Permanent Redirect" },      .{ 400, "Bad Request" },                     .{ 401, "Unauthorized" },
        .{ 402, "Payment Required" },        .{ 403, "Forbidden" },                       .{ 404, "Not Found" },
        .{ 405, "Method Not Allowed" },      .{ 406, "Not Acceptable" },                  .{ 407, "Proxy Authentication Required" },
        .{ 408, "Request Timeout" },         .{ 409, "Conflict" },                        .{ 410, "Gone" },
        .{ 411, "Length Required" },         .{ 412, "Precondition Failed" },             .{ 413, "Content Too Large" },
        .{ 414, "URI Too Long" },            .{ 415, "Unsupported Media Type" },          .{ 416, "Range Not Satisfiable" },
        .{ 417, "Expectation Failed" },      .{ 418, "I'm a Teapot" },                    .{ 421, "Misdirected Request" },
        .{ 422, "Unprocessable Content" },   .{ 423, "Locked" },                          .{ 424, "Failed Dependency" },
        .{ 425, "Too Early" },               .{ 426, "Upgrade Required" },                .{ 428, "Precondition Required" },
        .{ 429, "Too Many Requests" },       .{ 431, "Request Header Fields Too Large" }, .{ 451, "Unavailable For Legal Reasons" },
        .{ 500, "Internal Server Error" },   .{ 501, "Not Implemented" },                 .{ 502, "Bad Gateway" },
        .{ 503, "Service Unavailable" },     .{ 504, "Gateway Timeout" },                 .{ 505, "HTTP Version Not Supported" },
        .{ 506, "Variant Also Negotiates" }, .{ 507, "Insufficient Storage" },            .{ 508, "Loop Detected" },
        .{ 510, "Not Extended" },            .{ 511, "Network Authentication Required" },
    };
    for (phrases) |entry| if (entry[0] == status) return entry[1];
    return null;
}

test openapi {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    var c: Context = .{ .arena = state.allocator() };
    const catalog =
        \\[{"method":"GET","path":"/shops/:shop/items/*rest","name":"items.show",
        \\  "params":[{"name":"shop","schema":"true"},{"name":"rest","schema":"{\"type\":\"string\"}"}],"query":[{"name":"q","required":false,"schema":"{\"minimum\":1.5}"}],
        \\  "body":[],"responses":[{"status":200,"content":[{"media":"Text/HTML; charset=utf-8","schema":"{}"}],"location":false},
        \\  {"status":299,"content":[],"location":true}]}]
    ;
    try std.testing.expectEqualStrings(
        \\{
        \\  "openapi": "3.1.0",
        \\  "info": {
        \\    "title": "caf\u00e9",
        \\    "version": "1.0.0"
        \\  },
        \\  "paths": {
        \\    "/shops/{shop}/items/{rest}": {
        \\      "get": {
        \\        "operationId": "items.show",
        \\        "responses": {
        \\          "200": {
        \\            "description": "OK",
        \\            "content": {
        \\              "text/html; charset=utf-8": {
        \\                "schema": {}
        \\              }
        \\            }
        \\          },
        \\          "299": {
        \\            "description": "HTTP 299",
        \\            "headers": {
        \\              "Location": {
        \\                "schema": {
        \\                  "type": "string"
        \\                }
        \\              }
        \\            }
        \\          }
        \\        },
        \\        "parameters": [
        \\          {
        \\            "in": "path",
        \\            "name": "shop",
        \\            "required": true,
        \\            "schema": true
        \\          },
        \\          {
        \\            "in": "path",
        \\            "name": "rest",
        \\            "required": true,
        \\            "schema": {
        \\              "type": "string"
        \\            },
        \\            "x-rook-wildcard": true
        \\          },
        \\          {
        \\            "in": "query",
        \\            "name": "q",
        \\            "required": false,
        \\            "schema": {
        \\              "minimum": 1.5
        \\            }
        \\          }
        \\        ]
        \\      }
        \\    }
        \\  }
        \\}
        \\
    , try openapi(&c, "café", catalog));
    try std.testing.expectError(error.Refused, openapi(&c, "x", "[{\"method\":\"GET\",\"path\":\"/\",\"name\":\"\",\"params\":[],\"query\":[],\"body\":[],\"responses\":[]}]"));
    try std.testing.expectEqualStrings("Missing or duplicate operationId: ''", c.message);
    try std.testing.expectError(error.Refused, parseSchema(&c, "{\"additionalProperties\":false,\"required\":[\"b\",\"a\"]}"));
    try std.testing.expectEqualStrings("Required properties excluded by closed schema: ['a', 'b']", c.message);
}
