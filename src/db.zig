//! SQLite persistence layer, written against the C API of SQLite3
//! (sqlite3.h is pulled into Zig by translate-c, see src/c_sdl.h).
const std = @import("std");
const Allocator = std.mem.Allocator;
const c = @import("c.zig");
const sql = c.sdl;
const model = @import("model.zig");
const icons = @import("icons.zig");

const schema_sql: [:0]const u8 =
    \\CREATE TABLE IF NOT EXISTS pages (
    \\  id INTEGER PRIMARY KEY,
    \\  title TEXT NOT NULL DEFAULT '',
    \\  icon TEXT NOT NULL DEFAULT 'file',
    \\  cover INTEGER NOT NULL DEFAULT 0,
    \\  favorite INTEGER NOT NULL DEFAULT 0,
    \\  trashed INTEGER NOT NULL DEFAULT 0,
    \\  created_at INTEGER NOT NULL,
    \\  updated_at INTEGER NOT NULL
    \\);
    \\CREATE TABLE IF NOT EXISTS blocks (
    \\  id INTEGER PRIMARY KEY,
    \\  page_id INTEGER NOT NULL REFERENCES pages(id) ON DELETE CASCADE,
    \\  position INTEGER NOT NULL,
    \\  kind TEXT NOT NULL,
    \\  status INTEGER NOT NULL DEFAULT 0,
    \\  text TEXT NOT NULL DEFAULT ''
    \\);
    \\CREATE INDEX IF NOT EXISTS idx_blocks_page ON blocks(page_id, position);
    \\CREATE TABLE IF NOT EXISTS settings (
    \\  key TEXT PRIMARY KEY,
    \\  value TEXT NOT NULL
    \\);
;

