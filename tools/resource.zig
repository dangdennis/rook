//! `rook generate`: add a database-backed feature module to a Rook app.
//! It promotes a starter app to SQL storage when needed, registers the feature's actions and
//! migration in main.roc, and writes the module and its migration. Generated
//! code comes from tools/templates. Every check runs before the
//! first file is written, and the files appear together or not at all.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Repo = @import("repo.zig");
const Regex = @import("regex.zig").Regex;
const Match = @import("regex.zig").Match;
const escape = @import("regex.zig").escape;
const fail = Repo.fail;
const oom = Repo.oom;

pub const Options = struct {
    singular: []const u8 = "",
    plural: ?[]const u8 = null,
    api: bool = false,
    write_access: []const u8 = "policy",
    layout: []const u8 = "feature",
    scope: ?[]const u8 = null,
};

/// The reason a generator step refused.
pub const Problem = error{Refused} || Allocator.Error;

pub const Context = struct {
    arena: Allocator,
    message: []const u8 = "",

    fn refuse(self: *Context, message: []const u8) Problem {
        self.message = message;
        return error.Refused;
    }

    fn re(self: *Context, pattern: []const u8, multiline: bool) Regex {
        return Regex.compile(self.arena, pattern, .{ .multiline = multiline }) catch |err| switch (err) {
            error.OutOfMemory => oom(),
            error.BadPattern => std.debug.panic("bad pattern {s}", .{pattern}),
        };
    }

    fn search(self: *Context, pattern: []const u8, text: []const u8, multiline: bool) ?Match {
        return self.re(pattern, multiline).search(self.arena, text, 0);
    }

    fn fmt(self: *Context, comptime format: []const u8, args: anytype) []const u8 {
        return std.fmt.allocPrint(self.arena, format, args) catch oom();
    }

    fn cat(self: *Context, parts: []const []const u8) []const u8 {
        return std.mem.concat(self.arena, u8, parts) catch oom();
    }

    fn swap(self: *Context, text: []const u8, needle: []const u8, replacement: []const u8) []const u8 {
        return std.mem.replaceOwned(u8, self.arena, text, needle, replacement) catch oom();
    }
};

/// What replaces a matched declaration.
const Replacement = union(enum) {
    text: []const u8,
    /// The declaration with trailing whitespace removed, then a line break and this line.
    append_line: []const u8,
    /// The initializer, also loading the identity registry.
    add_registry,
};

/// Replace the one top-level declaration starting with `declaration` when its
/// whole text matches `expected` and nothing continues it on following lines.
fn replaceDeclaration(c: *Context, source: []const u8, declaration: []const u8, expected: []const u8, replacement: Replacement, error_message: []const u8) Problem![]const u8 {
    const starts = try c.re(c.cat(&.{ "^", declaration }), true).all(c.arena, source);
    if (starts.len != 1) return c.refuse(error_message);
    const start = starts[0].start;
    const m = c.re(c.cat(&.{ expected, "[ \\t]*(?=\\n|\\Z)" }), true).matchAt(c.arena, source, start) orelse
        return c.refuse(error_message);
    const tail = source[m.end..];
    var following: []const u8 = "";
    var lines = std.mem.splitScalar(u8, tail, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (std.mem.trim(u8, line, whitespace).len == 0) continue;
        if (std.mem.startsWith(u8, std.mem.trimStart(u8, line, whitespace), "#")) continue;
        following = line;
        break;
    }
    if ((following.len > 0 and isSpace(following[0])) or std.mem.startsWith(u8, following, ".") or std.mem.startsWith(u8, following, "|>"))
        return c.refuse(error_message);
    const value = switch (replacement) {
        .text => |text| text,
        .append_line => |line| c.cat(&.{ std.mem.trimEnd(u8, m.slice(), whitespace), "\n", line }),
        .add_registry => registry: {
            const whole = m.slice();
            const marker = "Ok({ db: db })";
            const at = std.mem.lastIndexOf(u8, whole, marker) orelse return c.refuse("not enough values to unpack (expected 2, got 1)");
            break :registry c.cat(&.{ whole[0..at], "Ok({ db, users: Credentials.required!()? })", whole[at + marker.len ..] });
        },
    };
    return c.cat(&.{ source[0..start], value, tail });
}

