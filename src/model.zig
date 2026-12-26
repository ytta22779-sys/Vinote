//! Pure domain model for Vinote: pages, blocks, workspace operations,
//! Markdown shortcuts / export and small text utilities. No UI or SQL here.
const std = @import("std");
const Allocator = std.mem.Allocator;
const icons = @import("icons.zig");
const Icon = icons.Icon;
const sys = @import("c.zig").sys;

pub const cover_count: u8 = 6;
/// Sentinel stored in Page.cover when the page has no cover banner.
pub const no_cover: u8 = 255;

pub const BlockKind = enum(u8) {
    paragraph,
    h1,
    h2,
    h3,
    bullet,
    numbered,
    todo,
    quote,
    callout,
    code,
    divider,
};

pub const all_kinds = [_]BlockKind{
    .paragraph, .h1, .h2, .h3, .bullet, .numbered, .todo, .quote, .callout, .code, .divider,
};

pub fn kindLabel(kind: BlockKind) []const u8 {
    return switch (kind) {
        .paragraph => "Text",
        .h1 => "Heading 1",
        .h2 => "Heading 2",
        .h3 => "Heading 3",
        .bullet => "Bulleted list",
        .numbered => "Numbered list",
        .todo => "To-do",
        .quote => "Quote",
        .callout => "Callout",
        .code => "Code",
        .divider => "Divider",
    };
}

pub fn kindHint(kind: BlockKind) []const u8 {
    return switch (kind) {
        .paragraph => "Plain text block",
        .h1 => "Big section heading",
        .h2 => "Medium section heading",
        .h3 => "Small section heading",
        .bullet => "Simple bullet list",
        .numbered => "Numbered list",
        .todo => "Track tasks on the board",
        .quote => "Highlight a citation",
        .callout => "Make a note stand out",
        .code => "Monospace code snippet",
        .divider => "Horizontal line",
    };
}

pub fn kindAsStr(kind: BlockKind) []const u8 {
    return switch (kind) {
        .paragraph => "paragraph",
        .h1 => "h1",
        .h2 => "h2",
        .h3 => "h3",
        .bullet => "bullet",
        .numbered => "numbered",
        .todo => "todo",
        .quote => "quote",
        .callout => "callout",
        .code => "code",
        .divider => "divider",
    };
}

pub fn kindFromStr(s: []const u8) BlockKind {
    inline for (all_kinds) |k| {
        if (std.mem.eql(u8, s, kindAsStr(k))) return k;
    }
    return .paragraph;
}

pub const TodoStatus = enum(u8) { todo = 0, doing = 1, done = 2 };

pub fn statusLabel(s: TodoStatus) []const u8 {
    return switch (s) {
        .todo => "To do",
        .doing => "In progress",
        .done => "Done",
    };
}

pub const Block = struct {
    id: u64,
    kind: BlockKind = .paragraph,
    status: u8 = 0,
    text: []u8,

    pub fn todoStatus(self: *const Block) TodoStatus {
        return @fromBackingInt(@intCast(@min(self.status, 2)));
    }

    pub fn setTodoStatus(self: *Block, s: TodoStatus) void {
        self.status = @backingInt(s);
    }
};

pub const Page = struct {
    id: u64,
    title: []u8,
    icon: Icon = .file,
    cover: u8 = 0,
    favorite: bool = false,
    trashed: bool = false,
    created_at: i64 = 0,
    updated_at: i64 = 0,
    blocks: std.ArrayList(Block) = .empty,
};

pub const BlockRef = struct {
    page_index: usize,
    block_index: usize,
};

pub const TaskCounts = struct {
    todo: usize = 0,
    doing: usize = 0,
    done: usize = 0,
    total: usize = 0,
};

pub fn now() i64 {
    return @intCast(sys.time(null));
}

