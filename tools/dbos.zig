//! DBOS workflow bindings for Rook: manifest code generation and the native
//! worker.
//!
//! `codegen` reads a workflows.toml manifest and writes, beside it, the Roc
//! client (Jobs.roc), the Roc handler registry (worker/Registered.roc) and the
//! Rust SDK registrations (jobs.rs); with --check it verifies them instead.
//! `worker` links the example's Roc handlers into the SDK worker of a native
//! platform stage prepared with --dbos.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Repo = @import("repo.zig");
const Regex = @import("regex.zig").Regex;
const fail = Repo.fail;
const oom = Repo.oom;

/// Input types and their Rust equivalents, in the order errors list them.
const scalars = [_][2][]const u8{
    .{ "Str", "String" }, .{ "Bool", "bool" }, .{ "U8", "u8" },   .{ "U16", "u16" }, .{ "U32", "u32" },
    .{ "U64", "u64" },    .{ "I8", "i8" },     .{ "I16", "i16" }, .{ "I32", "i32" }, .{ "I64", "i64" },
};

const keywords = [_][]const u8{
    "and",      "app",       "as",      "break",   "crash",    "dbg",        "else",     "expect",   "exposes", "exposing",
    "for",      "generates", "has",     "hosted",  "if",       "implements", "import",   "imports",  "in",      "interface",
    "match",    "module",    "or",      "package", "packages", "platform",   "provides", "requires", "return",  "targets",
    "var",      "where",     "while",   "with",    "abstract", "async",      "await",    "become",   "box",     "const",
    "continue", "crate",     "do",      "dyn",     "enum",     "extern",     "false",    "final",    "fn",      "gen",
    "impl",     "let",       "loop",    "macro",   "mod",      "move",       "mut",      "override", "priv",    "pub",
    "ref",      "self",      "static",  "struct",  "super",    "trait",      "true",     "try",      "type",    "typeof",
    "union",    "unsafe",    "unsized", "use",     "virtual",  "yield",
};

/// A manifest the generator refuses; `message` says why.
pub const Problem = error{Refused} || Allocator.Error;

const Context = struct {
    arena: Allocator,
    message: []const u8 = "",

    fn refuse(self: *Context, comptime format: []const u8, args: anytype) Problem {
        self.message = try std.fmt.allocPrint(self.arena, format, args);
        return error.Refused;
    }
};

/// A TOML value, as far as manifests use them. Other values keep the text that error
/// messages quote.
const Toml = union(enum) {
    string: []const u8,
    table: *Table,
    other: []const u8,
};

const Table = struct {
    entries: std.StringArrayHashMapUnmanaged(Toml) = .empty,
    /// Defined by a [header] (not only implied by a dotted one).
    defined: bool = false,
};

const Workflow = struct {
    key: []const u8,
    name: []const u8,
    queue: []const u8,
    application: []const u8,
    /// A scalar type name, or the record's fields and their types.
    scalar: ?[]const u8,
    fields: []const [2][]const u8,

    fn inputType(self: Workflow, arena: Allocator) []const u8 {
        if (self.scalar) |s| return s;
        var out: std.ArrayList(u8) = .empty;
        var words = std.mem.splitScalar(u8, self.key, '_');
        while (words.next()) |word| {
            for (word, 0..) |byte, i| out.append(arena, if (i == 0) std.ascii.toUpper(byte) else std.ascii.toLower(byte)) catch oom();
        }
        out.appendSlice(arena, "Input") catch oom();
        return out.items;
    }

    fn rustType(self: Workflow, arena: Allocator) []const u8 {
        return if (self.scalar) |s| rust(s) else self.inputType(arena);
    }
};

fn rust(type_name: []const u8) []const u8 {
    for (scalars) |pair| if (std.mem.eql(u8, pair[0], type_name)) return pair[1];
    unreachable;
}