const whitespace = " \t\n\r\x0b\x0c";

fn isSpace(byte: u8) bool {
    return std.mem.indexOfScalar(u8, whitespace, byte) != null;
}

/// A pattern matching `text` line by line, with any indentation where `text` is indented.
fn stockBlock(c: *Context, text: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var first = true;
    while (lines.next()) |line| {
        if (!first) out.append(c.arena, '\n') catch oom();
        first = false;
        if (line.len > 0 and isSpace(line[0])) out.appendSlice(c.arena, "[ \\t]+") catch oom();
        out.appendSlice(c.arena, escape(c.arena, std.mem.trimStart(u8, line, whitespace)) catch oom()) catch oom();
    }
    return out.items;
}

/// Whether the app's context already holds `users : Identity.Registry`.
fn declaresRegistry(c: *Context, source: []const u8) bool {
    var record = typeBody(c, source, "Context");
    const state = (Regex.compile(c.arena, "Serve\\.Running\\(\\s*(.*?)\\s*\\)", .{ .dotall = true }) catch oom()).fullMatch(c.arena, record) orelse return false;
    record = state.group(1).?;
    if ((Regex.compile(c.arena, "[A-Z]\\w*", .{}) catch oom()).fullMatch(c.arena, record) != null) record = typeBody(c, source, record);
    const field = c.re("(?:^|,)\\s*users\\s*:\\s*Identity\\.Registry\\s*(?:,|$)", false);
    var depth: i32 = 0;
    var start: usize = 0;
    for (record, 0..) |byte, i| {
        const bracket = std.mem.indexOfScalar(u8, "{([})]", byte) orelse continue;
        if (depth == 1 and field.search(c.arena, record[start..i], 0) != null) return true;
        depth += if (bracket < 3) 1 else -1;
        start = i + 1;
    }
    return depth == 1 and field.search(c.arena, record[start..], 0) != null;
}

/// The text of the type declaration `name : ...`, without comments.
fn typeBody(c: *Context, source: []const u8, name: []const u8) []const u8 {
    const pattern = c.cat(&.{ "^", escape(c.arena, name) catch oom(), "[ \\t]*:[ \\t]*(.*?)(?=^[A-Za-z]|\\Z)" });
    const re = Regex.compile(c.arena, pattern, .{ .multiline = true, .dotall = true }) catch oom();
    const m = re.search(c.arena, source, 0) orelse return "";
    const comment = c.re("#[^\\n]*", false);
    const stripped, _ = comment.replace(c.arena, m.group(1).?, null, {}, nothing) catch oom();
    return std.mem.trim(u8, stripped, whitespace);
}

fn nothing(_: void, _: Match) Allocator.Error![]const u8 {
    return "";
}