pub const Workspace = struct {
    gpa: Allocator,
    pages: std.ArrayList(Page) = .empty,
    next_page_id: u64 = 1,
    next_block_id: u64 = 1,

    pub fn init(gpa: Allocator) Workspace {
        return .{ .gpa = gpa };
    }

    pub fn deinit(self: *Workspace) void {
        for (self.pages.items) |*p| freePage(self.gpa, p);
        self.pages.deinit(self.gpa);
    }

    fn freePage(gpa: Allocator, page: *Page) void {
        gpa.free(page.title);
        for (page.blocks.items) |b| gpa.free(b.text);
        page.blocks.deinit(gpa);
    }

    pub fn findPage(self: *Workspace, id: u64) ?*Page {
        for (self.pages.items) |*p| {
            if (p.id == id) return p;
        }
        return null;
    }

    pub fn pageIndex(self: *const Workspace, id: u64) ?usize {
        for (self.pages.items, 0..) |p, i| {
            if (p.id == id) return i;
        }
        return null;
    }

    pub fn findBlock(self: *Workspace, block_id: u64) ?BlockRef {
        for (self.pages.items, 0..) |p, pi| {
            for (p.blocks.items, 0..) |b, bi| {
                if (b.id == block_id) return .{ .page_index = pi, .block_index = bi };
            }
        }
        return null;
    }

    pub fn addPageRaw(self: *Workspace, id: u64, title: []const u8) !*Page {
        const t = try self.gpa.dupe(u8, title);
        errdefer self.gpa.free(t);
        try self.pages.append(self.gpa, .{ .id = id, .title = t });
        if (id >= self.next_page_id) self.next_page_id = id + 1;
        return &self.pages.items[self.pages.items.len - 1];
    }

    pub fn createPage(self: *Workspace, title: []const u8, icon: Icon, cover: u8, now_ts: i64) !*Page {
        const id = self.next_page_id;
        const page = try self.addPageRaw(id, title);
        page.icon = icon;
        page.cover = if (cover < cover_count) cover else no_cover;
        page.created_at = now_ts;
        page.updated_at = now_ts;
        self.next_page_id = id + 1;
        const block = try self.addBlock(page, 0, .paragraph, "");
        block.status = 0;
        return page;
    }

    pub fn addBlock(self: *Workspace, page: *Page, index: usize, kind: BlockKind, text: []const u8) !*Block {
        const t = try self.gpa.dupe(u8, text);
        errdefer self.gpa.free(t);
        const id = self.next_block_id;
        const at = @min(index, page.blocks.items.len);
        try page.blocks.insert(self.gpa, at, .{ .id = id, .kind = kind, .text = t, .status = 0 });
        self.next_block_id = id + 1;
        return &page.blocks.items[at];
    }

    pub fn addBlockWithId(self: *Workspace, page: *Page, id: u64, kind: BlockKind, status: u8, text: []const u8) !void {
        const t = try self.gpa.dupe(u8, text);
        errdefer self.gpa.free(t);
        try page.blocks.append(self.gpa, .{ .id = id, .kind = kind, .status = status, .text = t });
        if (id >= self.next_block_id) self.next_block_id = id + 1;
    }

    pub fn setBlockText(self: *Workspace, block: *Block, text: []const u8) !void {
        if (std.mem.eql(u8, block.text, text)) return;
        const t = try self.gpa.dupe(u8, text);
        self.gpa.free(block.text);
        block.text = t;
    }

    pub fn setPageTitle(self: *Workspace, page: *Page, title: []const u8) !void {
        if (std.mem.eql(u8, page.title, title)) return;
        const t = try self.gpa.dupe(u8, title);
        self.gpa.free(page.title);
        page.title = t;
    }

    pub fn removeBlock(self: *Workspace, page: *Page, index: usize) void {
        if (index >= page.blocks.items.len) return;
        const removed = page.blocks.orderedRemove(index);
        self.gpa.free(removed.text);
    }

    pub fn moveBlock(self: *Workspace, page: *Page, from: usize, to: usize) void {
        const n = page.blocks.items.len;
        if (from >= n or to >= n or from == to) return;
        const b = page.blocks.orderedRemove(from);
        page.blocks.insert(self.gpa, to, b) catch {
            // Out of memory: put it back where it was.
            page.blocks.insert(self.gpa, from, b) catch {};
        };
    }

    pub fn duplicateBlock(self: *Workspace, page: *Page, index: usize) !void {
        if (index >= page.blocks.items.len) return;
        const src = page.blocks.items[index];
        const text_copy = try self.gpa.dupe(u8, src.text);
        errdefer self.gpa.free(text_copy);
        const id = self.next_block_id;
        self.next_block_id = id + 1;
        try page.blocks.insert(self.gpa, index + 1, .{
            .id = id,
            .kind = src.kind,
            .status = src.status,
            .text = text_copy,
        });
    }

    /// Make sure the page always has at least one block and never ends in a divider.
    pub fn ensureContent(self: *Workspace, page: *Page) void {
        if (page.blocks.items.len == 0) {
            page.blocks.append(self.gpa, .{ .id = self.next_block_id, .kind = .paragraph, .text = self.gpa.dupe(u8, "") catch return, .status = 0 }) catch return;
            self.next_block_id += 1;
            return;
        }
        const last = page.blocks.items[page.blocks.items.len - 1];
        if (last.kind == .divider) {
            _ = self.addBlock(page, page.blocks.items.len, .paragraph, "") catch {};
        }
    }

    pub fn duplicatePage(self: *Workspace, page_id: u64, now_ts: i64) !?u64 {
        const src_idx = self.pageIndex(page_id) orelse return null;
        const src = &self.pages.items[src_idx];
        const new_title = try std.fmt.allocPrint(self.gpa, "{s} (copy)", .{if (src.title.len == 0) "Untitled" else src.title});
        defer self.gpa.free(new_title);
        const id = self.next_page_id;
        const title_copy = try self.gpa.dupe(u8, new_title);
        errdefer self.gpa.free(title_copy);
        try self.pages.insert(self.gpa, src_idx + 1, .{
            .id = id,
            .title = title_copy,
            .icon = src.icon,
            .cover = src.cover,
            .favorite = false,
            .trashed = false,
            .created_at = now_ts,
            .updated_at = now_ts,
        });
        self.next_page_id = id + 1;
        const new_page = &self.pages.items[src_idx + 1];
        for (src.blocks.items) |b| {
            const text_copy = self.gpa.dupe(u8, b.text) catch continue;
            const bid = self.next_block_id;
            self.next_block_id += 1;
            new_page.blocks.append(self.gpa, .{ .id = bid, .kind = b.kind, .status = b.status, .text = text_copy }) catch {
                self.gpa.free(text_copy);
            };
        }
        self.ensureContent(new_page);
        return id;
    }

    pub fn trashPage(self: *Workspace, page_id: u64, now_ts: i64) void {
        if (self.findPage(page_id)) |p| {
            p.trashed = true;
            p.favorite = false;
            p.updated_at = now_ts;
        }
    }

    pub fn restorePage(self: *Workspace, page_id: u64, now_ts: i64) void {
        if (self.findPage(page_id)) |p| {
            p.trashed = false;
            p.updated_at = now_ts;
        }
    }

    pub fn deletePageForever(self: *Workspace, page_id: u64) bool {
        const idx = self.pageIndex(page_id) orelse return false;
        var removed = self.pages.orderedRemove(idx);
        freePage(self.gpa, &removed);
        return true;
    }

    pub fn emptyTrash(self: *Workspace) usize {
        var removed: usize = 0;
        var i: usize = 0;
        while (i < self.pages.items.len) {
            if (self.pages.items[i].trashed) {
                var p = self.pages.orderedRemove(i);
                freePage(self.gpa, &p);
                removed += 1;
            } else {
                i += 1;
            }
        }
        return removed;
    }

    pub fn countTrashed(self: *const Workspace) usize {
        var n: usize = 0;
        for (self.pages.items) |p| {
            if (p.trashed) n += 1;
        }
        return n;
    }

    pub fn taskCounts(self: *const Workspace) TaskCounts {
        var counts: TaskCounts = .{};
        for (self.pages.items) |p| {
            if (p.trashed) continue;
            for (p.blocks.items) |b| {
                if (b.kind != .todo) continue;
                counts.total += 1;
                switch (b.todoStatus()) {
                    .todo => counts.todo += 1,
                    .doing => counts.doing += 1,
                    .done => counts.done += 1,
                }
            }
        }
        return counts;
    }

    /// Find or create the page used for tasks added directly from the board.
    pub fn ensureTasksPage(self: *Workspace, now_ts: i64) !*Page {
        for (self.pages.items) |*p| {
            if (!p.trashed and std.mem.eql(u8, p.title, "Tasks")) return p;
        }
        return self.createPage("Tasks", .check, 4, now_ts);
    }

    pub fn wordCount(page: *const Page) usize {
        var words: usize = 0;
        for (page.blocks.items) |b| {
            var in_word = false;
            for (b.text) |ch| {
                const ws = ch == ' ' or ch == '\n' or ch == '\t' or ch == '\r';
                if (ws) {
                    in_word = false;
                } else if (!in_word) {
                    in_word = true;
                    words += 1;
                }
            }
        }
        return words;
    }

    pub fn editableBlockCount(page: *const Page) usize {
        var n: usize = 0;
        for (page.blocks.items) |b| {
            if (b.kind != .divider) n += 1;
        }
        return n;
    }

    pub fn snippet(page: *const Page, buf: []u8) []const u8 {
        for (page.blocks.items) |b| {
            const trimmed = std.mem.trim(u8, b.text, " \t\r\n");
            if (trimmed.len == 0) continue;
            var out: usize = 0;
            for (trimmed) |ch| {
                if (out + 1 >= buf.len) break;
                const c: u8 = if (ch == '\n' or ch == '\r' or ch == '\t') ' ' else ch;
                buf[out] = c;
                out += 1;
            }
            return std.mem.trimEnd(u8, buf[0..out], " ");
        }
        return "";
    }

    pub fn toMarkdown(self: *const Workspace, page: *const Page, gpa: Allocator) ![]u8 {
        _ = self;
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(gpa);

        try appendFmt(&out, gpa, "# {s}\n\n", .{if (page.title.len == 0) "Untitled" else page.title});

        var number_run: usize = 0;
        for (page.blocks.items) |b| {
            if (b.kind == .numbered) {
                number_run += 1;
            } else {
                number_run = 0;
            }
            switch (b.kind) {
                .paragraph => {
                    if (b.text.len == 0) continue;
                    try out.appendSlice(gpa, b.text);
                    try out.appendSlice(gpa, "\n\n");
                },
                .h1 => try appendFmt(&out, gpa, "# {s}\n\n", .{b.text}),
                .h2 => try appendFmt(&out, gpa, "## {s}\n\n", .{b.text}),
                .h3 => try appendFmt(&out, gpa, "### {s}\n\n", .{b.text}),
                .bullet => try appendFmt(&out, gpa, "- {s}\n", .{b.text}),
                .numbered => try appendFmt(&out, gpa, "{d}. {s}\n", .{ number_run, b.text }),
                .todo => {
                    switch (b.todoStatus()) {
                        .done => try appendFmt(&out, gpa, "- [x] {s}\n", .{b.text}),
                        .todo => try appendFmt(&out, gpa, "- [ ] {s}\n", .{b.text}),
                        .doing => try appendFmt(&out, gpa, "- [ ] {s} (in progress)\n", .{b.text}),
                    }
                },
                .quote => {
                    try out.appendSlice(gpa, "> ");
                    try appendMultilinePrefix(&out, gpa, b.text, "> ");
                    try out.appendSlice(gpa, "\n\n");
                },
                .callout => {
                    try out.appendSlice(gpa, "> [!NOTE]\n> ");
                    try appendMultilinePrefix(&out, gpa, b.text, "> ");
                    try out.appendSlice(gpa, "\n\n");
                },
                .code => {
                    try out.appendSlice(gpa, "```\n");
                    try out.appendSlice(gpa, b.text);
                    try out.appendSlice(gpa, "\n```\n\n");
                },
                .divider => try out.appendSlice(gpa, "---\n\n"),
            }
        }
        return out.toOwnedSlice(gpa);
    }
};