/// A minimal TOML reader: comments, [table] headers, bare, quoted and dotted
/// keys, basic and literal strings, inline tables. Anything else is kept as
/// an opaque value so validation can name it.
const Parser = struct {
    c: *Context,
    text: []const u8,
    at: usize = 0,
    line: usize = 1,

    fn err(self: *Parser, comptime what: []const u8) Problem {
        return self.c.refuse(what ++ " (at line {d})", .{self.line});
    }

    fn peek(self: *Parser) ?u8 {
        return if (self.at < self.text.len) self.text[self.at] else null;
    }

    fn spaces(self: *Parser) void {
        while (self.peek()) |b| : (self.at += 1) if (b != ' ' and b != '\t') break;
    }

    /// Skip spaces, comments and line breaks.
    fn blank(self: *Parser) void {
        while (self.peek()) |b| {
            if (b == ' ' or b == '\t' or b == '\r') {
                self.at += 1;
            } else if (b == '\n') {
                self.at += 1;
                self.line += 1;
            } else if (b == '#') {
                while (self.peek()) |x| : (self.at += 1) if (x == '\n') break;
            } else break;
        }
    }

    fn endOfLine(self: *Parser) Problem!void {
        self.spaces();
        if (self.peek() == '#') while (self.peek()) |x| : (self.at += 1) if (x == '\n') break;
        if (self.peek() == '\r') self.at += 1;
        if (self.peek()) |b| {
            if (b != '\n') return self.err("Expected newline or end of document after a statement");
        }
    }

    fn document(self: *Parser) Problem!*Table {
        const root = try self.c.arena.create(Table);
        root.* = .{ .defined = true };
        var current = root;
        while (true) {
            self.blank();
            const b = self.peek() orelse return root;
            if (b == '[') {
                self.at += 1;
                if (self.peek() == '[') {
                    // An array of tables is not a table.
                    self.at += 1;
                    const path = try self.keyPath();
                    if (!std.mem.startsWith(u8, self.text[self.at..], "]]")) return self.err("Expected ']]' at the end of an array declaration");
                    self.at += 2;
                    const owner = try self.walk(root, path[0 .. path.len - 1]);
                    try self.set(owner, path[path.len - 1], .{ .other = "[{}]" });
                    current = try self.c.arena.create(Table);
                    current.* = .{ .defined = true };
                } else {
                    const path = try self.keyPath();
                    if (self.peek() != ']') return self.err("Expected ']' at the end of a table declaration");
                    self.at += 1;
                    const owner = try self.walk(root, path[0 .. path.len - 1]);
                    const last = path[path.len - 1];
                    if (owner.entries.get(last)) |existing| {
                        if (existing != .table or existing.table.defined) return self.err("Cannot declare a table twice");
                        existing.table.defined = true;
                        current = existing.table;
                    } else {
                        current = try self.c.arena.create(Table);
                        current.* = .{ .defined = true };
                        try owner.entries.put(self.c.arena, last, .{ .table = current });
                    }
                }
                try self.endOfLine();
                continue;
            }
            try self.keyValue(current);
            try self.endOfLine();
        }
    }

    fn keyValue(self: *Parser, table: *Table) Problem!void {
        const path = try self.keyPath();
        if (self.peek() != '=') return self.err("Expected '=' after a key in a key/value pair");
        self.at += 1;
        self.spaces();
        const item = try self.value();
        const owner = try self.walk(table, path[0 .. path.len - 1]);
        try self.set(owner, path[path.len - 1], item);
    }

    fn set(self: *Parser, table: *Table, key: []const u8, item: Toml) Problem!void {
        if (table.entries.contains(key)) return self.err("Cannot overwrite a value");
        try table.entries.put(self.c.arena, key, item);
    }

    /// The table at `path` below `table`, created as needed.
    fn walk(self: *Parser, table: *Table, path: []const []const u8) Problem!*Table {
        var current = table;
        for (path) |key| {
            if (current.entries.get(key)) |existing| {
                if (existing != .table) return self.err("Cannot overwrite a value");
                current = existing.table;
            } else {
                const next = try self.c.arena.create(Table);
                next.* = .{};
                try current.entries.put(self.c.arena, key, .{ .table = next });
                current = next;
            }
        }
        return current;
    }

    fn keyPath(self: *Parser) Problem![]const []const u8 {
        var parts: std.ArrayList([]const u8) = .empty;
        while (true) {
            self.spaces();
            const b = self.peek() orelse return self.err("Invalid statement");
            if (b == '"' or b == '\'') {
                try parts.append(self.c.arena, try self.string());
            } else {
                const start = self.at;
                while (self.peek()) |x| : (self.at += 1) if (!(std.ascii.isAlphanumeric(x) or x == '_' or x == '-')) break;
                if (self.at == start) return self.err("Invalid statement");
                try parts.append(self.c.arena, self.text[start..self.at]);
            }
            self.spaces();
            if (self.peek() != '.') return parts.items;
            self.at += 1;
        }
    }

    fn string(self: *Parser) Problem![]const u8 {
        const quote = self.text[self.at];
        if (std.mem.startsWith(u8, self.text[self.at..], if (quote == '"') "\"\"\"" else "'''")) return self.err("Multi-line strings are not supported in manifests");
        self.at += 1;
        var out: std.ArrayList(u8) = .empty;
        while (true) {
            const b = self.peek() orelse return self.err("Unterminated string");
            self.at += 1;
            if (b == quote) return out.items;
            if (b == '\n') return self.err("Illegal character '\\n'");
            if (quote == '\'' or b != '\\') {
                try out.append(self.c.arena, b);
                continue;
            }
            const e = self.peek() orelse return self.err("Unterminated string");
            self.at += 1;
            switch (e) {
                'b' => try out.append(self.c.arena, 0x08),
                't' => try out.append(self.c.arena, '\t'),
                'n' => try out.append(self.c.arena, '\n'),
                'f' => try out.append(self.c.arena, 0x0c),
                'r' => try out.append(self.c.arena, '\r'),
                '"' => try out.append(self.c.arena, '"'),
                '\\' => try out.append(self.c.arena, '\\'),
                'u', 'U' => {
                    const digits: usize = if (e == 'u') 4 else 8;
                    if (self.at + digits > self.text.len) return self.err("Unterminated string");
                    const point = std.fmt.parseInt(u21, self.text[self.at .. self.at + digits], 16) catch return self.err("Invalid hex value");
                    self.at += digits;
                    var buffer: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(point, &buffer) catch return self.err("Escaped character is not a Unicode scalar value");
                    try out.appendSlice(self.c.arena, buffer[0..n]);
                },
                else => return self.err("Unescaped '\\' in a string"),
            }
        }
    }

    fn value(self: *Parser) Problem!Toml {
        const b = self.peek() orelse return self.err("Invalid value");
        if (b == '"' or b == '\'') return .{ .string = try self.string() };
        if (b == '{') {
            self.at += 1;
            const table = try self.c.arena.create(Table);
            table.* = .{ .defined = true };
            self.spaces();
            if (self.peek() == '}') {
                self.at += 1;
                return .{ .table = table };
            }
            while (true) {
                try self.keyValue(table);
                self.spaces();
                const next = self.peek() orelse return self.err("Unclosed inline table");
                self.at += 1;
                if (next == '}') return .{ .table = table };
                if (next != ',') return self.err("Unclosed inline table");
                self.spaces();
            }
        }
        if (b == '[') {
            var depth: usize = 0;
            const start = self.at;
            while (self.peek()) |x| : (self.at += 1) {
                if (x == '\n') self.line += 1;
                if (x == '[') depth += 1;
                if (x == ']') {
                    depth -= 1;
                    if (depth == 0) {
                        self.at += 1;
                        break;
                    }
                }
            }
            return .{ .other = self.text[start..self.at] };
        }
        const start = self.at;
        while (self.peek()) |x| : (self.at += 1) if (x == ' ' or x == '\t' or x == '\n' or x == '\r' or x == '#' or x == ',' or x == '}') break;
        const word = self.text[start..self.at];
        if (std.mem.eql(u8, word, "true")) return .{ .other = "True" };
        if (std.mem.eql(u8, word, "false")) return .{ .other = "False" };
        if (word.len == 0 or !(std.ascii.isDigit(word[0]) or word[0] == '+' or word[0] == '-' or std.mem.eql(u8, word, "inf") or std.mem.eql(u8, word, "nan")))
            return self.err("Invalid value");
        return .{ .other = std.mem.replaceOwned(u8, self.c.arena, word, "_", "") catch oom() };
    }
};