/// main.roc with the feature's import, actions and migration registered.
pub fn register(c: *Context, original: []const u8, feature: []const u8) Problem![]const u8 {
    var source = original;
    const error_message = "Expected the starter imports, actions and migrations in main.roc. See the feature layout guide.";
    const entries = [_]struct { []const u8, []const u8 }{
        .{ "imports", c.fmt("import {s}", .{feature}) },
        .{ "features", c.fmt("    .concat({s}.actions)", .{feature}) },
        .{ "migrations", c.fmt("    .append({s}.migration)", .{feature}) },
    };
    for (entries) |entry| {
        const registry, const line = entry;
        const marker = c.re(c.fmt("^[ \\t]*# rook: {s}[ \\t]*$", .{registry}), true);
        if (marker.search(c.arena, source, 0) != null) {
            source, const count = try marker.replace(c.arena, source, null, With{ .arena = c.arena, .text = line }, beforeMarker);
            if (count != 1) return c.refuse(error_message);
        } else if (std.mem.eql(u8, registry, "imports")) {
            source = try replaceDeclaration(c, source, "import host\\.Starter\\b", "import host\\.Starter", .{ .text = c.cat(&.{ line, "\nimport host.Starter" }) }, error_message);
        } else {
            const features = std.mem.eql(u8, registry, "features");
            const name = if (features) "actions" else "migrations";
            const method = if (features) "concat" else "append";
            const field = if (features) "actions" else "migration";
            const declaration = c.cat(&.{ name, "[ \\t]*=" });
            const chain = c.fmt("(?:\\s*\\.{s}\\([A-Z]\\w*\\.{s}\\))*", .{ method, field });
            var list_literal: []const u8 = "\\s*\\[[^\\n]*(?:\\n[ \\t]+[^\\n]*)*?(?:\\n[ \\t]*)?\\]";
            if (features and c.search(c.cat(&.{ declaration, "\\s*Layer\\.public\\(" }), source, false) != null)
                list_literal = c.cat(&.{ "\\s*Layer\\.public\\(", list_literal, "\\s*\\)" });
            source = try replaceDeclaration(c, source, declaration, c.cat(&.{ declaration, list_literal, chain }), .{ .append_line = line }, error_message);
        }
    }
    return source;
}

/// Text and the arena to build a replacement with.
const With = struct { arena: Allocator, text: []const u8 };

/// The registration line, then the marker it goes above.
fn beforeMarker(with: With, m: Match) Allocator.Error![]const u8 {
    return std.mem.concat(with.arena, u8, &.{ with.text, "\n", m.slice() });
}

/// main.roc moved from the starter to SQL storage, and with an identity
/// registry when `owner` routes need one.
pub fn promote(c: *Context, original: []const u8, template: []const u8, owner: bool) Problem![]const u8 {
    var source = original;
    const from = std.mem.indexOf(u8, template, "migrations :") orelse return c.refuse("substring not found");
    const routes_at = std.mem.indexOfPos(u8, template, from, "routes = ") orelse return c.refuse("Missing starter routes");
    const program_start = std.mem.indexOfPos(u8, template, routes_at, "program = ") orelse return c.refuse("Missing starter program");
    const stored = std.mem.trimEnd(u8, c.cat(&.{ template[from..routes_at], template[program_start..] }), whitespace);
    const db_context = "Context : Serve.Running({ db : Database.Connection })";
    if (c.search("^import host\\.Starter[ \\t]*$", source, true) != null and
        c.search("^(?:migrations[ \\t]*=|[ \\t]*# rook: migrations[ \\t]*$)", source, true) == null)
    {
        const error_message = "Custom startup detected. Register SQL migrations and application state explicitly.";
        source = try replaceDeclaration(c, source, "program[ \\t]*=", "program = Starter\\.program\\(routes,[ \\t]*init!\\)", .{ .text = "" }, error_message);
        source = try replaceDeclaration(c, source, "Context[ \\t]*:", try escape(c.arena, "Context : Serve.Running({})"), .{ .text = db_context }, error_message);
        source = try replaceDeclaration(c, source, "init![ \\t]*=", try escape(c.arena, "init! = || Ok({})"), .{ .text = stored }, error_message);
        const imports = if (importsOf(c, source).contains("sql.Database")) "import host.Starter" else "import host.Starter\nimport sql.Database";
        source = try replaceDeclaration(c, source, "import host\\.Starter\\b", "import host\\.Starter", .{ .text = imports }, error_message);
        const header = c.re("\\A(?:[ \\t]*(?:#[^\\n]*)?\\n)*app \\[Context, program\\] \\{[ \\t]*\\n", false).matchAt(c.arena, source, 0) orelse
            return c.refuse(error_message);
        const body = source[header.end..];
        const end = c.search("^\\}[ \\t]*$", body, true);
        if (end == null or c.search("^[ \\t]*sql[ \\t]*:", body[0..end.?.start], true) != null)
            return c.refuse("Register the rook-sql dependency and migrations explicitly in this custom app header.");
        const libraries = if (c.re("^[ \\t]*rook[ \\t]*:[ \\t]*\"([^\"\\n]*)/rook/main\\.roc\"", true).search(c.arena, body[0..end.?.start], 0)) |m| m.group(1).? else "../../libraries";
        source = c.cat(&.{ source[0..header.end], "    sql: \"", libraries, "/rook-sql/main.roc\",\n", body });
    }

    if (owner and !declaresRegistry(c, source)) {
        const error_message = "Register users : Identity.Registry and initialize it in custom application state before generating owner-scoped routes.";
        source = try replaceDeclaration(c, source, "Context[ \\t]*:", try escape(c.arena, db_context), .{ .text = "Context : Serve.Running({ db : Database.Connection, users : Identity.Registry })" }, error_message);
        const init_at = std.mem.indexOf(u8, stored, "init! =") orelse return c.refuse("substring not found");
        const program_at = std.mem.indexOf(u8, stored, "program =") orelse return c.refuse("substring not found");
        const init = std.mem.trim(u8, stored[init_at..program_at], whitespace);
        var declaration: []const u8 = "init![ \\t]*=";
        var pattern = stockBlock(c, init);
        if (c.search("^init![ \\t]*=", source, true) == null) {
            declaration = "program[ \\t]*=";
            const field = c.cat(&.{ "init!:", init["init! =".len..] });
            const block = stockBlock(c, c.cat(&.{ "    ", c.swap(field, "\n", "\n    "), "," }));
            pattern = c.cat(&.{ "program = Serve\\.configured\\(\\{\\n(?:[ \\t]+[^\\n]*\\n)*?", block, "\\n\\}\\)" });
        }
        source = try replaceDeclaration(c, source, declaration, pattern, .add_registry, error_message);
        const existing = importsOf(c, source);
        var imports: std.ArrayList(u8) = .empty;
        for ([_][]const u8{ "rook.Identity", "host.Credentials" }) |name| {
            if (existing.contains(name)) continue;
            imports.appendSlice(c.arena, c.fmt("import {s}\n", .{name})) catch oom();
        }
        imports.appendSlice(c.arena, "import host.Serve") catch oom();
        source = try replaceDeclaration(c, source, "import host\\.Serve\\b", "import host\\.Serve", .{ .text = imports.items }, error_message);
    }
    return source;
}