fn appendMultilinePrefix(out: *std.ArrayList(u8), gpa: Allocator, text: []const u8, prefix: []const u8) !void {
    for (text) |ch| {
        try out.append(gpa, ch);
        if (ch == '\n') try out.appendSlice(gpa, prefix);
    }
}

fn appendFmt(out: *std.ArrayList(u8), gpa: Allocator, comptime fmt: []const u8, args: anytype) !void {
    const s = try std.fmt.allocPrint(gpa, fmt, args);
    defer gpa.free(s);
    try out.appendSlice(gpa, s);
}

// ---------------------------------------------------------------------------
// Markdown input shortcuts
// ---------------------------------------------------------------------------

pub const Shortcut = struct {
    kind: BlockKind,
    strip: usize,
};

/// Detect Notion-style Markdown prefixes at the start of a block.
pub fn detectShortcut(text: []const u8) ?Shortcut {
    if (std.mem.startsWith(u8, text, "### ")) return .{ .kind = .h3, .strip = 4 };
    if (std.mem.startsWith(u8, text, "## ")) return .{ .kind = .h2, .strip = 3 };
    if (std.mem.startsWith(u8, text, "# ")) return .{ .kind = .h1, .strip = 2 };
    if (std.mem.startsWith(u8, text, "- ") or std.mem.startsWith(u8, text, "* ")) return .{ .kind = .bullet, .strip = 2 };
    if (std.mem.startsWith(u8, text, "1. ")) return .{ .kind = .numbered, .strip = 3 };
    if (std.mem.startsWith(u8, text, "[] ")) return .{ .kind = .todo, .strip = 3 };
    if (std.mem.startsWith(u8, text, "[ ] ")) return .{ .kind = .todo, .strip = 4 };
    if (std.mem.startsWith(u8, text, "> ")) return .{ .kind = .quote, .strip = 2 };
    if (std.mem.startsWith(u8, text, "!! ")) return .{ .kind = .callout, .strip = 3 };
    if (std.mem.eql(u8, text, "```")) return .{ .kind = .code, .strip = 3 };
    if (std.mem.eql(u8, text, "---")) return .{ .kind = .divider, .strip = 3 };
    return null;
}