/// A manifest value as error messages quote it.
fn repr(c: *Context, value: Toml) []const u8 {
    return switch (value) {
        .string => |s| std.fmt.allocPrint(c.arena, "'{s}'", .{s}) catch oom(),
        .table => "{...}",
        .other => |text| text,
    };
}

fn identifier(c: *Context, value: []const u8) Problem!void {
    const pattern = Regex.compile(c.arena, "[a-z][a-z0-9]*(?:_[a-z][a-z0-9]*)*", .{}) catch oom();
    var keyword = false;
    for (keywords) |k| keyword = keyword or std.mem.eql(u8, k, value);
    if (pattern.fullMatch(c.arena, value) == null or keyword)
        return c.refuse("'{s}' must be a lowercase identifier usable in Roc and Rust", .{value});
}

fn label(c: *Context, value: Toml, key: []const u8) Problem![]const u8 {
    const valid = value == .string and std.mem.trim(u8, value.string, " \t\n\r\x0b\x0c").len > 0 and printable(value.string) and value.string.len <= 512;
    if (!valid) return c.refuse("{s} must be a printable DBOS identifier of 1–512 UTF-8 bytes", .{key});
    return value.string;
}

/// Whether `text` prints as is: no control, format, separator (other than space),
/// private-use or noncharacter code points.
fn printable(text: []const u8) bool {
    const view = std.unicode.Utf8View.init(text) catch return false;
    var points = view.iterator();
    while (points.nextCodepoint()) |p| {
        const bad = p < 0x20 or (p >= 0x7f and p <= 0xa0) or p == 0xad or p == 0x1680 or
            (p >= 0x600 and p <= 0x605) or p == 0x61c or p == 0x6dd or p == 0x70f or p == 0x180e or
            (p >= 0x2000 and p <= 0x200f) or (p >= 0x2028 and p <= 0x202f) or (p >= 0x205f and p <= 0x206f) or
            p == 0x3000 or (p >= 0xd800 and p <= 0xf8ff) or (p >= 0xfdd0 and p <= 0xfdef) or p == 0xfeff or
            (p >= 0xfff9 and p <= 0xfffb) or (p & 0xfffe) == 0xfffe or (p >= 0xe0000 and p <= 0xe0fff) or p >= 0xf0000;
        if (bad) return false;
    }
    return true;
}