pub const Store = struct {
    gpa: Allocator,
    db: ?*sql.sqlite3 = null,
    path: [:0]u8,

    pub fn open(gpa: Allocator, path: [:0]const u8) !Store {
        var raw: ?*sql.sqlite3 = null;
        const rc = sql.sqlite3_open(path.ptr, &raw);
        if (rc != sql.SQLITE_OK or raw == null) {
            if (raw) |db| _ = sql.sqlite3_close(db);
            std.log.err("cannot open database at {s}", .{path});
            return error.DatabaseOpenFailed;
        }
        var store = Store{
            .gpa = gpa,
            .db = raw,
            .path = try gpa.printSentinel("{s}", .{path}, 0),
        };
        errdefer store.close();
        try store.exec("PRAGMA foreign_keys = ON;");
        try store.exec(schema_sql);
        return store;
    }

    pub fn close(self: *Store) void {
        if (self.db) |db| {
            _ = sql.sqlite3_close(db);
            self.db = null;
        }
        self.gpa.free(self.path);
    }

    fn logSqlite(self: *Store, what: []const u8) void {
        const msg: []const u8 = if (self.db) |db| std.mem.span(sql.sqlite3_errmsg(db)) else "no database";
        std.log.err("sqlite ({s}): {s}", .{ what, msg });
    }

    pub fn exec(self: *Store, statement: [:0]const u8) !void {
        var errmsg: [*c]u8 = null;
        const rc = sql.sqlite3_exec(self.db, statement.ptr, null, null, &errmsg);
        if (rc != sql.SQLITE_OK) {
            if (errmsg != null) {
                std.log.err("sqlite exec: {s}", .{std.mem.span(errmsg)});
                sql.sqlite3_free(errmsg);
            } else {
                self.logSqlite("exec");
            }
            return error.SqliteFailed;
        }
    }

    fn prepare(self: *Store, statement: [:0]const u8) !*sql.sqlite3_stmt {
        var stmt: ?*sql.sqlite3_stmt = null;
        const rc = sql.sqlite3_prepare_v2(self.db, statement.ptr, -1, &stmt, null);
        if (rc != sql.SQLITE_OK or stmt == null) {
            self.logSqlite("prepare");
            return error.SqliteFailed;
        }
        return stmt.?;
    }

    fn stepDone(self: *Store, stmt: *sql.sqlite3_stmt, what: []const u8) !void {
        const rc = sql.sqlite3_step(stmt);
        if (rc != sql.SQLITE_DONE) {
            std.log.err("sqlite step ({s}) rc={d}", .{ what, rc });
            self.logSqlite(what);
            return error.SqliteFailed;
        }
    }

    fn bindText(stmt: *sql.sqlite3_stmt, idx: c_int, text: []const u8) !void {
        const rc = sql.sqlite3_bind_text(stmt, idx, text.ptr, @intCast(text.len), sql.SQLITE_STATIC);
        if (rc != sql.SQLITE_OK) return error.SqliteFailed;
    }

    fn bindInt(stmt: *sql.sqlite3_stmt, idx: c_int, value: i64) !void {
        const rc = sql.sqlite3_bind_int64(stmt, idx, value);
        if (rc != sql.SQLITE_OK) return error.SqliteFailed;
    }

    fn columnText(stmt: *sql.sqlite3_stmt, idx: c_int) []const u8 {
        const p = sql.sqlite3_column_text(stmt, idx);
        if (p == null) return "";
        const n = sql.sqlite3_column_bytes(stmt, idx);
        if (n <= 0) return "";
        return p[0..@intCast(n)];
    }

    pub fn load(self: *Store, ws: *model.Workspace) !void {
        {
            const stmt = try self.prepare("SELECT id, title, icon, cover, favorite, trashed, created_at, updated_at FROM pages ORDER BY id;");
            defer _ = sql.sqlite3_finalize(stmt);
            while (true) {
                const rc = sql.sqlite3_step(stmt);
                if (rc == sql.SQLITE_DONE) break;
                if (rc != sql.SQLITE_ROW) {
                    self.logSqlite("load pages");
                    return error.SqliteFailed;
                }
                const id: u64 = @intCast(sql.sqlite3_column_int64(stmt, 0));
                const page = try ws.addPageRaw(id, columnText(stmt, 1));
                page.icon = icons.fromName(columnText(stmt, 2));
                const raw_cover = sql.sqlite3_column_int64(stmt, 3);
                page.cover = if (raw_cover >= 0 and raw_cover < model.cover_count) @intCast(raw_cover) else model.no_cover;
                page.favorite = sql.sqlite3_column_int64(stmt, 4) != 0;
                page.trashed = sql.sqlite3_column_int64(stmt, 5) != 0;
                page.created_at = sql.sqlite3_column_int64(stmt, 6);
                page.updated_at = sql.sqlite3_column_int64(stmt, 7);
            }
        }
        {
            const stmt = try self.prepare("SELECT id, page_id, kind, status, text FROM blocks ORDER BY page_id, position, id;");
            defer _ = sql.sqlite3_finalize(stmt);
            while (true) {
                const rc = sql.sqlite3_step(stmt);
                if (rc == sql.SQLITE_DONE) break;
                if (rc != sql.SQLITE_ROW) {
                    self.logSqlite("load blocks");
                    return error.SqliteFailed;
                }
                const id: u64 = @intCast(sql.sqlite3_column_int64(stmt, 0));
                const page_id: u64 = @intCast(sql.sqlite3_column_int64(stmt, 1));
                const page = ws.findPage(page_id) orelse continue;
                const status: u8 = @intCast(@min(@max(sql.sqlite3_column_int64(stmt, 3), 0), 2));
                try ws.addBlockWithId(page, id, model.kindFromStr(columnText(stmt, 2)), status, columnText(stmt, 4));
            }
        }
        for (ws.pages.items) |*page| ws.ensureContent(page);
    }

    /// Persist the whole workspace as one transaction. Small local workspaces
    /// make this simpler and safer than tracking per-row dirty flags.
    pub fn save(self: *Store, ws: *model.Workspace) !void {
        try self.exec("BEGIN IMMEDIATE;");
        errdefer self.exec("ROLLBACK;") catch {};

        try self.exec("DELETE FROM blocks; DELETE FROM pages;");

        {
            const stmt = try self.prepare("INSERT INTO pages (id, title, icon, cover, favorite, trashed, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?);");
            defer _ = sql.sqlite3_finalize(stmt);
            for (ws.pages.items) |p| {
                _ = sql.sqlite3_reset(stmt);
                try bindInt(stmt, 1, @intCast(p.id));
                try bindText(stmt, 2, p.title);
                try bindText(stmt, 3, icons.name(p.icon));
                try bindInt(stmt, 4, p.cover);
                try bindInt(stmt, 5, if (p.favorite) 1 else 0);
                try bindInt(stmt, 6, if (p.trashed) 1 else 0);
                try bindInt(stmt, 7, p.created_at);
                try bindInt(stmt, 8, p.updated_at);
                try self.stepDone(stmt, "insert page");
            }
        }
        {
            const stmt = try self.prepare("INSERT INTO blocks (id, page_id, position, kind, status, text) VALUES (?, ?, ?, ?, ?, ?);");
            defer _ = sql.sqlite3_finalize(stmt);
            for (ws.pages.items) |p| {
                for (p.blocks.items, 0..) |b, pos| {
                    _ = sql.sqlite3_reset(stmt);
                    try bindInt(stmt, 1, @intCast(b.id));
                    try bindInt(stmt, 2, @intCast(p.id));
                    try bindInt(stmt, 3, @intCast(pos));
                    try bindText(stmt, 4, model.kindAsStr(b.kind));
                    try bindInt(stmt, 5, b.status);
                    try bindText(stmt, 6, b.text);
                    try self.stepDone(stmt, "insert block");
                }
            }
        }
        try self.exec("COMMIT;");
    }

    pub fn getSetting(self: *Store, key: []const u8, buf: []u8) ?[]const u8 {
        const stmt = self.prepare("SELECT value FROM settings WHERE key = ?;") catch return null;
        defer _ = sql.sqlite3_finalize(stmt);
        bindText(stmt, 1, key) catch return null;
        if (sql.sqlite3_step(stmt) != sql.SQLITE_ROW) return null;
        const val = columnText(stmt, 0);
        const n = @min(val.len, buf.len);
        @memcpy(buf[0..n], val[0..n]);
        return buf[0..n];
    }

    pub fn setSetting(self: *Store, key: []const u8, value: []const u8) void {
        const stmt = self.prepare("INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value;") catch return;
        defer _ = sql.sqlite3_finalize(stmt);
        bindText(stmt, 1, key) catch return;
        bindText(stmt, 2, value) catch return;
        _ = sql.sqlite3_step(stmt);
    }

    pub fn isInitialized(self: *Store) bool {
        var buf: [32]u8 = undefined;
        if (self.getSetting("initialized", &buf)) |v| return std.mem.eql(u8, v, "1");
        return false;
    }

    pub fn markInitialized(self: *Store) void {
        self.setSetting("initialized", "1");
    }
};

