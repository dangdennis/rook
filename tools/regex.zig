//! A small backtracking regular expression engine for the patterns Rook's generators
//! use: literals, `.`, classes, `\s \S \w \W \d \D \b \B`, anchors `^ $ \A \Z`,
//! capturing and `(?:...)` groups, lookahead `(?=...)` and `(?!...)`, alternation, and
//! greedy or lazy `* + ? {m} {m,} {m,n}`. Bytes, not code points: `\w` and `\s` are
//! their ASCII sets. No lookbehind, no backreferences.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Flags = struct {
    /// `^` and `$` also match at line breaks.
    multiline: bool = false,
    /// `.` also matches a line break.
    dotall: bool = false,
};

pub const Error = error{ BadPattern, OutOfMemory };

const Set = std.StaticBitSet(256);

const Assertion = enum { line_start, line_end, text_start, text_end, word, not_word };

const Inst = union(enum) {
    byte: u8,
    set: Set,
    any,
    assert: Assertion,
    /// Try the first target, then the second.
    split: [2]u32,
    jump: u32,
    save: u32,
    /// The lookahead's program follows; `next` is where matching continues.
    look: struct { negate: bool, next: u32 },
    match,
};

const Node = union(enum) {
    empty,
    byte: u8,
    set: Set,
    any,
    assert: Assertion,
    group: struct { node: *Node, index: ?u32 },
    look: struct { node: *Node, negate: bool },
    concat: []*Node,
    alt: []*Node,
    repeat: struct { node: *Node, min: u32, max: ?u32, greedy: bool },
};

pub const Regex = struct {
    program: []const Inst,
    groups: u32,
    flags: Flags,

    pub fn compile(arena: Allocator, pattern: []const u8, flags: Flags) Error!Regex {
        var parser: Parser = .{ .arena = arena, .text = pattern };
        const root = try parser.alternation();
        if (parser.at < pattern.len) return error.BadPattern;
        var emitter: Emitter = .{ .arena = arena };
        try emitter.emit(root);
        try emitter.add(.match);
        return .{ .program = emitter.code.items, .groups = parser.groups, .flags = flags };
    }

    /// A match starting exactly at `start`.
    pub fn matchAt(self: Regex, arena: Allocator, text: []const u8, start: usize) ?Match {
        var m = Matcher.init(self, arena, text) catch return null;
        const end = m.run(0, start) orelse return null;
        return m.result(start, end);
    }

    /// The first match at or after `start`.
    pub fn search(self: Regex, arena: Allocator, text: []const u8, start: usize) ?Match {
        var m = Matcher.init(self, arena, text) catch return null;
        var at = start;
        while (at <= text.len) : (at += 1) {
            @memset(m.captures, null);
            if (m.run(0, at)) |end| return m.result(at, end);
        }
        return null;
    }

    /// A match of the whole of `text`.
    pub fn fullMatch(self: Regex, arena: Allocator, text: []const u8) ?Match {
        var m = Matcher.init(self, arena, text) catch return null;
        m.full = true;
        const end = m.run(0, 0) orelse return null;
        return m.result(0, end);
    }

    /// Every non-overlapping match, left to right.
    pub fn all(self: Regex, arena: Allocator, text: []const u8) Allocator.Error![]Match {
        var found: std.ArrayList(Match) = .empty;
        var at: usize = 0;
        while (at <= text.len) {
            const m = self.search(arena, text, at) orelse break;
            try found.append(arena, m);
            at = if (m.end > m.start) m.end else m.end + 1;
        }
        return found.items;
    }

    /// `text` with each match replaced by `replacement(context, match)`, and the number
    /// of replacements, at most `count` when it is not null.
    pub fn replace(
        self: Regex,
        arena: Allocator,
        text: []const u8,
        count: ?usize,
        context: anytype,
        comptime replacement: fn (@TypeOf(context), Match) Allocator.Error![]const u8,
    ) Allocator.Error!struct { []const u8, usize } {
        var out: std.ArrayList(u8) = .empty;
        var copied: usize = 0;
        var n: usize = 0;
        for (try self.all(arena, text)) |m| {
            if (count) |limit| if (n == limit) break;
            try out.appendSlice(arena, text[copied..m.start]);
            try out.appendSlice(arena, try replacement(context, m));
            copied = m.end;
            n += 1;
        }
        try out.appendSlice(arena, text[copied..]);
        return .{ out.items, n };
    }
};