fn scalar(c: *Context, value: Toml) Problem![]const u8 {
    if (value == .string) for (scalars) |pair| if (std.mem.eql(u8, pair[0], value.string)) return value.string;
    var names: std.ArrayList(u8) = .empty;
    for (scalars, 0..) |pair, i| {
        if (i > 0) try names.appendSlice(c.arena, ", ");
        try names.appendSlice(c.arena, pair[0]);
    }
    return c.refuse("unknown input type {s}, expected one of {s}", .{ repr(c, value), names.items });
}

fn load(c: *Context, text: []const u8) Problem![]const Workflow {
    var parser: Parser = .{ .c = c, .text = text };
    const content = try parser.document();
    const shape = "expected an application and one or more [workflow.key] definitions";
    if (content.entries.count() != 2 or !content.entries.contains("application") or !content.entries.contains("workflow")) return c.refuse(shape, .{});
    const all = content.entries.get("workflow").?;
    if (all != .table or all.table.entries.count() == 0) return c.refuse(shape, .{});
    const app = try label(c, content.entries.get("application").?, "application");
    var workflows: std.ArrayList(Workflow) = .empty;
    var names: std.StringHashMapUnmanaged(void) = .empty;
    for (all.table.entries.keys(), all.table.entries.values()) |key, definition| {
        try identifier(c, key);
        const d = if (definition == .table) definition.table else null;
        if (d == null or d.?.entries.count() != 3 or !d.?.entries.contains("name") or !d.?.entries.contains("queue") or !d.?.entries.contains("input"))
            return c.refuse("workflow.{s} requires name, queue and input", .{key});
        const fields_of = d.?.entries;
        const name = try label(c, fields_of.get("name").?, try std.fmt.allocPrint(c.arena, "workflow.{s}.name", .{key}));
        const queue = try label(c, fields_of.get("queue").?, try std.fmt.allocPrint(c.arena, "workflow.{s}.queue", .{key}));
        if (names.contains(name)) return c.refuse("multiple handlers register '{s}'", .{name});
        try names.put(c.arena, name, {});
        const input = fields_of.get("input").?;
        var work: Workflow = .{ .key = key, .name = name, .queue = queue, .application = app, .scalar = null, .fields = &.{} };
        if (input == .table) {
            if (input.table.entries.count() == 0) return c.refuse("workflow.{s}.input must declare a scalar or a record with fields", .{key});
            var fields: std.ArrayList([2][]const u8) = .empty;
            for (input.table.entries.keys(), input.table.entries.values()) |field, ty| {
                try identifier(c, field);
                try fields.append(c.arena, .{ field, try scalar(c, ty) });
            }
            work.fields = fields.items;
        } else work.scalar = try scalar(c, input);
        try workflows.append(c.arena, work);
    }
    return workflows.items;
}