/// The modules main.roc imports, as `import a.B` lines name them.
fn importsOf(c: *Context, source: []const u8) std.StringHashMapUnmanaged(void) {
    var names: std.StringHashMapUnmanaged(void) = .empty;
    const line = c.re("^import ([\\w.]+)[ \\t]*$", true);
    for (line.all(c.arena, source) catch oom()) |m| names.put(c.arena, m.group(1).?, {}) catch oom();
    return names;
}

pub fn pluralize(c: *Context, name: []const u8) []const u8 {
    const lower = std.ascii.lowerString(c.arena.alloc(u8, name.len) catch oom(), name);
    if (lower.len >= 2 and lower[lower.len - 1] == 'y' and std.mem.indexOfScalar(u8, "aeiou", lower[lower.len - 2]) == null)
        return c.cat(&.{ name[0 .. name.len - 1], "ies" });
    for ([_][]const u8{ "s", "x", "z", "ch", "sh" }) |ending| {
        if (std.mem.endsWith(u8, lower, ending)) return c.cat(&.{ name, "es" });
    }
    return c.cat(&.{ name, "s" });
}

/// `OrderItems` as a URL path segment: `order-items`.
fn kebab(c: *Context, name: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (name, 0..) |byte, i| {
        if (i > 0 and std.ascii.isUpper(byte) and (std.ascii.isLower(name[i - 1]) or std.ascii.isDigit(name[i - 1])))
            out.append(c.arena, '-') catch oom();
        out.append(c.arena, std.ascii.toLower(byte)) catch oom();
    }
    return out.items;
}

fn matches(c: *Context, pattern: []const u8, text: []const u8) bool {
    return (Regex.compile(c.arena, pattern, .{}) catch oom()).fullMatch(c.arena, text) != null;
}