// ---------------------------------------------------------------------------
// Search
// ---------------------------------------------------------------------------

fn lowerAscii(ch: u8) u8 {
    return if (ch >= 'A' and ch <= 'Z') ch + 32 else ch;
}

/// Case-insensitive subsequence match with a small relevance score.
/// Returns null when `needle` does not match `haystack`.
pub fn fuzzyScore(needle: []const u8, haystack: []const u8) ?i32 {
    if (needle.len == 0) return 0;
    var ni: usize = 0;
    var score: i32 = 0;
    var prev_match: ?usize = null;
    var hi: usize = 0;
    while (hi < haystack.len and ni < needle.len) : (hi += 1) {
        if (lowerAscii(haystack[hi]) != lowerAscii(needle[ni])) continue;
        var add: i32 = 1;
        if (hi == 0 or haystack[hi - 1] == ' ' or haystack[hi - 1] == '-' or haystack[hi - 1] == '_') add += 3;
        if (prev_match) |pm| {
            if (pm + 1 == hi) add += 2;
        }
        score += add;
        prev_match = hi;
        ni += 1;
    }
    if (ni != needle.len) return null;
    // Bonus for contiguous / prefix matches.
    if (haystack.len >= needle.len) {
        var i: usize = 0;
        var prefix = true;
        while (i < needle.len) : (i += 1) {
            if (lowerAscii(haystack[i]) != lowerAscii(needle[i])) {
                prefix = false;
                break;
            }
        }
        if (prefix) score += 20;
    }
    return score;
}