/// `value` as a JSON string, keeping non-ASCII characters.
fn quoted(arena: Allocator, value: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    out.append(arena, '"') catch oom();
    for (value) |b| switch (b) {
        '"' => out.appendSlice(arena, "\\\"") catch oom(),
        '\\' => out.appendSlice(arena, "\\\\") catch oom(),
        '\n' => out.appendSlice(arena, "\\n") catch oom(),
        '\r' => out.appendSlice(arena, "\\r") catch oom(),
        '\t' => out.appendSlice(arena, "\\t") catch oom(),
        0x08 => out.appendSlice(arena, "\\b") catch oom(),
        0x0c => out.appendSlice(arena, "\\f") catch oom(),
        0...0x07, 0x0b, 0x0e...0x1f => out.print(arena, "\\u{x:0>4}", .{b}) catch oom(),
        else => out.append(arena, b) catch oom(),
    };
    out.append(arena, '"') catch oom();
    return out.items;
}

/// A Roc string literal: JSON quoting, with interpolation escaped.
fn rocString(arena: Allocator, value: []const u8) []const u8 {
    return std.mem.replaceOwned(u8, arena, quoted(arena, value), "${", "\\u(24){") catch oom();
}

fn rocRecord(arena: Allocator, out: *std.ArrayList(u8), work: Workflow) void {
    out.print(arena, "\t{s} : {{ ", .{work.inputType(arena)}) catch oom();
    for (work.fields, 0..) |f, i| out.print(arena, "{s}{s} : {s}", .{ if (i > 0) ", " else "", f[0], f[1] }) catch oom();
    out.appendSlice(arena, " }\n") catch oom();
}

fn jobsRoc(arena: Allocator, workflows: []const Workflow) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(arena, "import pf.Dbos\n\nJobs :: [].{\n") catch oom();
    // Records and functions are separate members, separated by blank lines.
    for (workflows, 0..) |work, i| {
        if (i > 0) out.append(arena, '\n') catch oom();
        if (work.scalar == null) {
            rocRecord(arena, &out, work);
            out.append(arena, '\n') catch oom();
        }
        out.print(arena, "\t{s}! : Str, {s} => Try(Str, Dbos.Error)\n" ++
            "\t{s}! = |id, input| Dbos.enqueue!(\n" ++
            "\t\t{{ id, name: {s}, queue: {s}, application: {s} }},\n" ++
            "\t\t[input],\n" ++
            "\t)\n", .{ work.key, work.inputType(arena), work.key, rocString(arena, work.name), rocString(arena, work.queue), rocString(arena, work.application) }) catch oom();
    }
    out.appendSlice(arena, "}\n") catch oom();
    return out.items;
}

fn registeredRoc(arena: Allocator, workflows: []const Workflow) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    out.appendSlice(arena, "import pf.Workflow\n\nRegistered :: [].{\n") catch oom();
    for (workflows) |work| if (work.scalar == null) rocRecord(arena, &out, work);
    out.appendSlice(arena, "\tworkflows = |handlers| {\n") catch oom();
    for (workflows) |work| out.print(arena, "\t\t{s}! : {s} => Try(_, Workflow.Error)\n\t\t{s}! = handlers.{s}!\n", .{ work.key, work.inputType(arena), work.key, work.key }) catch oom();
    out.appendSlice(arena, "\t\t[\n") catch oom();
    for (workflows) |work| out.print(arena, "\t\t\tWorkflow.define({s}, {s}!),\n", .{ rocString(arena, work.name), work.key }) catch oom();
    out.appendSlice(arena, "\t\t]\n\t}\n}\n") catch oom();
    return out.items;
}