fn oneOf(value: []const u8, choices: []const []const u8) bool {
    for (choices) |choice| if (std.mem.eql(u8, value, choice)) return true;
    return false;
}

/// The files a resource adds, and main.roc's new text.
const Plan = struct {
    feature: []const u8,
    path: []const u8,
    migration: []const u8,
    main: []const u8,
    module: []const u8,
    sql: []const u8,
    /// The data module of the context layout.
    store: ?[]const u8,
};

/// Generate the resource `options` describes in the app at the absolute path `app`.
pub fn generate(repo: Repo, c: *Context, app: []const u8, options: Options) Problem!void {
    const scope = options.scope;
    if (scope != null and !std.mem.eql(u8, scope.?, "owner")) return c.refuse("Unknown resource scope");
    if (!oneOf(options.layout, &.{ "feature", "context" })) return c.refuse("Unknown feature layout");
    const access = options.write_access;
    if (!oneOf(access, &.{ "policy", "public", "owner" }) or (std.mem.eql(u8, access, "owner") and scope == null) or (std.mem.eql(u8, access, "public") and scope != null))
        return c.refuse("Unknown write access policy");
    if (!matches(c, "[A-Z][A-Za-z0-9]{0,48}", options.singular)) return c.refuse("Supply a singular PascalCase name such as Order.");
    const feature = options.plural orelse pluralize(c, options.singular);
    if (!matches(c, "[A-Z][A-Za-z0-9]{0,50}", feature)) return c.refuse("Use a PascalCase plural module name.");
    const path = kebab(c, feature);
    const table = c.cat(&.{ "resource_", c.swap(path, "-", "_") });
    const main = join(c, app, "main.roc");
    const main_stat = std.Io.Dir.cwd().statFile(repo.io, main, .{}) catch null;
    if (main_stat == null or main_stat.?.kind != .file) return c.refuse("Create the application first with rook new NAME.");

    // One generator at a time per app.
    // Iterable, so the handle is a real descriptor that flock accepts.
    const dir = std.Io.Dir.cwd().openDir(repo.io, app, .{ .iterate = true }) catch |err| fail("Cannot open {s}: {t}", .{ app, err });
    defer dir.close(repo.io);
    const handle: std.Io.File = .{ .handle = dir.handle, .flags = .{ .nonblocking = false } };
    handle.lock(repo.io, .exclusive) catch |err| fail("Cannot lock {s}: {t}", .{ app, err });

    const plan = try planResource(repo, c, app, feature, path, table, options);
    write(repo, c, app, plan);
    repo.out(c.fmt("Created {s}.roc and migrations/{s}. Mounted /{s}.\n", .{ plan.feature, plan.migration, plan.path }));
}