// ---------------------------------------------------------------------------
// First-run demo content
// ---------------------------------------------------------------------------

const SeedBlock = struct {
    kind: model.BlockKind,
    text: []const u8,
    status: u8 = 0,
};

fn setBlocks(ws: *model.Workspace, page: *model.Page, specs: []const SeedBlock) !void {
    while (page.blocks.items.len > 0) ws.removeBlock(page, page.blocks.items.len - 1);
    for (specs) |s| {
        const b = try ws.addBlock(page, page.blocks.items.len, s.kind, s.text);
        b.status = s.status;
    }
}

/// Populate a fresh workspace with a few friendly demo pages.
pub fn seedDemo(ws: *model.Workspace, now_ts: i64) !void {
    const hour: i64 = 3600;
    const day: i64 = 86400;

    // --- Welcome -----------------------------------------------------------
    {
        const page = try ws.createPage("Welcome to Vinote", .bulb, 0, now_ts - day * 5);
        page.favorite = true;
        page.updated_at = now_ts - 120;
        try setBlocks(ws, page, &.{
            .{ .kind = .paragraph, .text = "Vinote is a calm, local-first workspace for notes, docs, and tasks — inspired by AFFiNE and built from scratch with Zig." },
            .{ .kind = .callout, .text = "Everything lives in one SQLite file on your computer. No account, no cloud, no tracking — just your ideas, organized." },
            .{ .kind = .h2, .text = "Write in blocks" },
            .{ .kind = .paragraph, .text = "Every line is a block. Start a line with a Markdown shortcut, or press / to open the insert menu:" },
            .{ .kind = .bullet, .text = "#  ##  ###   for headings" },
            .{ .kind = .bullet, .text = "-  or  1.   for lists, and  []   for a to-do" },
            .{ .kind = .bullet, .text = ">   for quotes,  !!   for callouts, and  ```  for code" },
            .{ .kind = .h2, .text = "Stay in flow" },
            .{ .kind = .paragraph, .text = "Star the pages you revisit, collect every to-do on the Task board, and press Ctrl+K to jump to any page or run a command." },
            .{ .kind = .todo, .text = "Create your first page with Ctrl+N", .status = 2 },
            .{ .kind = .todo, .text = "Open the Task board and drag a card between columns", .status = 1 },
            .{ .kind = .todo, .text = "Type / on a fresh line to try the slash menu", .status = 0 },
            .{ .kind = .todo, .text = "Export this page as Markdown from the ... menu", .status = 0 },
            .{ .kind = .code, .text = "zig build run\n# workspace database:\n# ~/.local/share/vinote/vinote.db" },
            .{ .kind = .quote, .text = "The best note is the one you actually write." },
            .{ .kind = .divider, .text = "" },
            .{ .kind = .paragraph, .text = "Happy writing!" },
        });
    }

    // --- Product Roadmap ---------------------------------------------------
    {
        const page = try ws.createPage("Product Roadmap", .rocket, 1, now_ts - day * 4);
        page.updated_at = now_ts - hour * 3;
        try setBlocks(ws, page, &.{
            .{ .kind = .paragraph, .text = "What we are shipping next — and what we deliberately leave out." },
            .{ .kind = .h2, .text = "Now" },
            .{ .kind = .todo, .text = "Offline-first workspace with SQLite storage", .status = 1 },
            .{ .kind = .todo, .text = "Block editor with Markdown shortcuts and slash menu", .status = 1 },
            .{ .kind = .todo, .text = "Command palette for pages and actions", .status = 2 },
            .{ .kind = .h2, .text = "Next" },
            .{ .kind = .todo, .text = "Page templates (meeting notes, weekly review)", .status = 0 },
            .{ .kind = .todo, .text = "Import existing Markdown folders", .status = 0 },
            .{ .kind = .todo, .text = "Backlinks and a lightweight graph view", .status = 0 },
            .{ .kind = .h2, .text = "Later" },
            .{ .kind = .bullet, .text = "Real-time collaboration over CRDTs" },
            .{ .kind = .bullet, .text = "Mobile companion app" },
            .{ .kind = .callout, .text = "Keep the core small: every feature must earn its place in the sidebar." },
        });
    }

    // --- Reading Notes -----------------------------------------------------
    {
        const page = try ws.createPage("Reading Notes", .book, 2, now_ts - day * 9);
        page.updated_at = now_ts - day - hour;
        try setBlocks(ws, page, &.{
            .{ .kind = .paragraph, .text = "Notes from Thinking in Systems by Donella Meadows." },
            .{ .kind = .h2, .text = "Big ideas" },
            .{ .kind = .bullet, .text = "A system is more than the sum of its parts: stocks, flows, and feedback loops." },
            .{ .kind = .bullet, .text = "Leverage points are places where a small shift can produce big changes." },
            .{ .kind = .bullet, .text = "The goal of a system is what it does, not what it says it does." },
            .{ .kind = .quote, .text = "We can't control systems, but we can dance with them." },
            .{ .kind = .h2, .text = "Favourite leverage points" },
            .{ .kind = .numbered, .text = "The numbers: constants, parameters, subsidies" },
            .{ .kind = .numbered, .text = "The buffers: stabilizing stocks" },
            .{ .kind = .numbered, .text = "The delays: time lags in feedback" },
            .{ .kind = .numbered, .text = "The rules: incentives and constraints" },
            .{ .kind = .numbered, .text = "The goals: what the system optimizes for" },
            .{ .kind = .numbered, .text = "The paradigm: the shared mindset" },
            .{ .kind = .callout, .text = "Paradigms are the sources of systems. Change the thinking, and the system follows." },
            .{ .kind = .todo, .text = "Write a one-page summary for the team", .status = 0 },
        });
    }

    // --- Weekly Review -----------------------------------------------------
    {
        const page = try ws.createPage("Weekly Review", .calendar, 4, now_ts - day * 12);
        page.updated_at = now_ts - day * 2;
        try setBlocks(ws, page, &.{
            .{ .kind = .paragraph, .text = "A 15-minute ritual every Friday to close the week and set up the next one." },
            .{ .kind = .h2, .text = "Checklist" },
            .{ .kind = .todo, .text = "Inbox zero across notes and tasks", .status = 2 },
            .{ .kind = .todo, .text = "Archive finished project pages", .status = 0 },
            .{ .kind = .todo, .text = "Pick three priorities for next week", .status = 0 },
            .{ .kind = .h2, .text = "Prompt" },
            .{ .kind = .quote, .text = "What moved forward this week, and what is still stuck?" },
        });
    }
}