fn jobsRs(arena: Allocator, workflows: []const Workflow) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var queues: std.ArrayList(u8) = .empty;
    for (workflows, 0..) |work, i| {
        const first = for (workflows[0..i]) |earlier| {
            if (std.mem.eql(u8, earlier.queue, work.queue)) break false;
        } else true;
        if (!first) continue;
        if (queues.items.len > 0) queues.appendSlice(arena, ", ") catch oom();
        queues.appendSlice(arena, quoted(arena, work.queue)) catch oom();
    }
    out.print(arena,
        \\pub const APPLICATION: &str = {s};
        \\pub const QUEUES: &[&str] = &[{s}];
        \\
        \\extern "C" {{
        \\    fn rook_workflow_run() -> u8;
        \\}}
        \\
        \\
    , .{ quoted(arena, workflows[0].application), queues.items }) catch oom();
    for (workflows) |work| {
        if (work.scalar != null) continue;
        out.print(arena, "#[derive(serde::Deserialize, serde::Serialize)]\n#[serde(deny_unknown_fields)]\npub struct {s} {{\n", .{work.inputType(arena)}) catch oom();
        for (work.fields) |f| out.print(arena, "    pub {s}: {s},\n", .{ f[0], rust(f[1]) }) catch oom();
        out.appendSlice(arena, "}\n\n") catch oom();
    }
    out.appendSlice(arena, "pub fn register(runtime: &dbos::DBOS) -> Result<(), dbos::Error> {\n") catch oom();
    for (workflows) |work| {
        const name = quoted(arena, work.name);
        const ty = work.rustType(arena);
        out.print(arena,
            \\    runtime.register_workflow_with(
            \\        {s},
            \\        dbos::WorkflowOptions {{
            \\            serialization: dbos::SerializationFormat::Portable,
            \\            ..Default::default()
            \\        }},
            \\        |input: {s}| {{
            \\            crate::run_workflow::<{s}, serde_json::Value>(rook_workflow_run, {s}, input)
            \\        }},
            \\    )?;
            \\
        , .{ name, ty, ty, name }) catch oom();
    }
    out.appendSlice(arena, "    Ok(())\n}\n") catch oom();
    return out.items;
}

/// The generated files for the manifest at `manifest` (as given), or why not.
fn render(c: *Context, repo: Repo, manifest: []const u8) Problem![3][2][]const u8 {
    const text = repo.readFile(repo.absolute(manifest), 1 << 20) orelse return c.refuse("[Errno 2] No such file or directory: '{s}'", .{manifest});
    const workflows = try load(c, text);
    const dir = std.fs.path.dirname(manifest);
    const path = struct {
        fn f(arena: Allocator, parent: ?[]const u8, name: []const u8) []const u8 {
            return if (parent) |p| std.fs.path.join(arena, &.{ p, name }) catch oom() else name;
        }
    }.f;
    return .{
        .{ path(c.arena, dir, "Jobs.roc"), jobsRoc(c.arena, workflows) },
        .{ path(c.arena, dir, "worker/Registered.roc"), registeredRoc(c.arena, workflows) },
        .{ path(c.arena, dir, "jobs.rs"), jobsRs(c.arena, workflows) },
    };
}

/// Write (or with `check`, verify) the bindings of the manifest at `manifest`.
pub fn generate(repo: Repo, manifest: []const u8, check: bool) Problem!void {
    var c: Context = .{ .arena = repo.arena };
    errdefer if (c.message.len > 0) std.debug.print("{s}\n", .{c.message});
    for (try render(&c, repo, manifest)) |file| {
        const name, const expected = file;
        const full = repo.absolute(name);
        if (check) {
            const actual = repo.readFile(full, 16 << 20);
            if (actual == null or !std.mem.eql(u8, actual.?, expected))
                return c.refuse("{s} differs from {s}; regenerate without --check", .{ name, manifest });
        } else {
            std.Io.Dir.cwd().createDirPath(repo.io, std.fs.path.dirname(full).?) catch |err| return c.refuse("Cannot create {s}: {t}", .{ name, err });
            std.Io.Dir.cwd().writeFile(repo.io, .{ .sub_path = full, .data = expected }) catch |err| return c.refuse("Cannot write {s}: {t}", .{ name, err });
        }
    }
}