// ---------------------------------------------------------------------------
// Text helpers
// ---------------------------------------------------------------------------

pub const SlashFilter = struct {
    query: []const u8,
    is_slash: bool,
};

/// If the block text is an active slash query ("/" followed by a word), return
/// the query after the slash.
pub fn slashQuery(text: []const u8) ?[]const u8 {
    if (text.len == 0 or text[0] != '/') return null;
    const rest = text[1..];
    for (rest) |ch| {
        if (ch == ' ' or ch == '\n' or ch == '\t') return null;
    }
    return rest;
}

/// Human friendly relative timestamp, e.g. "just now", "5m ago", "3h ago".
pub fn formatRelativeTime(now_ts: i64, then_ts: i64, buf: []u8) []const u8 {
    var diff = now_ts - then_ts;
    if (diff < 0) diff = 0;
    if (diff < 60) return std.fmt.bufPrint(buf, "just now", .{}) catch "just now";
    if (diff < 3600) return std.fmt.bufPrint(buf, "{d}m ago", .{@divTrunc(diff, 60)}) catch "recently";
    if (diff < 86400) return std.fmt.bufPrint(buf, "{d}h ago", .{@divTrunc(diff, 3600)}) catch "recently";
    if (diff < 86400 * 30) return std.fmt.bufPrint(buf, "{d}d ago", .{@divTrunc(diff, 86400)}) catch "recently";
    if (diff < 86400 * 365) return std.fmt.bufPrint(buf, "{d}mo ago", .{@divTrunc(diff, 86400 * 30)}) catch "recently";
    return std.fmt.bufPrint(buf, "{d}y ago", .{@divTrunc(diff, 86400 * 365)}) catch "recently";
}

