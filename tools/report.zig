const std = @import("std");
const Value = std.json.Value;
const Allocator = std.mem.Allocator;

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
