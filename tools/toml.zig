//! The part of TOML that rook.toml uses: `[table]` headers, `key = value`
//! lines and `#` comments, where a value is a basic string, an integer, a
//! boolean or an array of strings. Anything else is refused with its line.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Value = union(enum) {
    string: []const u8,
    integer: i64,
    boolean: bool,
    strings: []const []const u8,
};

pub const Entry = struct { key: []const u8, value: Value, line: usize };
pub const Table = struct { name: []const u8, entries: []const Entry, line: usize };

pub const Problem = error{Refused} || Allocator.Error;

pub const Context = struct {
    arena: Allocator,
    message: []const u8 = "",

    fn refuse(c: *Context, line: usize, comptime format: []const u8, args: anytype) Problem {
        c.message = try std.fmt.allocPrint(c.arena, "rook.toml:{d}: " ++ format, .{line} ++ args);
        return error.Refused;
    }
};

/// The tables of `text`, in order. Keys before any header are refused.
pub fn parse(c: *Context, text: []const u8) Problem![]const Table {
    var tables: std.ArrayList(Table) = .empty;
    var entries: std.ArrayList(Entry) = .empty;
    var current: ?Table = null;
    var p: Parser = .{ .c = c, .text = text };
    while (true) {
        p.skipBlank();
        if (p.at >= text.len) break;
        const line = p.line;
        if (text[p.at] == '[') {
            p.at += 1;
            const name = try p.bareKey();
            p.spaces();
            if (!p.eat(']')) return c.refuse(line, "expected ] after [{s}", .{name});
            try p.endOfLine();
            if (current) |table| try tables.append(c.arena, .{ .name = table.name, .entries = try entries.toOwnedSlice(c.arena), .line = table.line });
            for (tables.items) |table| if (std.mem.eql(u8, table.name, name)) return c.refuse(line, "[{s}] appears twice", .{name});
            current = .{ .name = name, .entries = &.{}, .line = line };
            continue;
        }
        if (current == null) return c.refuse(line, "put settings under a [table]", .{});
        const key = try p.bareKey();
        for (entries.items) |entry| if (std.mem.eql(u8, entry.key, key)) return c.refuse(line, "{s} appears twice", .{key});
        p.spaces();
        if (!p.eat('=')) return c.refuse(line, "expected = after {s}", .{key});
        p.spaces();
        const value = try p.value();
        try p.endOfLine();
        try entries.append(c.arena, .{ .key = key, .value = value, .line = line });
    }
    if (current) |table| try tables.append(c.arena, .{ .name = table.name, .entries = try entries.toOwnedSlice(c.arena), .line = table.line });
    return tables.items;
}

