//! `rook sql check`: prepare each query file with EXPLAIN against a SQLite
//! schema, which checks its syntax, tables and columns without running it.
const std = @import("std");
const c = @import("sqlite3");
const Allocator = std.mem.Allocator;

/// A SQLite database opened read-only, with writes refused as well.
pub const Schema = struct {
    db: *c.sqlite3,

    pub fn open(path: [:0]const u8) error{CannotOpen}!Schema {
        var db: ?*c.sqlite3 = null;
        if (c.sqlite3_open_v2(path.ptr, &db, c.SQLITE_OPEN_READONLY, null) != c.SQLITE_OK) {
            _ = c.sqlite3_close(db);
            return error.CannotOpen;
        }
        const schema: Schema = .{ .db = db.? };
        if (c.sqlite3_exec(schema.db, "PRAGMA query_only=ON", null, null, null) != c.SQLITE_OK) {
            schema.close();
            return error.CannotOpen;
        }
        return schema;
    }

    pub fn close(self: Schema) void {
        _ = c.sqlite3_close(self.db);
    }

    /// Null when `sql` is one statement with named parameters that prepares
    /// against this schema; otherwise why not.
    pub fn problem(self: Schema, arena: Allocator, sql: []const u8) Allocator.Error!?[]const u8 {
        const explain = try std.mem.concat(arena, u8, &.{ "EXPLAIN ", sql });
        var statement: ?*c.sqlite3_stmt = null;
        var tail: [*c]const u8 = null;
        if (c.sqlite3_prepare_v2(self.db, explain.ptr, @intCast(explain.len), &statement, &tail) != c.SQLITE_OK)
            return try arena.dupe(u8, std.mem.span(c.sqlite3_errmsg(self.db)));
        defer _ = c.sqlite3_finalize(statement);
        if (statement == null) return "No SQL statement";
        const parameters = c.sqlite3_bind_parameter_count(statement);
        var index: c_int = 1;
        while (index <= parameters) : (index += 1) {
            const name = c.sqlite3_bind_parameter_name(statement, index);
            if (name == null or name[0] == '?') return "Use named parameters such as :id, not ?";
        }
        // What follows the statement may only be whitespace and comments.
        const rest_start = @intFromPtr(tail) - @intFromPtr(explain.ptr);
        var rest = explain[rest_start..];
        while (rest.len > 0) {
            var next: ?*c.sqlite3_stmt = null;
            var after: [*c]const u8 = null;
            const rc = c.sqlite3_prepare_v2(self.db, rest.ptr, @intCast(rest.len), &next, &after);
            _ = c.sqlite3_finalize(next);
            if (rc != c.SQLITE_OK or next != null) return "Keep one statement per file";
            const consumed = @intFromPtr(after) - @intFromPtr(rest.ptr);
            if (consumed == 0) break;
            rest = rest[consumed..];
        }
        return null;
    }
};

const testing = std.testing;

fn scratchSchema() !Schema {
    var db: ?*c.sqlite3 = null;
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(":memory:", &db));
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(db, "CREATE TABLE chapters(id INTEGER, title TEXT)", null, null, null));
    return .{ .db = db.? };
}

fn count(schema: Schema) !i64 {
    var statement: ?*c.sqlite3_stmt = null;
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_prepare_v2(schema.db, "SELECT count(*) FROM chapters", -1, &statement, null));
    defer _ = c.sqlite3_finalize(statement);
    try testing.expectEqual(c.SQLITE_ROW, c.sqlite3_step(statement));
    return c.sqlite3_column_int64(statement, 0);
}

test "preparing does not run writes" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const schema = try scratchSchema();
    defer schema.close();
    try testing.expectEqual(null, try schema.problem(arena.allocator(), "INSERT INTO chapters VALUES (:id, :title) -- add\n"));
    try testing.expectEqual(null, try schema.problem(arena.allocator(), "SELECT title FROM chapters WHERE id = $id;\n"));
    try testing.expectEqual(0, try count(schema));
}

test "exactly one valid statement with named parameters per file" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const schema = try scratchSchema();
    defer schema.close();
    for ([_][]const u8{ "SELECT missing FROM chapters", "SELECT * FROM missing", "SELECT 1; SELECT 2", "-- empty", "", "SELECT ?", "SELECT ?1" }) |sql|
        try testing.expect(try schema.problem(arena.allocator(), sql) != null);
}

test "a read-only schema refuses writes" {
    const name = "/tmp/rook-sql-test.sqlite";
    std.Io.Dir.cwd().deleteFile(testing.io, name) catch {};
    defer std.Io.Dir.cwd().deleteFile(testing.io, name) catch {};
    var db: ?*c.sqlite3 = null;
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_open(name, &db));
    try testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(db, "CREATE TABLE t(x)", null, null, null));
    _ = c.sqlite3_close(db);
    const schema = try Schema.open(name);
    defer schema.close();
    try testing.expect(c.sqlite3_exec(schema.db, "INSERT INTO t VALUES (1)", null, null, null) != c.SQLITE_OK);
}