/// Title of today's journal page, e.g. "Journal — Dec 26, 2026".
pub fn journalTitle(now_ts: i64, buf: []u8) []const u8 {
    var date_buf: [64]u8 = undefined;
    var t: sys.time_t = @intCast(now_ts);
    var date_str: []const u8 = "Today";
    if (sys.localtime(&t)) |tm| {
        const n = sys.strftime(&date_buf, date_buf.len, "%b %d, %Y", tm);
        if (n > 0) date_str = date_buf[0..n];
    }
    return std.fmt.bufPrint(buf, "Journal \u{2014} {s}", .{date_str}) catch "Journal";
}

/// Slug used for exported Markdown filenames.
pub fn slugify(title: []const u8, buf: []u8) []const u8 {
    var out: usize = 0;
    var last_dash = true;
    for (title) |raw| {
        const ch = lowerAscii(raw);
        const valid = (ch >= 'a' and ch <= 'z') or (ch >= '0' and ch <= '9');
        if (valid) {
            if (out + 1 >= buf.len) break;
            buf[out] = ch;
            out += 1;
            last_dash = false;
        } else if (!last_dash) {
            if (out + 1 >= buf.len) break;
            buf[out] = '-';
            out += 1;
            last_dash = true;
        }
    }
    while (out > 0 and buf[out - 1] == '-') out -= 1;
    if (out == 0) {
        const fallback = "untitled";
        @memcpy(buf[0..fallback.len], fallback);
        return buf[0..fallback.len];
    }
    return buf[0..out];
}

/// Count the number of leading UTF-8 bytes that fit in `max_bytes` without
/// splitting a codepoint.
pub fn clampUtf8(s: []const u8, max_bytes: usize) []const u8 {
    if (s.len <= max_bytes) return s;
    var end = max_bytes;
    while (end > 0 and (s[end] & 0xC0) == 0x80) end -= 1;
    return s[0..end];
}

/// Ellipsize a single-line string to approximately `max_bytes` bytes.
pub fn ellipsize(s: []const u8, max_bytes: usize, buf: []u8) []const u8 {
    if (s.len <= max_bytes or max_bytes == 0 or buf.len == 0) return s;
    const limit = @min(max_bytes, buf.len - 1);
    const cut = clampUtf8(s, limit);
    @memcpy(buf[0..cut.len], cut);
    return buf[0..cut.len];
}