/// `zig build repo -- dbos-codegen MANIFEST [--check]`.
pub fn codegen(repo: Repo, manifest: []const u8, check: bool) void {
    generate(repo, manifest, check) catch std.process.exit(1);
}

/// `zig build repo -- dbos-worker [--test]`: build examples/dbos-sdk's Roc handlers and
/// link them into the native platform's SDK worker example; with --test, also
/// build and run its protocol tests.
pub fn worker(repo: Repo, run_tests: bool) void {
    const upstream = repo.path(&.{ "platforms", "web", "upstream" });
    if (!repo.exists(std.fs.path.join(repo.arena, &.{ upstream, "examples", "rook_dbos_worker.rs" }) catch oom()))
        fail("Run this in a stage prepared with `zig build repo -- web-prepare STAGE --dbos`.", .{});
    const example = repo.path(&.{ "examples", "dbos-sdk" });
    const manifest = std.fs.path.join(repo.arena, &.{ example, "workflows.toml" }) catch oom();
    generate(repo, manifest, true) catch std.process.exit(1);
    const generated = std.fs.path.join(repo.arena, &.{ example, "jobs.rs" }) catch oom();
    const registration = std.fs.path.join(repo.arena, &.{ upstream, "examples", "rook_dbos_worker", "jobs.rs" }) catch oom();
    const want = repo.readFile(generated, 16 << 20) orelse fail("Cannot read {s}", .{generated});
    const have = repo.readFile(registration, 16 << 20);
    if (have == null or !std.mem.eql(u8, have.?, want))
        std.Io.Dir.cwd().writeFile(repo.io, .{ .sub_path = registration, .data = want }) catch |err| fail("Cannot write {s}: {t}", .{ registration, err });
    const archives = repo.path(&.{ ".build", "dbos-worker" });
    @import("web.zig").workflows(repo, std.fs.path.join(repo.arena, &.{ example, "worker", "main.roc" }) catch oom(), archives);

    var link: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ "name", "read", "write", "submit" }) |callback|
        link.appendSlice(repo.arena, &.{ "-C", std.fmt.allocPrint(repo.arena, "link-arg=-Wl,--undefined=rook_workflow_{s}", .{callback}) catch oom() }) catch oom();
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    for ([_][]const u8{ "librook_workflows.a", "librook_roc_runtime.a" }) |name| {
        const archive = std.fs.path.join(repo.arena, &.{ archives, name }) catch oom();
        hasher.update(repo.readFile(archive, 1 << 30) orelse fail("Cannot read {s}", .{archive}));
        link.appendSlice(repo.arena, &.{ "-C", std.fmt.allocPrint(repo.arena, "link-arg={s}", .{archive}) catch oom() }) catch oom();
    }
    const digest = std.fmt.bytesToHex(hasher.finalResult(), .lower);
    link.appendSlice(repo.arena, &.{ "-C", std.fmt.allocPrint(repo.arena, "metadata={s}", .{&digest}) catch oom() }) catch oom();
    const build = [_][]const u8{ "cargo", "rustc", "--locked", "--example", "rook_dbos_worker" };
    repo.exec(std.mem.concat(repo.arena, []const u8, &.{ &build, &.{"--"}, link.items }) catch oom(), upstream);
    if (!run_tests) return;
    const messages = std.process.run(repo.arena, repo.io, .{
        .argv = std.mem.concat(repo.arena, []const u8, &.{ &build, &.{ "--profile", "test", "--message-format=json", "--" }, link.items }) catch oom(),
        .cwd = .{ .path = upstream },
        .environ_map = repo.environ,
    }) catch |err| fail("Cannot run cargo: {t}", .{err});
    if (messages.term != .exited or messages.term.exited != 0) fail("cargo failed:\n{s}", .{messages.stderr});
    var tests: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, messages.stdout, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const Artifact = struct { executable: ?[]const u8 = null, target: ?struct { name: []const u8 } = null };
        const artifact = std.json.parseFromSliceLeaky(Artifact, repo.arena, line, .{ .ignore_unknown_fields = true }) catch continue;
        const executable = artifact.executable orelse continue;
        if (artifact.target != null and std.mem.eql(u8, artifact.target.?.name, "rook_dbos_worker")) tests.append(repo.arena, executable) catch oom();
    }
    if (tests.items.len != 1) fail("Expected one rook_dbos_worker test binary, found {d}", .{tests.items.len});
    repo.exec(&.{tests.items[0]}, null);
}