fn planResource(repo: Repo, c: *Context, app: []const u8, feature: []const u8, path: []const u8, table: []const u8, options: Options) Problem!Plan {
    const scope = options.scope != null;
    const api = options.api;
    const main = join(c, app, "main.roc");
    var source: []const u8 = repo.readFile(main, 16 << 20) orelse fail("Cannot read {s}", .{main});
    const template = c.swap(readTemplate(repo, c, "main.roc"), "__APP__", std.fs.path.basename(app));
    const hello = repo.readFile(repo.path(&.{ "examples", "minimal", "main.roc" }), 1 << 20) orelse "";
    if (std.mem.eql(u8, source, hello)) source = template;
    source = try promote(c, source, template, scope);

    const folder = join(c, app, "migrations");
    var version: u32 = 1;
    var taken = false;
    if (std.Io.Dir.cwd().openDir(repo.io, folder, .{ .iterate = true })) |migrations| {
        defer migrations.close(repo.io);
        var entries = migrations.iterate();
        const suffix = c.cat(&.{ "_", table, ".sql" });
        while (entries.next(repo.io) catch null) |entry| {
            const name = entry.name;
            if (name.len == 0 or name[0] == '.') continue;
            if (std.mem.endsWith(u8, name, suffix)) taken = true;
            if (!std.ascii.isDigit(name[0]) or !std.mem.endsWith(u8, name, ".sql")) continue;
            const underscore = std.mem.indexOfScalar(u8, name, '_') orelse continue;
            if (underscore >= name.len - ".sql".len) continue;
            const number = std.fmt.parseInt(u32, name[0..underscore], 10) catch
                return c.refuse(c.fmt("invalid literal for int() with base 10: '{s}'", .{name[0..underscore]}));
            version = @max(version, number + 1);
        }
    } else |_| {}
    const migration = c.fmt("{d:0>4}_{s}.sql", .{ version, table });
    source = try register(c, source, feature);
    if (repo.exists(join(c, app, c.cat(&.{ feature, ".roc" }))) or taken) return c.refuse(c.fmt("{s} already exists.", .{feature}));

    const allow = oneOf(options.write_access, &.{ "public", "owner" });
    // Substitution must happen before roc fmt; this is not a Roc module yet.
    var code = c.swap(readTemplate(repo, c, "Feature.roc.tmpl"), "__ALLOW_WRITE__", if (allow) "True" else "False");
    if (api) code = c.cat(&.{ "import rook.Output\n", code });
    const data_name = c.cat(&.{ feature, "Store" });
    const store = c.swap(readTemplate(repo, c, if (scope) "owner.store" else "resource.store"), "__TABLE__", table);
    var imports: []const u8 = "import pf.Sqlite\nimport sql.Postgres\nimport sql.Read";
    if (scope) {
        imports = c.cat(&.{ imports, "\nimport rook.Identity" });
        code = c.swap(code, "Database.Connection,", "{connection:Database.Connection,principal:Identity.Principal},");
        code = c.swap(code, "    actions = [", c.cat(&.{ readTemplate(repo, c, "owner.routes"), "\n    actions = [\n        shop_action," }));
        code = c.swap(code, "    actions = [",
            \\    unauthorized = Layer.denial(Identity.unauthorized("Rook"))
            \\    authorize! = |req,ctx| match Identity.authenticate(ctx.users,req) {
            \\        Ok(principal) => Ok({db:{connection:ctx.db,principal}})
            \\        Err(_) => Err(unauthorized)
            \\    }
            \\    actions = [
        );
        code = c.swap(code, "    actions = [", "    actions = Layer.guard([unauthorized], authorize!).routes([");
    } else {
        code = c.swap(code, "    actions = [", "    actions = Layer.public([");
    }
    code = c.cat(&.{ "import rook.Layer\n", c.swap(code, "__JSON_ACTIONS__\n    ]", "__JSON_ACTIONS__\n    ])") });
    var context: ?[]const u8 = null;
    if (std.mem.eql(u8, options.layout, "context")) {
        context = c.cat(&.{ imports, "\nimport sql.Database\n\n", data_name, " :: [].{\n", store, "}\n" });
        code = c.swap(code, "__STORE_IMPORTS__", c.cat(&.{ if (scope) "import rook.Identity\n" else "", "import ", data_name }));
        code = c.swap(code, "__STORE_FUNCTIONS__", "");
        code = c.swap(code, "__STORE__", c.cat(&.{ data_name, "." }));
    } else {
        code = c.swap(code, "__STORE_IMPORTS__", imports);
        code = c.swap(code, "__STORE_FUNCTIONS__", store);
        code = c.swap(code, "__STORE__", "");
    }
    for ([_][2][]const u8{ .{ "__JSON_SCHEMAS__", "api.schemas" }, .{ "__JSON_ENDPOINTS__", "api.endpoints" }, .{ "__JSON_ACTIONS__", "api.routes" } }) |pair| {
        code = c.swap(code, pair[0], if (api) std.mem.trim(u8, readTemplate(repo, c, pair[1]), whitespace) else "");
    }
    for ([_][2][]const u8{
        .{ "__FEATURE__", feature },
        .{ "__PATH__", path },
        .{ "__TABLE__", table },
        .{ "__VERSION__", c.fmt("{d}", .{version}) },
        .{ "__MIGRATION__", migration },
        .{ "__API_LOCATION__", if (api) "api_show.href(id)" else "show.href(id)" },
    }) |pair| code = c.swap(code, pair[0], pair[1]);
    const sql = if (scope)
        c.fmt("CREATE TABLE {s} (owner TEXT NOT NULL,id TEXT NOT NULL,title TEXT NOT NULL,PRIMARY KEY(owner,id))\n", .{table})
    else
        c.fmt("CREATE TABLE {s} (id TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL)\n", .{table});
    return .{ .feature = feature, .path = path, .migration = migration, .main = source, .module = code, .sql = sql, .store = context };
}

/// Format the new modules, then link them into place without replacing any
/// file, and replace main.roc last.
fn write(repo: Repo, c: *Context, app: []const u8, plan: Plan) void {
    const folder = join(c, app, "migrations");
    std.Io.Dir.cwd().createDirPath(repo.io, folder) catch |err| fail("Cannot create {s}: {t}", .{ folder, err });
    const scratch = Repo.Scratch.create(repo, app);
    defer scratch.remove(repo);
    const module_name = c.cat(&.{ plan.feature, ".roc" });
    var files: std.ArrayList([2][]const u8) = .empty; // scratch name, destination
    const put = struct {
        fn f(r: Repo, dir: []const u8, name: []const u8, text: []const u8) []const u8 {
            const full = std.fs.path.join(r.arena, &.{ dir, name }) catch oom();
            std.Io.Dir.cwd().writeFile(r.io, .{ .sub_path = full, .data = text }) catch |err| fail("Cannot write {s}: {t}", .{ full, err });
            return full;
        }
    }.f;
    const module = put(repo, scratch.path, module_name, plan.module);
    const main = put(repo, scratch.path, "main.roc", plan.main);
    var formatted: std.ArrayList([]const u8) = .empty;
    formatted.appendSlice(c.arena, &.{ repo.compiler(), "fmt", module, main }) catch oom();
    if (plan.store) |store| {
        const name = c.cat(&.{ plan.feature, "Store.roc" });
        const file = put(repo, scratch.path, name, store);
        formatted.append(c.arena, file) catch oom();
        files.append(c.arena, .{ file, join(c, app, name) }) catch oom();
    }
    const quiet = std.process.run(c.arena, repo.io, .{ .argv = formatted.items, .environ_map = repo.environ }) catch |err| fail("Cannot run roc fmt: {t}", .{err});
    // `fail` exits without running deferred code, so each failure removes the scratch first.
    if (quiet.term != .exited or quiet.term.exited != 0) {
        scratch.remove(repo);
        fail("roc fmt failed:\n{s}{s}", .{ quiet.stdout, quiet.stderr });
    }
    files.append(c.arena, .{ put(repo, scratch.path, plan.migration, plan.sql), join(c, folder, plan.migration) }) catch oom();
    files.append(c.arena, .{ module, join(c, app, module_name) }) catch oom();
    for (files.items, 0..) |pair, i| {
        std.Io.Dir.cwd().hardLink(pair[0], std.Io.Dir.cwd(), pair[1], repo.io, .{}) catch |err| {
            for (files.items[0..i]) |created| std.Io.Dir.cwd().deleteFile(repo.io, created[1]) catch {};
            scratch.remove(repo);
            fail("Cannot create {s}: {t}", .{ pair[1], err });
        };
    }
    std.Io.Dir.renameAbsolute(main, join(c, app, "main.roc"), repo.io) catch |err| {
        for (files.items) |created| std.Io.Dir.cwd().deleteFile(repo.io, created[1]) catch {};
        scratch.remove(repo);
        fail("Cannot replace main.roc: {t}", .{err});
    };
}

fn readTemplate(repo: Repo, c: *Context, name: []const u8) []const u8 {
    const full = repo.path(&.{ "tools", "templates", name });
    _ = c;
    return repo.readFile(full, 1 << 20) orelse fail("Cannot read {s}", .{full});
}

fn join(c: *Context, a: []const u8, b: []const u8) []const u8 {
    return std.fs.path.join(c.arena, &.{ a, b }) catch oom();
}

/// A template read from the repository the tests run in.
fn testTemplate(arena: Allocator, name: []const u8) ![]const u8 {
    const io = std.testing.io;
    var dir: []const u8 = try std.Io.Dir.cwd().realPathFileAlloc(io, ".", arena);
    while (true) {
        const candidate = try std.fs.path.join(arena, &.{ dir, "tools/templates", name });
        if (std.Io.Dir.cwd().readFileAlloc(io, candidate, arena, .limited(1 << 20))) |text| return text else |_| {}
        dir = std.fs.path.dirname(dir) orelse return error.FileNotFound;
    }
}

test "promote and register keep custom startup code intact" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var c: Context = .{ .arena = arena };
    const simple = try testTemplate(arena, "simple.roc");
    const database = try testTemplate(arena, "main.roc");
    const contains = struct {
        fn f(haystack: []const u8, needle: []const u8) bool {
            return std.mem.indexOf(u8, haystack, needle) != null;
        }
    }.f;

    var marked = c.swap(simple, "import host.Starter", "import host.Starter\n# rook: imports");
    marked = c.swap(marked, "public([hello.handle(greet!)])", "public([hello.handle(greet!)])\n    # rook: features");
    const upgraded = try promote(&c, marked, database, false);
    const promoted = try promote(&c, database, database, true);
    try std.testing.expect(contains(promoted, "Credentials.required!()?"));

    const custom_list = c.swap(database, "[hello.handle(greet!)]", "[\n    first,\n    second,\n]");
    for ([_][]const u8{ upgraded, custom_list }) |source| {
        const updated = try register(&c, try register(&c, source, "Orders"), "Invoices");
        for ([_][]const u8{ "actions", "migration" }) |field| {
            const orders = std.mem.indexOf(u8, updated, c.cat(&.{ "Orders.", field })).?;
            const invoices = std.mem.indexOf(u8, updated, c.cat(&.{ "Invoices.", field })).?;
            try std.testing.expect(orders < invoices);
        }
    }
    try std.testing.expect(!contains(try register(&c, custom_list, "Orders"), "# rook:"));

    const alias = c.swap(database, "Context : Serve.Running({ db : Database.Connection })", "State : { db : Database.Connection, users : Identity.Registry }\nContext : Serve.Running(State)");
    try std.testing.expectEqualStrings(alias, try promote(&c, alias, database, true));

    // Custom initializers are refused rather than replaced.
    for ([_]struct { []const u8, bool }{
        .{ c.swap(simple, "init! = || Ok({})", "init! = || Ok({})\n    |> custom"), false },
        .{ c.swap(simple, "program = Starter.program(routes, init!)", "program = other\n# program = Starter.program(routes, init!)"), false },
        .{ c.swap(database, "{ db : Database.Connection }", "{ nested : { users : Identity.Registry }, db : Database.Connection }"), true },
        .{ c.cat(&.{ c.swap(database, "db = Database.open!", "db = Custom.open!"), "\nkeep_state = |db| Ok({ db: db })\n" }), true },
    }) |case| {
        const source, const owner = case;
        try std.testing.expectError(error.Refused, promote(&c, source, database, owner));
        var lower = try arena.dupe(u8, c.message);
        lower = std.ascii.lowerString(lower, lower);
        try std.testing.expect(contains(lower, "custom"));
    }
}

test pluralize {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    var c: Context = .{ .arena = state.allocator() };
    for ([_][2][]const u8{ .{ "Order", "Orders" }, .{ "City", "Cities" }, .{ "Day", "Days" }, .{ "Box", "Boxes" }, .{ "Batch", "Batches" } }) |case|
        try std.testing.expectEqualStrings(case[1], pluralize(&c, case[0]));
    try std.testing.expectEqualStrings("order-items", kebab(&c, "OrderItems"));
    try std.testing.expectEqualStrings("v2-notes", kebab(&c, "V2Notes"));
}