const Parser = struct {
    c: *Context,
    text: []const u8,
    at: usize = 0,
    line: usize = 1,

    fn peek(p: *Parser) ?u8 {
        return if (p.at < p.text.len) p.text[p.at] else null;
    }

    fn eat(p: *Parser, char: u8) bool {
        if (p.peek() != char) return false;
        p.at += 1;
        return true;
    }

    fn spaces(p: *Parser) void {
        while (p.peek()) |char| if (char == ' ' or char == '\t') {
            p.at += 1;
        } else break;
    }

    fn comment(p: *Parser) void {
        if (p.peek() != '#') return;
        while (p.peek()) |char| if (char != '\n') {
            p.at += 1;
        } else break;
    }

    /// Whitespace, newlines and comments.
    fn skipBlank(p: *Parser) void {
        while (true) {
            p.spaces();
            p.comment();
            if (p.peek() == '\r') p.at += 1;
            if (!p.eat('\n')) return;
            p.line += 1;
        }
    }

    fn endOfLine(p: *Parser) Problem!void {
        p.spaces();
        p.comment();
        _ = p.eat('\r');
        if (p.at < p.text.len and !p.eat('\n')) return p.c.refuse(p.line, "unexpected text after the value", .{});
        p.line += 1;
    }

    fn bareKey(p: *Parser) Problem![]const u8 {
        p.spaces();
        const start = p.at;
        while (p.peek()) |char| if (std.ascii.isAlphanumeric(char) or char == '_' or char == '-') {
            p.at += 1;
        } else break;
        if (p.at == start) return p.c.refuse(p.line, "expected a name", .{});
        return p.text[start..p.at];
    }

    fn value(p: *Parser) Problem!Value {
        const char = p.peek() orelse return p.c.refuse(p.line, "expected a value", .{});
        if (char == '"') return .{ .string = try p.string() };
        if (char == '[') return .{ .strings = try p.array() };
        if (std.mem.startsWith(u8, p.text[p.at..], "true")) {
            p.at += 4;
            return .{ .boolean = true };
        }
        if (std.mem.startsWith(u8, p.text[p.at..], "false")) {
            p.at += 5;
            return .{ .boolean = false };
        }
        const start = p.at;
        if (char == '-' or char == '+') p.at += 1;
        while (p.peek()) |digit| if (std.ascii.isDigit(digit) or digit == '_') {
            p.at += 1;
        } else break;
        const number = p.text[start..p.at];
        const integer = std.fmt.parseInt(i64, number, 10) catch return p.c.refuse(p.line, "expected a string, an integer, true, false or an array of strings", .{});
        return .{ .integer = integer };
    }

    fn string(p: *Parser) Problem![]const u8 {
        _ = p.eat('"');
        var out: std.ArrayList(u8) = .empty;
        while (true) {
            const char = p.peek() orelse return p.c.refuse(p.line, "unterminated string", .{});
            p.at += 1;
            switch (char) {
                '"' => return out.items,
                '\n' => return p.c.refuse(p.line, "unterminated string", .{}),
                '\\' => {
                    const escaped = p.peek() orelse return p.c.refuse(p.line, "unterminated string", .{});
                    p.at += 1;
                    try out.append(p.c.arena, switch (escaped) {
                        '"' => '"',
                        '\\' => '\\',
                        'n' => '\n',
                        't' => '\t',
                        else => return p.c.refuse(p.line, "unsupported escape \\{c}", .{escaped}),
                    });
                },
                else => try out.append(p.c.arena, char),
            }
        }
    }

    /// `[ "a", "b", ]`, possibly over several lines with comments.
    fn array(p: *Parser) Problem![]const []const u8 {
        _ = p.eat('[');
        var items: std.ArrayList([]const u8) = .empty;
        while (true) {
            p.skipBlank();
            if (p.eat(']')) return items.items;
            if (p.peek() != '"') return p.c.refuse(p.line, "arrays hold only strings", .{});
            try items.append(p.c.arena, try p.string());
            p.skipBlank();
            if (p.eat(']')) return items.items;
            if (!p.eat(',')) return p.c.refuse(p.line, "expected , or ] in the array", .{});
        }
    }
};

test "tables, values and comments" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var c: Context = .{ .arena = arena.allocator() };
    const tables = try parse(&c,
        \\# settings
        \\[app]
        \\entry = "app/main.roc" # trailing
        \\options = []
        \\inspect = ["routes",
        \\  "doctor", # why
        \\]
        \\
        \\[server]
        \\port = 3_000
        \\quiet = false
        \\name = "a \"b\""
    );
    try std.testing.expectEqual(2, tables.len);
    try std.testing.expectEqualStrings("app", tables[0].name);
    try std.testing.expectEqualStrings("app/main.roc", tables[0].entries[0].value.string);
    try std.testing.expectEqual(0, tables[0].entries[1].value.strings.len);
    try std.testing.expectEqualStrings("doctor", tables[0].entries[2].value.strings[1]);
    try std.testing.expectEqual(3000, tables[1].entries[0].value.integer);
    try std.testing.expectEqual(false, tables[1].entries[1].value.boolean);
    try std.testing.expectEqualStrings("a \"b\"", tables[1].entries[2].value.string);
}

test "refusals name the line" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "entry = \"x\"", "[app]\nentry = 'x'", "[app]\nentry = \"x", "[app]\n[app]", "[app]\na = 1\na = 2", "[app]\na = 1 2", "[app]\na = [1]" }) |text| {
        var c: Context = .{ .arena = arena.allocator() };
        try std.testing.expectError(error.Refused, parse(&c, text));
        try std.testing.expect(std.mem.startsWith(u8, c.message, "rook.toml:"));
    }
}