test "workflows.toml bindings" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var c: Context = .{ .arena = arena };
    const workflows = try load(&c,
        \\# comment
        \\application = "rook-example"
        \\
        \\[workflow.echo]
        \\name = "rook.echo"
        \\queue = "rook-${q}"
        \\input = "Str"
        \\
        \\[workflow.resize_chapter]
        \\name = 'rook.resize'
        \\queue = "rook-${q}"
        \\input = { chapter_id = "U64", size = "U32" }
    );
    try std.testing.expectEqualStrings("ResizeChapterInput", workflows[1].inputType(arena));
    try std.testing.expectEqualStrings("import pf.Dbos\n\nJobs :: [].{\n" ++
        "\techo! : Str, Str => Try(Str, Dbos.Error)\n" ++
        "\techo! = |id, input| Dbos.enqueue!(\n" ++
        "\t\t{ id, name: \"rook.echo\", queue: \"rook-\\u(24){q}\", application: \"rook-example\" },\n" ++
        "\t\t[input],\n\t)\n\n" ++
        "\tResizeChapterInput : { chapter_id : U64, size : U32 }\n\n" ++
        "\tresize_chapter! : Str, ResizeChapterInput => Try(Str, Dbos.Error)\n" ++
        "\tresize_chapter! = |id, input| Dbos.enqueue!(\n" ++
        "\t\t{ id, name: \"rook.resize\", queue: \"rook-\\u(24){q}\", application: \"rook-example\" },\n" ++
        "\t\t[input],\n\t)\n}\n", jobsRoc(arena, workflows));
    try std.testing.expect(std.mem.indexOf(u8, jobsRs(arena, workflows), "pub const QUEUES: &[&str] = &[\"rook-${q}\"];") != null);
    for ([_][2][]const u8{
        .{ "application = \"a\"\n[workflow.Bad]\nname = \"n\"\nqueue = \"q\"\ninput = \"Str\"\n", "'Bad' must be a lowercase identifier usable in Roc and Rust" },
        .{ "application = \"a\"\n[workflow.x]\nname = \"n\"\nqueue = \"q\"\ninput = \"F32\"\n", "unknown input type 'F32', expected one of Str, Bool, U8, U16, U32, U64, I8, I16, I32, I64" },
        .{ "application = \"a\"\n[workflow.x]\nname = \"n\"\nqueue = \"q\"\ninput = 5\n", "unknown input type 5, expected one of Str, Bool, U8, U16, U32, U64, I8, I16, I32, I64" },
        .{ "application = \"a\"\n[workflow.x]\nname = \"n\"\nqueue = \"q\"\n", "workflow.x requires name, queue and input" },
        .{ "application = \" \"\n[workflow.x]\nname = \"n\"\nqueue = \"q\"\ninput = \"Str\"\n", "application must be a printable DBOS identifier of 1–512 UTF-8 bytes" },
        .{ "application = \"a\"\n", "expected an application and one or more [workflow.key] definitions" },
        .{ "application = \"a\"\n[workflow.x]\nname = \"n\"\nqueue = \"q\"\ninput = {}\n", "workflow.x.input must declare a scalar or a record with fields" },
        .{ "application = \"a\"\n[workflow.x]\nname = \"n\"\nqueue = \"q\"\ninput = \"Str\"\n[workflow.y]\nname = \"n\"\nqueue = \"q\"\ninput = \"Str\"\n", "multiple handlers register 'n'" },
    }) |case| {
        try std.testing.expectError(error.Refused, load(&c, case[0]));
        try std.testing.expectEqualStrings(case[1], c.message);
    }
}