pub const Match = struct {
    text: []const u8,
    start: usize,
    end: usize,
    /// Start and end offsets of each group; group 0 is the whole match.
    spans: []const ?[2]usize,

    /// The text of group `index`, or null when it did not take part.
    pub fn group(self: Match, index: usize) ?[]const u8 {
        const span = self.spans[index] orelse return null;
        return self.text[span[0]..span[1]];
    }

    pub fn slice(self: Match) []const u8 {
        return self.text[self.start..self.end];
    }
};

/// `text` as a pattern that matches it literally.
pub fn escape(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (text) |c| {
        if (std.mem.indexOfScalar(u8, "()[]{}?*+-|^$\\.&~# \t\n\r\x0b\x0c", c) != null) try out.append(arena, '\\');
        try out.append(arena, c);
    }
    return out.items;
}

fn isWord(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

fn classOf(letter: u8) ?Set {
    var set = Set.empty;
    switch (std.ascii.toLower(letter)) {
        'd' => for ('0'..'9' + 1) |c| set.set(c),
        's' => for (" \t\n\r\x0b\x0c") |c| set.set(c),
        'w' => for (0..256) |c| {
            if (isWord(@intCast(c))) set.set(c);
        },
        else => return null,
    }
    if (std.ascii.isUpper(letter)) set.toggleAll();
    return set;
}

fn escapedByte(letter: u8) ?u8 {
    return switch (letter) {
        'n' => '\n',
        't' => '\t',
        'r' => '\r',
        'f' => '\x0c',
        'v' => '\x0b',
        'a' => '\x07',
        '0' => 0,
        else => if (std.ascii.isAlphanumeric(letter)) null else letter,
    };
}

const Parser = struct {
    arena: Allocator,
    text: []const u8,
    at: usize = 0,
    groups: u32 = 0,

    fn peek(self: *Parser) ?u8 {
        return if (self.at < self.text.len) self.text[self.at] else null;
    }

    fn node(self: *Parser, value: Node) Error!*Node {
        const result = try self.arena.create(Node);
        result.* = value;
        return result;
    }

    fn alternation(self: *Parser) Error!*Node {
        var branches: std.ArrayList(*Node) = .empty;
        try branches.append(self.arena, try self.sequence());
        while (self.peek() == '|') {
            self.at += 1;
            try branches.append(self.arena, try self.sequence());
        }
        if (branches.items.len == 1) return branches.items[0];
        return self.node(.{ .alt = branches.items });
    }

    fn sequence(self: *Parser) Error!*Node {
        var items: std.ArrayList(*Node) = .empty;
        while (self.peek()) |c| {
            if (c == '|' or c == ')') break;
            try items.append(self.arena, try self.quantified(try self.atom()));
        }
        if (items.items.len == 0) return self.node(.empty);
        if (items.items.len == 1) return items.items[0];
        return self.node(.{ .concat = items.items });
    }

    fn quantified(self: *Parser, inner: *Node) Error!*Node {
        const c = self.peek() orelse return inner;
        var min: u32 = 0;
        var max: ?u32 = null;
        switch (c) {
            '*' => self.at += 1,
            '+' => {
                self.at += 1;
                min = 1;
            },
            '?' => {
                self.at += 1;
                max = 1;
            },
            '{' => {
                const bounds = self.braces() orelse return inner;
                min, max = bounds;
            },
            else => return inner,
        }
        var greedy = true;
        if (self.peek() == '?') {
            self.at += 1;
            greedy = false;
        }
        return self.node(.{ .repeat = .{ .node = inner, .min = min, .max = max, .greedy = greedy } });
    }

    /// `{m}`, `{m,}`, `{,n}` or `{m,n}`; anything else is a literal brace.
    fn braces(self: *Parser) ?struct { u32, ?u32 } {
        const rest = self.text[self.at..];
        const close = std.mem.indexOfScalar(u8, rest, '}') orelse return null;
        const body = rest[1..close];
        const comma = std.mem.indexOfScalar(u8, body, ',');
        const low_text = if (comma) |i| body[0..i] else body;
        const high_text = if (comma) |i| body[i + 1 ..] else body;
        for (body) |c| if (!std.ascii.isDigit(c) and c != ',') return null;
        if (body.len == 0 or (comma != null and std.mem.count(u8, body, ",") > 1)) return null;
        const low = if (low_text.len == 0) 0 else std.fmt.parseInt(u32, low_text, 10) catch return null;
        const high: ?u32 = if (high_text.len == 0) null else std.fmt.parseInt(u32, high_text, 10) catch return null;
        self.at += close + 1;
        return .{ low, high };
    }

    fn atom(self: *Parser) Error!*Node {
        const c = self.text[self.at];
        self.at += 1;
        switch (c) {
            '(' => {
                var negate = false;
                var look = false;
                var index: ?u32 = null;
                if (std.mem.startsWith(u8, self.text[self.at..], "?:")) {
                    self.at += 2;
                } else if (std.mem.startsWith(u8, self.text[self.at..], "?=") or std.mem.startsWith(u8, self.text[self.at..], "?!")) {
                    look = true;
                    negate = self.text[self.at + 1] == '!';
                    self.at += 2;
                } else if (self.peek() == '?') {
                    return error.BadPattern;
                } else {
                    self.groups += 1;
                    index = self.groups;
                }
                const inner = try self.alternation();
                if (self.peek() != ')') return error.BadPattern;
                self.at += 1;
                if (look) return self.node(.{ .look = .{ .node = inner, .negate = negate } });
                return self.node(.{ .group = .{ .node = inner, .index = index } });
            },
            '[' => return self.node(.{ .set = try self.class() }),
            '.' => return self.node(.any),
            '^' => return self.node(.{ .assert = .line_start }),
            '$' => return self.node(.{ .assert = .line_end }),
            '*', '+', '?' => return error.BadPattern,
            '\\' => {
                const letter = self.peek() orelse return error.BadPattern;
                self.at += 1;
                if (classOf(letter)) |set| return self.node(.{ .set = set });
                const assertion: ?Assertion = switch (letter) {
                    'b' => .word,
                    'B' => .not_word,
                    'A' => .text_start,
                    'Z' => .text_end,
                    else => null,
                };
                if (assertion) |a| return self.node(.{ .assert = a });
                return self.node(.{ .byte = escapedByte(letter) orelse return error.BadPattern });
            },
            else => return self.node(.{ .byte = c }),
        }
    }

    fn class(self: *Parser) Error!Set {
        var set = Set.empty;
        var negate = false;
        if (self.peek() == '^') {
            negate = true;
            self.at += 1;
        }
        var first = true;
        while (true) : (first = false) {
            const c = self.peek() orelse return error.BadPattern;
            if (c == ']' and !first) {
                self.at += 1;
                break;
            }
            self.at += 1;
            var low = c;
            if (c == '\\') {
                const letter = self.peek() orelse return error.BadPattern;
                self.at += 1;
                if (classOf(letter)) |more| {
                    set.setUnion(more);
                    continue;
                }
                low = escapedByte(letter) orelse return error.BadPattern;
            }
            if (self.peek() == '-' and self.at + 1 < self.text.len and self.text[self.at + 1] != ']') {
                self.at += 1;
                var high = self.text[self.at];
                self.at += 1;
                if (high == '\\') {
                    const letter = self.peek() orelse return error.BadPattern;
                    self.at += 1;
                    high = escapedByte(letter) orelse return error.BadPattern;
                }
                if (high < low) return error.BadPattern;
                for (low..@as(usize, high) + 1) |b| set.set(b);
            } else set.set(low);
        }
        if (negate) set.toggleAll();
        return set;
    }
};

const Emitter = struct {
    arena: Allocator,
    code: std.ArrayList(Inst) = .empty,

    fn add(self: *Emitter, inst: Inst) Error!void {
        try self.code.append(self.arena, inst);
    }

    fn here(self: *Emitter) u32 {
        return @intCast(self.code.items.len);
    }

    fn emit(self: *Emitter, node: *const Node) Error!void {
        switch (node.*) {
            .empty => {},
            .byte => |b| try self.add(.{ .byte = b }),
            .set => |s| try self.add(.{ .set = s }),
            .any => try self.add(.any),
            .assert => |a| try self.add(.{ .assert = a }),
            .group => |g| {
                if (g.index) |i| try self.add(.{ .save = 2 * i });
                try self.emit(g.node);
                if (g.index) |i| try self.add(.{ .save = 2 * i + 1 });
            },
            .look => |l| {
                const at = self.here();
                try self.add(.{ .look = .{ .negate = l.negate, .next = 0 } });
                try self.emit(l.node);
                try self.add(.match);
                self.code.items[at].look.next = self.here();
            },
            .concat => |items| for (items) |item| try self.emit(item),
            .alt => |branches| {
                var exits: std.ArrayList(u32) = .empty;
                for (branches, 0..) |branch, i| {
                    if (i + 1 == branches.len) {
                        try self.emit(branch);
                        break;
                    }
                    const split = self.here();
                    try self.add(.{ .split = .{ split + 1, 0 } });
                    try self.emit(branch);
                    try exits.append(self.arena, self.here());
                    try self.add(.{ .jump = 0 });
                    self.code.items[split].split[1] = self.here();
                }
                for (exits.items) |exit| self.code.items[exit].jump = self.here();
            },
            .repeat => |r| {
                for (0..r.min) |_| try self.emit(r.node);
                if (r.max) |max| {
                    var exits: std.ArrayList(u32) = .empty;
                    for (r.min..max) |_| {
                        try exits.append(self.arena, self.here());
                        try self.add(.{ .split = .{ 0, 0 } });
                        try self.emit(r.node);
                    }
                    for (exits.items) |split| self.patch(split, split + 1, self.here(), r.greedy);
                } else {
                    const split = self.here();
                    try self.add(.{ .split = .{ 0, 0 } });
                    try self.emit(r.node);
                    try self.add(.{ .jump = split });
                    self.patch(split, split + 1, self.here(), r.greedy);
                }
            },
        }
    }

    fn patch(self: *Emitter, split: u32, body: u32, out: u32, greedy: bool) void {
        self.code.items[split].split = if (greedy) .{ body, out } else .{ out, body };
    }
};

const Matcher = struct {
    program: []const Inst,
    flags: Flags,
    text: []const u8,
    captures: []?usize,
    arena: Allocator,
    /// Only a match that ends at the end of the text counts.
    full: bool = false,

    fn init(re: Regex, arena: Allocator, text: []const u8) Allocator.Error!Matcher {
        const captures = try arena.alloc(?usize, 2 * (re.groups + 1));
        @memset(captures, null);
        return .{ .program = re.program, .flags = re.flags, .text = text, .captures = captures, .arena = arena };
    }

    fn result(self: *Matcher, start: usize, end: usize) ?Match {
        const spans = self.arena.alloc(?[2]usize, self.captures.len / 2) catch return null;
        spans[0] = .{ start, end };
        for (spans[1..], 1..) |*span, i| {
            const a = self.captures[2 * i];
            const b = self.captures[2 * i + 1];
            span.* = if (a != null and b != null) .{ a.?, b.? } else null;
        }
        return .{ .text = self.text, .start = start, .end = end, .spans = spans };
    }

    fn holds(self: *Matcher, assertion: Assertion, at: usize) bool {
        const text = self.text;
        return switch (assertion) {
            .text_start => at == 0,
            .text_end => at == text.len,
            .line_start => at == 0 or (self.flags.multiline and text[at - 1] == '\n'),
            .line_end => at == text.len or
                (text[at] == '\n' and (self.flags.multiline or at + 1 == text.len)),
            .word, .not_word => {
                const before = at > 0 and isWord(text[at - 1]);
                const after = at < text.len and isWord(text[at]);
                return (before != after) == (assertion == .word);
            },
        };
    }

    /// Where a match of the program from `pc` at `at` ends, trying alternatives left to
    /// right.
    fn run(self: *Matcher, start_pc: u32, start_at: usize) ?usize {
        var pc = start_pc;
        var at = start_at;
        const text = self.text;
        while (true) {
            switch (self.program[pc]) {
                .byte => |b| {
                    if (at >= text.len or text[at] != b) return null;
                    at += 1;
                    pc += 1;
                },
                .set => |s| {
                    if (at >= text.len or !s.isSet(text[at])) return null;
                    at += 1;
                    pc += 1;
                },
                .any => {
                    if (at >= text.len or (!self.flags.dotall and text[at] == '\n')) return null;
                    at += 1;
                    pc += 1;
                },
                .assert => |a| {
                    if (!self.holds(a, at)) return null;
                    pc += 1;
                },
                .split => |targets| {
                    if (self.run(targets[0], at)) |end| return end;
                    pc = targets[1];
                },
                .jump => |target| pc = target,
                .save => |slot| {
                    const old = self.captures[slot];
                    self.captures[slot] = at;
                    if (self.run(pc + 1, at)) |end| return end;
                    self.captures[slot] = old;
                    return null;
                },
                .look => |l| {
                    const full = self.full;
                    self.full = false;
                    const found = self.run(pc + 1, at) != null;
                    self.full = full;
                    if (found == l.negate) return null;
                    pc = l.next;
                },
                .match => return if (self.full and at != text.len) null else at,
            }
        }
    }
};

fn testMatch(pattern: []const u8, flags: Flags, text: []const u8) ?[]const u8 {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const re = Regex.compile(arena.allocator(), pattern, flags) catch unreachable;
    const m = re.search(arena.allocator(), text, 0) orelse return null;
    return text[m.start..m.end];
}

test "matches and captures" {
    const expect = std.testing.expectEqualStrings;
    try expect("abc", testMatch("a.c", .{}, "xxabcxx").?);
    try expect("aaa", testMatch("a+", .{}, "baaab").?);
    try expect("a", testMatch("a+?", .{}, "baaab").?);
    try expect("b", testMatch("^b", .{ .multiline = true }, "a\nb").?);
    try std.testing.expectEqual(null, testMatch("^b", .{}, "a\nb"));
    try expect("x = [1,\n  2\n]", testMatch("x[ \\t]*=\\s*\\[[^\\n]*(?:\\n[ \\t]+[^\\n]*)*?(?:\\n[ \\t]*)?\\]", .{}, "x = [1,\n  2\n]\n").?);
    try expect("ab", testMatch("a(?=b)b", .{}, "ab").?);
    try std.testing.expectEqual(null, testMatch("a(?!b)", .{}, "ab"));
    try expect("cat", testMatch("dog|cat", .{}, "a cat").?);
    try expect("aaa", testMatch("a{2,3}", .{}, "aaaa").?);
    try expect("{x}", testMatch("\\{x}", .{}, "{x}").?);
    try expect("end", testMatch("end$", .{}, "the end\n").?);
    try expect("import host.Starter", testMatch("import host\\.Starter\\b", .{}, "import host.Starter\n").?);
    try std.testing.expectEqual(null, testMatch("import host\\.Starter\\b", .{}, "import host.Starters"));

    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const lazy = try Regex.compile(a, "^C[ \\t]*:[ \\t]*(.*?)(?=^[A-Za-z]|\\Z)", .{ .multiline = true, .dotall = true });
    const m = lazy.search(a, "x\nC : {\n  a : B,\n}\nD : x", 0).?;
    try expect("{\n  a : B,\n}\n", m.group(1).?);
    try std.testing.expect((try Regex.compile(a, "[A-Z]\\w*", .{})).fullMatch(a, "State") != null);
    try std.testing.expect((try Regex.compile(a, "[A-Z]\\w*", .{})).fullMatch(a, "State x") == null);
    try expect("a\\.b\\ c", try escape(a, "a.b c"));
}
