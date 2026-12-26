//! Vinote's entire user interface: workspace shell, block editor, task board,
//! trash, command palette and overlays. Built on Dear ImGui's low-level API
//! (ImDrawList + InvisibleButton + InputText), with no generated UI code.
const std = @import("std");
const Allocator = std.mem.Allocator;
const bindings = @import("c.zig");
const gui = bindings.imgui;
const sdl = bindings.sdl;
const model = @import("model.zig");
const db = @import("db.zig");
const icons = @import("icons.zig");
const draw = @import("draw.zig");
const theme = @import("theme.zig");
const updater = @import("update.zig");
const build_options = @import("BuildOptions");

const Icon = icons.Icon;
const V2 = draw.V2;
const v2 = draw.v2;
const rgb = draw.rgb;
const rgba = draw.rgba;

pub const View = enum { document, board, trash };

const SlashItem = struct {
    kind: model.BlockKind,
    label: []const u8,
    hint: []const u8,
    icon: Icon,
    keys: []const u8,
};

const slash_items = [_]SlashItem{
    .{ .kind = .paragraph, .label = "Teks", .hint = "Paragraf biasa", .icon = .paragraph, .keys = "text paragraf paragraf biasa p paragraph" },
    .{ .kind = .h1, .label = "Judul 1", .hint = "Judul besar", .icon = .heading, .keys = "h1 heading judul besar title" },
    .{ .kind = .h2, .label = "Judul 2", .hint = "Judul sedang", .icon = .heading, .keys = "h2 heading judul sedang title" },
    .{ .kind = .h3, .label = "Judul 3", .hint = "Judul kecil", .icon = .heading, .keys = "h3 heading judul kecil title" },
    .{ .kind = .bullet, .label = "Daftar poin", .hint = "Daftar sederhana", .icon = .list_ul, .keys = "bullet list daftar poin ul" },
    .{ .kind = .numbered, .label = "Daftar angka", .hint = "Daftar bernomor", .icon = .list_ol, .keys = "numbered list daftar angka ol" },
    .{ .kind = .todo, .label = "To-do", .hint = "Tugas yang bisa dicentang", .icon = .square_check, .keys = "todo task tugas checklist centang" },
    .{ .kind = .quote, .label = "Kutipan", .hint = "Sorot kutipan", .icon = .quote, .keys = "quote kutipan blockquote" },
    .{ .kind = .callout, .label = "Catatan", .hint = "Blok sorotan", .icon = .circle_info, .keys = "callout note catatan info sorotan" },
    .{ .kind = .code, .label = "Kode", .hint = "Cuplikan monospace", .icon = .code, .keys = "code kode snippet monospace" },
    .{ .kind = .divider, .label = "Pemisah", .hint = "Garis horizontal", .icon = .minus, .keys = "divider pemisah garis horizontal hr" },
};

const PaletteAction = enum {
    new_page,
    new_journal,
    open_board,
    open_trash,
    open_document,
    toggle_theme,
    export_markdown,
    check_updates,
    shortcuts,
};

const PaletteItem = struct {
    title: [128]u8 = undefined,
    title_len: usize = 0,
    icon: Icon = .file,
    action: PaletteAction = .open_document,
    page_id: u64 = 0,

    fn name(self: *const PaletteItem) []const u8 {
        return self.title[0..self.title_len];
    }
};

const shortcut_rows = [_]struct { keys: []const u8, desc: []const u8 }{
    .{ .keys = "Ctrl + K", .desc = "Buka palet perintah / cari halaman" },
    .{ .keys = "Ctrl + N", .desc = "Buat halaman baru" },
    .{ .keys = "Ctrl + J", .desc = "Buat jurnal hari ini" },
    .{ .keys = "Ctrl + B", .desc = "Tampilkan / sembunyikan sidebar" },
    .{ .keys = "Ctrl + E", .desc = "Ekspor halaman ke Markdown" },
    .{ .keys = "Ctrl + U", .desc = "Unduh dan siapkan pembaruan" },
    .{ .keys = "Ctrl + S", .desc = "Simpan sekarang" },
    .{ .keys = "F1", .desc = "Tampilkan pintasan ini" },
    .{ .keys = "Enter", .desc = "Pisahkan / lanjutkan blok" },
    .{ .keys = "Shift + Enter", .desc = "Baris baru di dalam blok" },
    .{ .keys = "Backspace", .desc = "Ubah gaya blok, lalu gabungkan" },
    .{ .keys = "Alt + ↑ / ↓", .desc = "Pindahkan blok" },
    .{ .keys = "/", .desc = "Buka menu sisipkan blok" },
    .{ .keys = "#  ##  ###", .desc = "Judul 1 / 2 / 3" },
    .{ .keys = "-  1.  []", .desc = "Daftar poin, angka, to-do" },
    .{ .keys = ">  !!  ```", .desc = "Kutipan, catatan, kode" },
    .{ .keys = "Esc", .desc = "Keluar dari editor / menu" },
};

fn key(k: anytype) gui.ImGuiKey {
    return @intCast(k);
}

fn keyPressed(k: c_int) bool {
    return gui.igIsKeyPressed_Bool(key(k), false);
}

/// Consume a key for this frame so InputText below will not receive it.
fn eatKey(k: c_int) void {
    gui.igSetKeyOwner(key(k), 0, gui.ImGuiInputFlags_LockThisFrame);
}

fn controlPressed(k: gui.ImGuiKeyChord) bool {
    return gui.igShortcut_Nil(@as(gui.ImGuiKeyChord, @intCast(gui.ImGuiMod_Ctrl)) | k, gui.ImGuiInputFlags_None);
}

fn payloadU64(payload: [*c]const gui.ImGuiPayload) ?u64 {
    const data = payload.*.Data orelse return null;
    return @as(*const u64, @ptrCast(@alignCast(data))).*;
}

/// Format into `buf` with a trailing NUL so it can be passed to ImGui's C API.
fn labelZ(buf: []u8, comptime fmt: []const u8, args: anytype) [:0]const u8 {
    const s = std.fmt.bufPrint(buf, fmt, args) catch "##";
    buf[s.len] = 0;
    return buf[0..s.len :0];
}

pub const App = struct {
    gpa: Allocator,
    io: std.Io,
    environ: *std.process.Environ.Map,
    store: *db.Store,
    ws: model.Workspace,
    fonts: theme.Fonts,
    mode: theme.Mode = .dark,
    view: View = .document,
    sidebar_open: bool = true,
    active_page_id: u64 = 0,
    return_page_id: u64 = 0,
    scratch_a: [96]u8 = std.mem.zeroes([96]u8),
    scratch_b: [96]u8 = std.mem.zeroes([96]u8),
    scratch_c: [128]u8 = std.mem.zeroes([128]u8),
    slash_pos: V2 = v2(0, 0),

    title_buf: [512]u8 = std.mem.zeroes([512]u8),
    edit_buf: [16384]u8 = std.mem.zeroes([16384]u8),
    edit_len: usize = 0,
    editing_id: u64 = 0,
    edit_cursor: usize = 0,
    edit_sel_start: usize = 0,
    edit_sel_end: usize = 0,
    edit_focus_cursor: ?usize = null,
    edit_label: [32]u8 = std.mem.zeroes([32]u8),

    slash_active: bool = false,
    slash_query: [96]u8 = std.mem.zeroes([96]u8),
    slash_indices: [slash_items.len]usize = std.mem.zeroes([slash_items.len]usize),
    slash_count: usize = 0,
    slash_index: usize = 0,

    palette_open: bool = false,
    palette_buf: [128]u8 = std.mem.zeroes([128]u8),
    palette_index: usize = 0,
    palette_items: [128]PaletteItem = undefined,
    palette_count: usize = 0,

    shortcuts_open: bool = false,
    icon_picker_page: ?u64 = null,
    cover_picker_page: ?u64 = null,
    page_menu_id: ?u64 = null,
    confirm_delete_id: ?u64 = null,
    board_new_buf: [256]u8 = std.mem.zeroes([256]u8),
    drag_task_id: u64 = 0,

    toast_buf: [256]u8 = std.mem.zeroes([256]u8),
    toast_until: f64 = 0,
    dirty: bool = false,
    last_change: f64 = 0,
    last_save: f64 = 0,
    epoch_now: i64 = 0,

    pub fn init(gpa: Allocator, store: *db.Store, io: std.Io, fonts: theme.Fonts, environ: *std.process.Environ.Map) !App {
        var app = App{
            .gpa = gpa,
            .io = io,
            .environ = environ,
            .store = store,
            .ws = model.Workspace.init(gpa),
            .fonts = fonts,
        };
        try store.load(&app.ws);
        app.epoch_now = model.now();

        var theme_buf: [16]u8 = undefined;
        if (store.getSetting("theme", &theme_buf)) |v| {
            if (std.mem.eql(u8, v, "light")) app.mode = .light;
        }
        if (store.getSetting("sidebar", &theme_buf)) |v| {
            app.sidebar_open = !std.mem.eql(u8, v, "0");
        }

        for (app.ws.pages.items) |*p| {
            if (!p.trashed and std.mem.eql(u8, p.title, "Welcome to Vinote")) {
                app.active_page_id = p.id;
                break;
            }
        }
        if (app.active_page_id == 0) {
            for (app.ws.pages.items) |*p| {
                if (!p.trashed) {
                    app.active_page_id = p.id;
                    break;
                }
            }
        }
        app.return_page_id = app.active_page_id;
        app.loadTitle();
        return app;
    }

    pub fn deinit(self: *App) void {
        self.ws.deinit();
    }

    /// Persist any pending changes immediately. Called by the main loop on exit.
    pub fn flush(self: *App) void {
        if (self.dirty or self.editing_id != 0) {
            self.commitEdit();
            self.store.save(&self.ws) catch |err| std.log.err("autosave failed: {}", .{err});
            self.dirty = false;
        }
    }

    fn colors(self: *const App) theme.Colors {
        return theme.colors(self.mode);
    }

    fn markDirty(self: *App) void {
        self.dirty = true;
        self.last_change = gui.igGetTime();
    }

    fn toast(self: *App, msg: []const u8) void {
        const n = @min(msg.len, self.toast_buf.len - 1);
        @memcpy(self.toast_buf[0..n], msg[0..n]);
        self.toast_buf[n] = 0;
        self.toast_until = gui.igGetTime() + 2.8;
    }

    fn saveNow(self: *App, quiet: bool) void {
        self.commitEdit();
        if (self.store.save(&self.ws)) {
            self.dirty = false;
            self.last_save = gui.igGetTime();
            if (!quiet) self.toast("Tersimpan");
        } else |err| {
            std.log.err("save failed: {}", .{err});
            if (!quiet) self.toast("Gagal menyimpan database");
        }
    }

    fn setMode(self: *App, mode: theme.Mode) void {
        self.mode = mode;
        self.store.setSetting("theme", if (mode == .dark) "dark" else "light");
        self.toast(if (mode == .dark) "Tema gelap" else "Tema terang");
    }

    fn toggleSidebar(self: *App) void {
        self.sidebar_open = !self.sidebar_open;
        self.store.setSetting("sidebar", if (self.sidebar_open) "1" else "0");
    }

    fn activePage(self: *App) ?*model.Page {
        return self.ws.findPage(self.active_page_id);
    }

    fn loadTitle(self: *App) void {
        self.title_buf = std.mem.zeroes([512]u8);
        if (self.activePage()) |p| {
            const n = @min(p.title.len, self.title_buf.len - 1);
            @memcpy(self.title_buf[0..n], p.title[0..n]);
        }
    }

    fn syncTitle(self: *App) void {
        const p = self.activePage() orelse return;
        const len = std.mem.indexOfScalar(u8, &self.title_buf, 0) orelse self.title_buf.len;
        if (!std.mem.eql(u8, p.title, self.title_buf[0..len])) {
            self.ws.setPageTitle(p, self.title_buf[0..len]) catch {};
            p.updated_at = self.epoch_now;
            self.markDirty();
        }
    }

    fn updateLabel(self: *App, block_id: u64) void {
        self.edit_label = std.mem.zeroes([32]u8);
        const label = std.fmt.bufPrint(&self.edit_label, "##block_{d}", .{block_id}) catch "##block";
        self.edit_label[label.len] = 0;
    }

    fn inputId(self: *App) gui.ImGuiID {
        return gui.igGetID_Str(&self.edit_label);
    }

    fn commitEdit(self: *App) void {
        if (self.editing_id == 0) return;
        if (self.ws.findBlock(self.editing_id)) |ref| {
            const block = &self.ws.pages.items[ref.page_index].blocks.items[ref.block_index];
            const len = std.mem.indexOfScalar(u8, &self.edit_buf, 0) orelse self.edit_buf.len;
            self.ws.setBlockText(block, self.edit_buf[0..len]) catch {};
        }
        self.editing_id = 0;
    }

    fn setEditBuf(self: *App, text: []const u8, cursor: usize) void {
        const n = @min(text.len, self.edit_buf.len - 1);
        @memcpy(self.edit_buf[0..n], text[0..n]);
        self.edit_buf[n] = 0;
        self.edit_len = n;
        self.edit_cursor = @min(cursor, n);
        self.edit_focus_cursor = self.edit_cursor;
        const id = self.inputId();
        if (gui.igGetActiveID() == id) {
            if (gui.igGetInputTextState(id)) |st| {
                st.*.WantReloadUserBuf = true;
                st.*.ReloadSelectionStart = @intCast(self.edit_cursor);
                st.*.ReloadSelectionEnd = @intCast(self.edit_cursor);
            }
        }
        self.syncEditToBlock();
    }

    fn syncEditToBlock(self: *App) void {
        if (self.editing_id == 0) return;
        if (self.ws.findBlock(self.editing_id)) |ref| {
            const page = &self.ws.pages.items[ref.page_index];
            const block = &page.blocks.items[ref.block_index];
            self.ws.setBlockText(block, self.edit_buf[0..self.edit_len]) catch {};
            page.updated_at = self.epoch_now;
            self.markDirty();
        }
    }

    fn enterEdit(self: *App, block_id: u64, cursor: ?usize) void {
        if (self.editing_id != block_id) {
            self.commitEdit();
            const ref = self.ws.findBlock(block_id) orelse return;
            const block = self.ws.pages.items[ref.page_index].blocks.items[ref.block_index];
            self.editing_id = block_id;
            self.updateLabel(block_id);
            const n = @min(block.text.len, self.edit_buf.len - 1);
            @memcpy(self.edit_buf[0..n], block.text[0..n]);
            self.edit_buf[n] = 0;
            self.edit_len = n;
            self.edit_cursor = n;
        }
        const target = cursor orelse self.edit_len;
        self.edit_cursor = @min(target, self.edit_len);
        self.edit_focus_cursor = self.edit_cursor;
        self.slash_active = false;
        self.markDirty();
    }

    fn openPage(self: *App, page_id: u64) void {
        if (self.editing_id != 0) self.commitEdit();
        if (self.view == .document) self.return_page_id = self.active_page_id;
        self.active_page_id = page_id;
        self.view = .document;
        self.loadTitle();
        if (self.activePage()) |p| {
            if (p.blocks.items.len > 0) {
                self.enterEdit(p.blocks.items[0].id, 0);
                gui.igClearActiveID();
            }
        }
        // Scroll document to top after switching pages.
        gui.igSetScrollY_Float(0.0);
    }

    fn createPage(self: *App, title: []const u8, icon: Icon, cover: u8) void {
        if (self.editing_id != 0) self.commitEdit();
        const t = self.epoch_now;
        const page = self.ws.createPage(title, icon, cover, t) catch return;
        self.active_page_id = page.id;
        self.return_page_id = page.id;
        self.view = .document;
        self.loadTitle();
        self.markDirty();
        self.toast("Halaman baru dibuat");
        if (page.blocks.items.len > 0) self.enterEdit(page.blocks.items[0].id, 0);
    }

    fn findFirstJournal(self: *App) void {
        var title_buf: [96]u8 = undefined;
        const title = model.journalTitle(self.epoch_now, &title_buf);
        for (self.ws.pages.items) |*p| {
            if (!p.trashed and std.mem.eql(u8, p.title, title)) {
                self.openPage(p.id);
                return;
            }
        }
        self.createPage(title, .calendar_days, 3);
    }

    fn exportMarkdown(self: *App) void {
        const page = self.activePage() orelse return;
        const text = self.ws.toMarkdown(page, self.gpa) catch return;
        defer self.gpa.free(text);
        var slug_buf: [96]u8 = undefined;
        const slug = model.slugify(page.title, &slug_buf);
        const base = std.fs.path.dirname(self.store.path) orelse ".";
        const dir = std.fmt.allocPrint(self.gpa, "{s}/exports", .{base}) catch return;
        defer self.gpa.free(dir);
        std.Io.Dir.cwd().createDirPath(self.io, dir) catch {};
        const path = std.fmt.allocPrint(self.gpa, "{s}/{s}.md", .{ dir, slug }) catch return;
        defer self.gpa.free(path);
        std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = path, .data = text }) catch |err| {
            std.log.err("export failed: {}", .{err});
            self.toast("Gagal mengekspor Markdown");
            return;
        };
        const msg = std.fmt.bufPrint(&self.scratch_c, "Diekspor ke exports/{s}.md", .{slug}) catch "Diekspor ke Markdown";
        self.toast(msg);
    }

    fn stageUpdate(self: *App) void {
        const data_dir = std.fs.path.dirname(self.store.path) orelse {
            self.toast("Lokasi data tidak mendukung updater");
            return;
        };
        const result = updater.stageLatest(self.gpa, self.io, self.environ, data_dir, build_options.version) catch |err| {
            std.log.err("update check/download failed: {}", .{err});
            self.toast("Gagal memperbarui; periksa log aplikasi");
            return;
        };
        switch (result) {
            .up_to_date => |version| {
                defer self.gpa.free(version);
                const msg = std.fmt.bufPrint(&self.scratch_c, "Vinote {s} sudah versi terbaru", .{version}) catch "Vinote sudah versi terbaru";
                self.toast(msg);
            },
            .staged => |update| {
                defer self.gpa.free(update.version);
                defer self.gpa.free(update.executable_path);
                std.log.info("staged Vinote update {s} at {s}", .{ update.version, update.executable_path });
                const msg = std.fmt.bufPrint(&self.scratch_c, "Pembaruan {s} siap; buka ulang Vinote", .{update.version}) catch "Pembaruan siap; buka ulang Vinote";
                self.toast(msg);
            },
        }
    }

    // -----------------------------------------------------------------------
    // Main entry point
    // -----------------------------------------------------------------------

    pub fn render(self: *App) void {
        const t = gui.igGetTime();
        self.epoch_now = model.now();
        theme.applyStyle(self.mode);

        if (self.dirty and !self.palette_open and t - self.last_change > 0.9) {
            self.saveNow(true);
        }

        self.handleGlobalShortcuts();

        const vp = gui.igGetMainViewport();
        const c = self.colors();

        gui.igSetNextWindowPos(vp.*.WorkPos, gui.ImGuiCond_Always, v2(0, 0));
        gui.igSetNextWindowSize(vp.*.WorkSize, gui.ImGuiCond_Always);
        const root_flags = gui.ImGuiWindowFlags_NoDecoration | gui.ImGuiWindowFlags_NoMove |
            gui.ImGuiWindowFlags_NoSavedSettings | gui.ImGuiWindowFlags_NoBringToFrontOnFocus |
            gui.ImGuiWindowFlags_NoNavFocus | gui.ImGuiWindowFlags_NoBackground;
        _ = gui.igBegin("##vinote_root", null, root_flags);
        defer gui.igEnd();

        const cv = draw.Canvas{ .dl = gui.igGetWindowDrawList() };
        const work = vp.*.WorkSize;
        const origin = vp.*.WorkPos;
        const sidebar_w: f32 = if (self.sidebar_open) 264.0 else 0.0;
        const topbar_h: f32 = 52.0;

        cv.rect(origin, v2(origin.x + work.x, origin.y + work.y), c.bg, 0);
        if (self.sidebar_open) {
            cv.rect(origin, v2(origin.x + sidebar_w, origin.y + work.y), c.sidebar, 0);
            cv.line(v2(origin.x + sidebar_w, origin.y), v2(origin.x + sidebar_w, origin.y + work.y), c.border, 1.0);
        }
        cv.rect(v2(origin.x + sidebar_w, origin.y), v2(origin.x + work.x, origin.y + topbar_h), c.bg, 0);
        cv.line(v2(origin.x + sidebar_w, origin.y + topbar_h), v2(origin.x + work.x, origin.y + topbar_h), c.border_soft, 1.0);

        if (self.sidebar_open) {
            _ = gui.igBeginChild_Str("##sidebar", v2(sidebar_w, work.y), gui.ImGuiChildFlags_None, gui.ImGuiWindowFlags_NoScrollbar);
            self.renderSidebar(v2(origin.x, origin.y), sidebar_w, work.y);
            gui.igEndChild();
            gui.igSameLine(0, 0);
        }
        const main_w = work.x - sidebar_w;
        _ = gui.igBeginChild_Str("##main", v2(main_w, work.y), gui.ImGuiChildFlags_None, gui.ImGuiWindowFlags_NoScrollbar);
        self.renderTopbar(v2(origin.x + sidebar_w, origin.y), main_w);
        _ = gui.igBeginChild_Str("##content", v2(main_w, work.y - topbar_h), gui.ImGuiChildFlags_None, 0);
        const content_pos = gui.igGetCursorScreenPos();
        switch (self.view) {
            .document => self.renderDocument(content_pos, v2(main_w, work.y - topbar_h)),
            .board => self.renderBoard(content_pos, v2(main_w, work.y - topbar_h)),
            .trash => self.renderTrash(content_pos, v2(main_w, work.y - topbar_h)),
        }
        gui.igEndChild();
        gui.igEndChild();

        self.renderOverlays(vp);
        self.renderToast(vp);
    }

    fn handleGlobalShortcuts(self: *App) void {
        if (controlPressed(@intCast(key(gui.ImGuiKey_K)))) {
            self.palette_open = true;
            self.palette_buf = std.mem.zeroes([128]u8);
            self.palette_index = 0;
            self.editing_id = self.editing_id; // keep current edit; commit when choosing
        }
        if (controlPressed(@intCast(key(gui.ImGuiKey_N)))) {
            self.createPage("", .file, model.no_cover);
        }
        if (controlPressed(@intCast(key(gui.ImGuiKey_J)))) {
            self.findFirstJournal();
        }
        if (controlPressed(@intCast(key(gui.ImGuiKey_B)))) {
            self.toggleSidebar();
        }
        if (controlPressed(@intCast(key(gui.ImGuiKey_S)))) {
            self.saveNow(false);
        }
        if (controlPressed(@intCast(key(gui.ImGuiKey_E)))) {
            self.exportMarkdown();
        }
        if (controlPressed(@intCast(key(gui.ImGuiKey_U)))) {
            self.stageUpdate();
        }
        if (keyPressed(gui.ImGuiKey_F1)) {
            eatKey(gui.ImGuiKey_F1);
            self.shortcuts_open = !self.shortcuts_open;
        }
        if (keyPressed(gui.ImGuiKey_Escape)) {
            if (self.shortcuts_open) {
                eatKey(gui.ImGuiKey_Escape);
                self.shortcuts_open = false;
            } else if (self.palette_open) {
                eatKey(gui.ImGuiKey_Escape);
                self.palette_open = false;
            } else if (self.icon_picker_page != null) {
                eatKey(gui.ImGuiKey_Escape);
                self.icon_picker_page = null;
                gui.igCloseCurrentPopup();
            } else if (self.cover_picker_page != null) {
                eatKey(gui.ImGuiKey_Escape);
                self.cover_picker_page = null;
                gui.igCloseCurrentPopup();
            }
        }
    }

    // -----------------------------------------------------------------------
    // Sidebar
    // -----------------------------------------------------------------------

    fn renderSidebar(self: *App, origin: V2, width: f32, height: f32) void {
        const cv = draw.Canvas.fromWindow();
        const c = self.colors();
        const pad: f32 = 12.0;
        const item_w = width - pad * 2;
        const f = self.fonts;

        gui.igSetCursorScreenPos(v2(origin.x + pad, origin.y + 14));

        // Brand row
        const brand_p = gui.igGetCursorScreenPos();
        cv.rect(v2(brand_p.x, brand_p.y), v2(brand_p.x + 30, brand_p.y + 30), c.accent, 9);
        cv.iconCentered(f.semibold, 16, v2(brand_p.x + 15, brand_p.y + 15), c.on_accent, .layer_group);
        cv.text(f.bold, 17, v2(brand_p.x + 40, brand_p.y + 1), c.text, "Vinote");
        cv.text(f.regular, 10.5, v2(brand_p.x + 40, brand_p.y + 20), c.text_faint, "WORKSPACE LOKAL");
        gui.igDummy(v2(0, 38));

        // Primary actions
        if (self.sidebarButton("##new_page", .square_plus, "Halaman baru", false, null)) {
            self.createPage("", .file, model.no_cover);
        }
        if (self.sidebarButtonHint("##quick_search", .search, "Cari cepat", false, null, "Ctrl K")) {
            self.palette_open = true;
            self.palette_buf = std.mem.zeroes([128]u8);
            self.palette_index = 0;
        }
        gui.igDummy(v2(0, 14));

        // Favorites
        var has_favorites = false;
        for (self.ws.pages.items) |p| {
            if (!p.trashed and p.favorite) {
                has_favorites = true;
                break;
            }
        }
        if (has_favorites) {
            self.sidebarSection("FAVORIT");
            for (self.ws.pages.items) |*p| {
                if (p.trashed or !p.favorite) continue;
                if (self.sidebarButton("##fav", p.icon, p.title, self.view == .document and p.id == self.active_page_id, p.id)) {
                    self.openPage(p.id);
                }
            }
            gui.igDummy(v2(0, 10));
        }

        // Pages
        self.sidebarSection("HALAMAN");
        for (self.ws.pages.items) |*p| {
            if (p.trashed or p.favorite) continue;
            if (self.sidebarButton("##page", p.icon, p.title, self.view == .document and p.id == self.active_page_id, p.id)) {
                self.openPage(p.id);
            }
        }
        // Add page row
        if (self.sidebarButton("##add_page", .plus, "Tambah halaman", false, null)) {
            self.createPage("", .file, model.no_cover);
        }

        gui.igDummy(v2(0, 12));
        cv.line(gui.igGetCursorScreenPos(), v2(origin.x + width - 16, gui.igGetCursorScreenPos().y), c.border_soft, 1.0);
        gui.igDummy(v2(0, 10));

        const counts = self.ws.taskCounts();
        const tasks_label = labelZ(&self.scratch_a, "Papan Tugas    {d}", .{counts.todo + counts.doing});
        if (self.sidebarButton("##board", .board, tasks_label, self.view == .board, null)) {
            if (self.editing_id != 0) self.commitEdit();
            self.view = .board;
        }
        const trash_n = self.ws.countTrashed();
        const trash_label = labelZ(&self.scratch_b, "Sampah    {d}", .{trash_n});
        if (self.sidebarButton("##trash", .trash, trash_label, self.view == .trash, null)) {
            if (self.editing_id != 0) self.commitEdit();
            self.view = .trash;
        }

        // Bottom controls anchored to the bottom of the viewport.
        const bottom_y = origin.y + height - 48;
        const cur = gui.igGetCursorScreenPos();
        if (bottom_y > cur.y + 16) gui.igDummy(v2(0, bottom_y - cur.y));
        const row_p = gui.igGetCursorScreenPos();
        const half = (item_w - 8) * 0.5;
        if (self.ghostButton("##theme", row_p, v2(half, 34), if (self.mode == .dark) .sun else .moon, "Tema", false)) {
            self.setMode(if (self.mode == .dark) .light else .dark);
        }
        if (self.ghostButton("##keys", v2(row_p.x + half + 8, row_p.y), v2(half, 34), .keyboard, "Pintasan", false)) {
            self.shortcuts_open = true;
        }
    }

    fn sidebarSection(self: *App, label: []const u8) void {
        const c = self.colors();
        const cv = draw.Canvas.fromWindow();
        const p = gui.igGetCursorScreenPos();
        cv.text(self.fonts.semibold, 10.5, v2(p.x + 4, p.y + 3), c.text_faint, label);
        gui.igDummy(v2(0, 24));
    }

    fn sidebarButton(self: *App, id: [:0]const u8, icon: Icon, title: []const u8, selected: bool, page_id: ?u64) bool {
        return self.sidebarButtonHint(id, icon, title, selected, page_id, null);
    }

    fn sidebarButtonHint(self: *App, id: [:0]const u8, icon: Icon, title: []const u8, selected: bool, page_id: ?u64, hint: ?[]const u8) bool {
        const c = self.colors();
        const cv = draw.Canvas.fromWindow();
        const p = gui.igGetCursorScreenPos();
        const w = 240.0;
        const h = 34.0;
        gui.igSetCursorScreenPos(p);
        const clicked = gui.igInvisibleButton(id, v2(w, h), 0);
        const hovered = gui.igIsItemHovered(gui.ImGuiHoveredFlags_None);

        if (selected) {
            cv.rect(p, v2(p.x + w, p.y + h), c.panel_active, 8);
            cv.rect(v2(p.x + 3, p.y + 7), v2(p.x + 6, p.y + h - 7), c.accent, 2);
        } else if (hovered) {
            cv.rect(p, v2(p.x + w, p.y + h), c.panel_hover, 8);
        }
        const icon_col = if (selected) c.accent_text else c.text_muted;
        cv.iconAt(self.fonts.regular, 14, v2(p.x + 11, p.y + 10), icon_col, icon);
        const hint_space: f32 = if (hint != null) 48.0 else 0.0;
        const short = draw.elide(self.fonts.regular, 13.5, if (title.len == 0) "Tanpa judul" else title, w - 46 - hint_space, &self.scratch_c);
        cv.text(self.fonts.regular, 13.5, v2(p.x + 34, p.y + 9), if (selected) c.text else c.text_muted, short);
        if (hint) |hz| cv.text(self.fonts.regular, 10.5, v2(p.x + w - 48, p.y + 11), c.text_faint, hz);

        if (page_id != null and gui.igBeginPopupContextItem("##page_ctx", gui.ImGuiPopupFlags_MouseButtonRight)) {
            self.page_menu_id = page_id;
            self.renderPageMenu();
            gui.igEndPopup();
        }
        return clicked;
    }

    fn renderPageMenu(self: *App) void {
        const pid = self.page_menu_id orelse return;
        const fav = if (self.ws.findPage(pid)) |p| p.favorite else false;
        if (gui.igMenuItem_Bool(if (fav) "Hapus dari favorit" else "Tandai favorit", null, fav, true)) {
            if (self.ws.findPage(pid)) |p| p.favorite = !p.favorite;
            self.markDirty();
        }
        if (gui.igMenuItem_Bool("Duplikat halaman", null, false, true)) {
            const duplicate_id = self.ws.duplicatePage(pid, self.epoch_now) catch |err| {
                std.log.err("page duplication failed: {}", .{err});
                self.toast("Gagal menduplikasi halaman");
                return;
            };
            if (duplicate_id) |new_id| {
                self.openPage(new_id);
                self.toast("Halaman diduplikat");
            }
        }
        if (gui.igMenuItem_Bool("Ekspor Markdown", null, false, true)) {
            self.exportMarkdown();
        }
        gui.igSeparator();
        if (gui.igMenuItem_Bool("Pindah ke sampah", null, false, true)) {
            self.ws.trashPage(pid, self.epoch_now);
            self.markDirty();
            if (self.active_page_id == pid) {
                const next = self.firstLivePage();
                self.active_page_id = next orelse 0;
                self.loadTitle();
            }
            self.toast("Dipindah ke sampah");
        }
    }

    fn ghostButton(self: *App, id: [:0]const u8, pos: V2, size: V2, icon: Icon, title: []const u8, active: bool) bool {
        const c = self.colors();
        const cv = draw.Canvas.fromWindow();
        gui.igSetCursorScreenPos(pos);
        const clicked = gui.igInvisibleButton(id, size, 0);
        const hovered = gui.igIsItemHovered(gui.ImGuiHoveredFlags_None);
        if (active) {
            cv.rect(pos, v2(pos.x + size.x, pos.y + size.y), c.accent_soft, 8);
        } else if (hovered) {
            cv.rect(pos, v2(pos.x + size.x, pos.y + size.y), c.panel_hover, 8);
        }
        cv.iconAt(self.fonts.regular, 13, v2(pos.x + 10, pos.y + 10), c.text_muted, icon);
        cv.text(self.fonts.regular, 12.5, v2(pos.x + 30, pos.y + 9), c.text_muted, title);
        return clicked;
    }

    fn firstLivePage(self: *const App) ?u64 {
        for (self.ws.pages.items) |p| {
            if (!p.trashed) return p.id;
        }
        return null;
    }

    // -----------------------------------------------------------------------
    // Top bar
    // -----------------------------------------------------------------------

    fn renderTopbar(self: *App, origin: V2, width: f32) void {
        const c = self.colors();
        const cv = draw.Canvas.fromWindow();
        const f = self.fonts;

        var y: f32 = origin.y + 14;
        if (!self.sidebar_open) {
            if (self.ghostButton("##sidebar_toggle", v2(origin.x + 12, y), v2(34, 24), .bars, "", false)) {
                self.toggleSidebar();
            }
            y += 4;
        }
        const left_x = origin.x + (if (self.sidebar_open) @as(f32, 22.0) else @as(f32, 56.0));
        const crumb: []const u8 = switch (self.view) {
            .document => if (self.activePage()) |p| (if (p.title.len == 0) "Tanpa judul" else p.title) else "Vinote",
            .board => "Papan Tugas",
            .trash => "Sampah",
        };
        const crumb_short = draw.elide(f.medium, 14, crumb, width * 0.48, &self.scratch_a);
        cv.text(f.medium, 14, v2(left_x, y), c.text_muted, crumb_short);
        if (self.view == .document) {
            if (self.activePage()) |p| {
                if (p.favorite) {
                    cv.iconAt(f.regular, 12, v2(left_x + draw.measure(f.medium, 14, crumb_short, 0).x + 10, y + 2), c.warning, .star);
                }
            }
        }

        // Right-hand controls
        var rx = origin.x + width - 14;
        const btn_w: f32 = 34;
        rx -= btn_w;
        if (self.iconButton("##top_more", v2(rx, origin.y + 9), v2(btn_w, btn_w), .ellipsis, false)) {
            self.page_menu_id = if (self.view == .document) self.active_page_id else 0;
            if (self.page_menu_id != null) _ = gui.igOpenPopup_Str("##page_actions", 0);
        }
        rx -= btn_w + 6;
        if (self.iconButton("##top_keys", v2(rx, origin.y + 9), v2(btn_w, btn_w), .keyboard, false)) {
            self.shortcuts_open = true;
        }
        rx -= btn_w + 6;
        if (self.iconButton("##top_theme", v2(rx, origin.y + 9), v2(btn_w, btn_w), if (self.mode == .dark) .sun else .moon, false)) {
            self.setMode(if (self.mode == .dark) .light else .dark);
        }
        const search_w: f32 = 138;
        rx -= search_w + 10;
        if (self.ghostButton("##top_search", v2(rx, origin.y + 9), v2(search_w, btn_w), .search, "Cari   Ctrl K", false)) {
            self.palette_open = true;
            self.palette_buf = std.mem.zeroes([128]u8);
            self.palette_index = 0;
        }

        // Save status dot
        const status = if (self.dirty) "Menyimpan…" else "Tersimpan";
        const dot_col = if (self.dirty) c.warning else c.success;
        cv.circleFilled(v2(rx - 18, origin.y + 26), 3.5, dot_col);
        cv.text(f.regular, 11, v2(rx - 82, origin.y + 20), c.text_faint, status);

        if (gui.igBeginPopup("##page_actions", 0)) {
            self.renderPageMenu();
            gui.igEndPopup();
        }
    }

    fn iconButton(self: *App, id: [:0]const u8, pos: V2, size: V2, icon: Icon, active: bool) bool {
        const c = self.colors();
        const cv = draw.Canvas.fromWindow();
        gui.igSetCursorScreenPos(pos);
        const clicked = gui.igInvisibleButton(id, size, 0);
        const hovered = gui.igIsItemHovered(gui.ImGuiHoveredFlags_None);
        if (active) {
            cv.rect(pos, v2(pos.x + size.x, pos.y + size.y), c.accent_soft, 8);
        } else if (hovered) {
            cv.rect(pos, v2(pos.x + size.x, pos.y + size.y), c.panel_hover, 8);
        }
        cv.iconCentered(self.fonts.regular, 14, v2(pos.x + size.x * 0.5, pos.y + size.y * 0.5), if (active) c.accent_text else c.text_muted, icon);
        return clicked;
    }

    // -----------------------------------------------------------------------
    // Document view
    // -----------------------------------------------------------------------

    fn renderDocument(self: *App, pos: V2, size: V2) void {
        const c = self.colors();
        const cv = draw.Canvas.fromWindow();
        const f = self.fonts;
        const page = self.activePage() orelse {
            cv.text(f.medium, 20, v2(pos.x + 40, pos.y + 60), c.text_muted, "Belum ada halaman. Tekan Ctrl + N untuk memulai.");
            return;
        };

        const cover_h: f32 = 176.0;
        const col_w = @min(760.0, @max(320.0, size.x - 96.0));
        const col_x = pos.x + (size.x - col_w) * 0.5;

        // Cover banner
        gui.igSetCursorScreenPos(pos);
        if (page.cover != model.no_cover and page.cover < theme.covers.len) {
            const cov = theme.covers[page.cover];
            cv.gradientH(pos, v2(pos.x + size.x, pos.y + cover_h), rgb(cov.left), rgb(cov.right));
            cv.circleFilled(v2(pos.x + size.x * 0.80, pos.y + 24), 132, rgba(0xFFFFFF, 0.075));
            cv.circleFilled(v2(pos.x + size.x * 0.62, pos.y + 140), 86, rgba(0xFFFFFF, 0.05));
            cv.circle(v2(pos.x + size.x * 0.80, pos.y + 24), 152, rgba(0xFFFFFF, 0.10), 1.5);
            cv.circle(v2(pos.x + size.x * 0.62, pos.y + 140), 106, rgba(0xFFFFFF, 0.07), 1.2);
            gui.igSetCursorScreenPos(v2(pos.x + size.x - 124, pos.y + 14));
            if (gui.igInvisibleButton("##change_cover", v2(110, 28), 0)) {
                self.cover_picker_page = page.id;
                _ = gui.igOpenPopup_Str("##cover_picker", 0);
            }
            cv.rect(v2(pos.x + size.x - 124, pos.y + 14), v2(pos.x + size.x - 14, pos.y + 42), rgba(0x000000, 0.24), 8);
            cv.iconAt(f.regular, 12, v2(pos.x + size.x - 114, pos.y + 22), rgba(0xFFFFFF, 0.9), .sliders);
            cv.text(f.medium, 11.5, v2(pos.x + size.x - 94, pos.y + 21), rgba(0xFFFFFF, 0.9), "Sampul");
        } else {
            gui.igSetCursorScreenPos(v2(pos.x + size.x - 132, pos.y + 14));
            if (gui.igInvisibleButton("##add_cover", v2(118, 28), 0)) {
                self.cover_picker_page = page.id;
                _ = gui.igOpenPopup_Str("##cover_picker", 0);
            }
            cv.rect(v2(pos.x + size.x - 132, pos.y + 14), v2(pos.x + size.x - 14, pos.y + 42), c.panel_hover, 8);
            cv.iconAt(f.regular, 12, v2(pos.x + size.x - 122, pos.y + 22), c.text_muted, .sliders);
            cv.text(f.medium, 11.5, v2(pos.x + size.x - 102, pos.y + 21), c.text_muted, "Tambah sampul");
        }
        gui.igDummy(v2(0, cover_h));

        // Page icon tile
        const tile_pos = v2(col_x, pos.y + cover_h - 32);
        gui.igSetCursorScreenPos(tile_pos);
        const icon_click = gui.igInvisibleButton("##page_icon", v2(64, 64), 0);
        const icon_hover = gui.igIsItemHovered(gui.ImGuiHoveredFlags_None);
        cv.rect(v2(tile_pos.x, tile_pos.y + 3), v2(tile_pos.x + 64, tile_pos.y + 67), c.card_shadow, 16);
        cv.rect(tile_pos, v2(tile_pos.x + 64, tile_pos.y + 64), c.panel, 16);
        cv.outline(tile_pos, v2(tile_pos.x + 64, tile_pos.y + 64), if (icon_hover) c.accent else c.border, 16, 1.5);
        cv.iconAt(f.regular, 32, v2(tile_pos.x + 17, tile_pos.y + 15), if (icon_hover) c.accent_text else c.text, page.icon);
        if (icon_click) {
            self.icon_picker_page = page.id;
            _ = gui.igOpenPopup_Str("##icon_picker", 0);
        }

        // Title
        gui.igSetCursorScreenPos(v2(col_x, pos.y + cover_h + 46));
        gui.igPushFont(f.bold, 36);
        theme.pushStyleColor(gui.ImGuiCol_FrameBg, 0);
        theme.pushStyleColor(gui.ImGuiCol_Text, c.text);
        theme.pushStyleVarVec2(gui.ImGuiStyleVar_FramePadding, 0, 2);
        const title_enter = gui.igInputTextWithHint("##title", "Tanpa judul", &self.title_buf, self.title_buf.len, gui.ImGuiInputTextFlags_EnterReturnsTrue | gui.ImGuiInputTextFlags_NoHorizontalScroll, null, null);
        gui.igPopStyleVar(1);
        gui.igPopStyleColor(2);
        gui.igPopFont();
        self.syncTitle();

        // Meta row
        const meta_p = gui.igGetCursorScreenPos();
        var rel_buf: [48]u8 = undefined;
        const rel = model.formatRelativeTime(self.epoch_now, page.updated_at, &rel_buf);
        const words = model.Workspace.wordCount(page);
        const meta = std.fmt.bufPrint(&self.scratch_a, "Diedit {s}  ·  {d} kata", .{ rel, words }) catch "";
        cv.text(f.regular, 12.5, v2(meta_p.x, meta_p.y + 6), c.text_faint, meta);
        const star_p = v2(col_x + col_w - 28, meta_p.y + 4);
        if (self.iconButton("##favorite", star_p, v2(28, 28), if (page.favorite) .star else .star, page.favorite)) {
            page.favorite = !page.favorite;
            self.markDirty();
        }
        gui.igDummy(v2(0, 26));

        // Blocks
        var number_run: usize = 0;
        var i: usize = 0;
        while (i < page.blocks.items.len) : (i += 1) {
            const block = &page.blocks.items[i];
            if (block.kind == .numbered) {
                number_run += 1;
            } else {
                number_run = 0;
            }
            self.renderBlock(page, i, col_x, col_w, number_run);
        }

        // Clickable empty tail
        const tail_p = gui.igGetCursorScreenPos();
        gui.igSetCursorScreenPos(tail_p);
        if (gui.igInvisibleButton("##doc_tail", v2(col_w, 120), 0)) {
            const last = &page.blocks.items[page.blocks.items.len - 1];
            self.enterEdit(last.id, self.edit_len);
        }
        if (title_enter and page.blocks.items.len > 0) {
            self.enterEdit(page.blocks.items[0].id, 0);
        }
    }

    fn blockFont(self: *const App, kind: model.BlockKind) struct { font: [*c]gui.ImFont, size: f32 } {
        return switch (kind) {
            .h1 => .{ .font = self.fonts.bold, .size = 30 },
            .h2 => .{ .font = self.fonts.semibold, .size = 23 },
            .h3 => .{ .font = self.fonts.semibold, .size = 18.5 },
            .code => .{ .font = self.fonts.mono, .size = 13.5 },
            else => .{ .font = self.fonts.regular, .size = 15.5 },
        };
    }

    fn blockSpacing(self: *const App, kind: model.BlockKind) f32 {
        _ = self;
        return switch (kind) {
            .h1 => 20,
            .h2 => 14,
            .h3 => 10,
            .divider => 8,
            .code, .callout, .quote => 6,
            else => 2,
        };
    }

    fn renderBlock(self: *App, page: *model.Page, index: usize, col_x: f32, col_w: f32, number_run: usize) void {
        const c = self.colors();
        const cv = draw.Canvas.fromWindow();
        const f = self.fonts;
        const block = &page.blocks.items[index];
        const kind = block.kind;
        const spec = self.blockFont(kind);
        const indent: f32 = switch (kind) {
            .bullet, .numbered, .todo => 30,
            .quote, .callout => 22,
            else => 0,
        };
        const pad_y: f32 = switch (kind) {
            .h1 => 4,
            .h2, .h3 => 3,
            .callout, .code, .quote => 10,
            else => 3,
        };
        const text_w = col_w - indent - 20;
        const line_h = draw.naturalLineHeight(spec.font, spec.size);
        const cur = gui.igGetCursorScreenPos();
        const row_y = cur.y + self.blockSpacing(kind);
        const row_x = col_x;
        gui.igSetCursorScreenPos(v2(row_x, row_y));

        const label_buf = labelZ(&self.edit_label, "##blk_{d}", .{block.id});
        const editing = self.editing_id == block.id;

        if (editing) {
            self.renderActiveBlock(page, index, col_x, col_w, indent, pad_y, text_w, line_h, row_y, label_buf);
        } else {
            const measured = draw.measure(spec.font, spec.size, block.text, text_w);
            const min_h = switch (kind) {
                .divider => 26,
                .callout, .code => 48,
                else => line_h + pad_y * 2 + 4,
            };
            const h = @max(measured.y + pad_y * 2 + 4, min_h);
            const clicked = gui.igInvisibleButton(label_buf, v2(col_w, h), 0);
            const hovered = gui.igIsItemHovered(gui.ImGuiHoveredFlags_None);

            // Gutter actions on hover
            const gx = col_x - 44;
            if (hovered) {
                if (self.iconButton("##add_below", v2(gx, row_y + 2), v2(20, 20), .plus, false)) {
                    const nb = self.ws.addBlock(page, index + 1, .paragraph, "") catch null;
                    if (nb) |b| {
                        self.markDirty();
                        self.enterEdit(b.id, 0);
                    }
                }
                if (self.iconButton("##grip", v2(gx, row_y + 24), v2(20, 20), .grip, false)) {
                    self.drag_task_id = block.id;
                    if (gui.igBeginDragDropSource(gui.ImGuiDragDropFlags_None)) {
                        _ = gui.igSetDragDropPayload("VINOTE_BLOCK", &self.drag_task_id, @sizeOf(u64), gui.ImGuiCond_Always);
                        cv.text(f.regular, 12, v2(gui.igGetMousePos().x + 12, gui.igGetMousePos().y - 10), c.text, model.kindLabel(kind));
                        gui.igEndDragDropSource();
                    }
                }
            }

            if (hovered and kind != .divider) {
                cv.rect(v2(col_x - 8, row_y), v2(col_x + col_w + 8, row_y + h), c.hover_ghost, 8);
            }

            // Background for special blocks
            switch (kind) {
                .callout => {
                    cv.rect(v2(col_x, row_y + 2), v2(col_x + col_w, row_y + h - 2), c.accent_soft, 10);
                    cv.outline(v2(col_x, row_y + 2), v2(col_x + col_w, row_y + h - 2), rgba(c.accent, 0.25), 10, 1);
                },
                .code => {
                    cv.rect(v2(col_x, row_y + 2), v2(col_x + col_w, row_y + h - 2), c.code_bg, 10);
                    cv.outline(v2(col_x, row_y + 2), v2(col_x + col_w, row_y + h - 2), c.border_soft, 10, 1);
                },
                .quote => {
                    cv.rect(v2(col_x, row_y + 6), v2(col_x + 3, row_y + h - 6), c.accent, 2);
                },
                .divider => {
                    cv.line(v2(col_x, row_y + h * 0.5), v2(col_x + col_w, row_y + h * 0.5), c.border, 1.2);
                },
                else => {},
            }

            // Gutter decorations
            const tx = col_x + indent;
            const ty = row_y + pad_y + 2;
            switch (kind) {
                .bullet => {
                    cv.circleFilled(v2(col_x + 9, ty + line_h * 0.45), 3.4, c.accent_text);
                },
                .numbered => {
                    var nb: [24]u8 = undefined;
                    const ns = std.fmt.bufPrint(&nb, "{d}.", .{number_run}) catch "1.";
                    cv.text(f.medium, 14, v2(col_x + 2, ty + 1), c.text_muted, ns);
                },
                .todo => {
                    const checked = block.todoStatus() == .done;
                    const doing = block.todoStatus() == .doing;
                    cv.rect(v2(col_x + 1, ty + 2), v2(col_x + 20, ty + 21), if (checked) c.accent else c.panel, 5);
                    cv.outline(v2(col_x + 1, ty + 2), v2(col_x + 20, ty + 21), if (checked or doing) c.accent else c.border, 5, 1.5);
                    if (checked) {
                        cv.iconCentered(f.semibold, 11, v2(col_x + 10.5, ty + 11.5), c.on_accent, .check);
                    } else if (doing) {
                        cv.iconCentered(f.regular, 10, v2(col_x + 10.5, ty + 11.5), c.accent_text, .minus);
                    }
                    gui.igSetCursorScreenPos(v2(col_x, ty));
                    if (gui.igInvisibleButton("##check", v2(22, 22), 0)) {
                        block.setTodoStatus(if (checked) .todo else if (doing) .done else .doing);
                        self.markDirty();
                    }
                },
                .callout => {
                    cv.iconAt(f.regular, 15, v2(col_x + 12, ty + 3), c.accent_text, .circle_info);
                },
                .code => {
                    cv.text(f.semibold, 10, v2(col_x + 12, row_y + 5), c.text_faint, "KODE");
                },
                else => {},
            }

            // Text
            const text_col = if (kind == .todo and block.todoStatus() == .done) c.text_faint else if (kind == .code) c.text else if (kind == .h1 or kind == .h2 or kind == .h3) c.text else c.text;
            if (block.text.len == 0) {
                if (kind == .paragraph) {
                    cv.text(f.regular, 15.5, v2(tx, ty), c.text_faint, "Ketik '/' untuk sisipkan blok…");
                }
            } else {
                cv.textWrap(spec.font, spec.size, v2(tx, ty), text_col, block.text, text_w);
            }

            if (clicked) {
                self.enterEdit(block.id, null);
                gui.igClearActiveID();
            }
            if (gui.igBeginPopupContextItem("##block_ctx", gui.ImGuiPopupFlags_MouseButtonRight)) {
                self.renderBlockMenu(page, index);
                gui.igEndPopup();
            }

            // Drop target to reorder blocks
            if (gui.igBeginDragDropTarget()) {
                if (gui.igAcceptDragDropPayload("VINOTE_BLOCK", gui.ImGuiDragDropFlags_None)) |payload| {
                    if (payloadU64(payload)) |from_id| {
                        if (self.ws.findBlock(from_id)) |ref| {
                            if (ref.page_index == self.ws.pageIndex(page.id).? and ref.block_index != index) {
                                self.ws.moveBlock(page, ref.block_index, index);
                                self.markDirty();
                            }
                        }
                    }
                }
                gui.igEndDragDropTarget();
            }
        }
    }

    fn renderActiveBlock(self: *App, page: *model.Page, index: usize, col_x: f32, col_w: f32, indent: f32, pad_y: f32, text_w: f32, line_h: f32, row_y: f32, label: [:0]const u8) void {
        const c = self.colors();
        const cv = draw.Canvas.fromWindow();
        const f = self.fonts;
        const block = &page.blocks.items[index];
        const spec = self.blockFont(block.kind);
        const tx = col_x + indent;
        const input_id = gui.igGetID_Str(label);

        // Commit markdown shortcut before typing starts
        if (block.kind == .paragraph) {
            if (model.detectShortcut(self.edit_buf[0..self.edit_len])) |sc| {
                const rest = self.edit_buf[sc.strip..self.edit_len];
                block.kind = sc.kind;
                self.markDirty();
                if (sc.kind == .divider) {
                    block.kind = .divider;
                    self.setEditBuf("", 0);
                    _ = self.ws.addBlock(page, index + 1, .paragraph, "") catch null;
                    self.editing_id = 0;
                    return;
                }
                const new_cursor = if (sc.kind == .code) 0 else rest.len;
                self.setEditBuf(rest, new_cursor);
            }
        }

        // Slash menu keyboard interception before InputText sees the keys
        const active = gui.igGetActiveID() == input_id;
        if (self.slash_active and active) {
            if (keyPressed(gui.ImGuiKey_Escape)) {
                eatKey(gui.ImGuiKey_Escape);
                self.slash_active = false;
            } else if (self.slash_count > 0) {
                if (keyPressed(gui.ImGuiKey_DownArrow)) {
                    eatKey(gui.ImGuiKey_DownArrow);
                    self.slash_index = (self.slash_index + 1) % self.slash_count;
                } else if (keyPressed(gui.ImGuiKey_UpArrow)) {
                    eatKey(gui.ImGuiKey_UpArrow);
                    self.slash_index = if (self.slash_index == 0) self.slash_count - 1 else self.slash_index - 1;
                } else if (keyPressed(gui.ImGuiKey_Enter) or keyPressed(gui.ImGuiKey_Tab)) {
                    eatKey(gui.ImGuiKey_Enter);
                    eatKey(gui.ImGuiKey_Tab);
                    self.applySlash(page, index);
                    return;
                }
            }
        } else if (active) {
            const io = gui.igGetIO_Nil();
            if (keyPressed(gui.ImGuiKey_Escape)) {
                eatKey(gui.ImGuiKey_Escape);
                self.commitEdit();
                return;
            }
            if (io.*.KeyAlt and keyPressed(gui.ImGuiKey_UpArrow)) {
                eatKey(gui.ImGuiKey_UpArrow);
                if (index > 0) self.ws.moveBlock(page, index, index - 1);
                self.markDirty();
            } else if (io.*.KeyAlt and keyPressed(gui.ImGuiKey_DownArrow)) {
                eatKey(gui.ImGuiKey_DownArrow);
                if (index + 1 < page.blocks.items.len) self.ws.moveBlock(page, index, index + 1);
                self.markDirty();
            } else if (keyPressed(gui.ImGuiKey_Backspace) and self.edit_cursor == 0 and self.edit_sel_start == self.edit_sel_end) {
                eatKey(gui.ImGuiKey_Backspace);
                if (block.kind != .paragraph) {
                    block.kind = .paragraph;
                    self.markDirty();
                } else if (index > 0) {
                    const prev = &page.blocks.items[index - 1];
                    if (prev.kind == .divider) {
                        self.ws.removeBlock(page, index - 1);
                    } else {
                        const merged = std.fmt.allocPrint(self.gpa, "{s}{s}", .{ prev.text, self.edit_buf[0..self.edit_len] }) catch return;
                        const cur_len = prev.text.len;
                        self.ws.setBlockText(prev, merged) catch {};
                        self.gpa.free(merged);
                        self.ws.removeBlock(page, index);
                        self.editing_id = 0;
                        gui.igClearActiveID();
                        self.enterEdit(prev.id, cur_len);
                    }
                    self.markDirty();
                    return;
                }
            } else if (keyPressed(gui.ImGuiKey_UpArrow) and self.edit_cursor == 0 and index > 0) {
                eatKey(gui.ImGuiKey_UpArrow);
                const prev = page.blocks.items[index - 1];
                self.commitEdit();
                self.enterEdit(prev.id, null);
                gui.igClearActiveID();
                return;
            } else if (keyPressed(gui.ImGuiKey_DownArrow) and self.edit_cursor == self.edit_len and index + 1 < page.blocks.items.len) {
                eatKey(gui.ImGuiKey_DownArrow);
                const next = page.blocks.items[index + 1];
                self.commitEdit();
                self.enterEdit(next.id, 0);
                gui.igClearActiveID();
                return;
            } else if (keyPressed(gui.ImGuiKey_LeftArrow) and self.edit_cursor == 0 and index > 0) {
                eatKey(gui.ImGuiKey_LeftArrow);
                const prev = page.blocks.items[index - 1];
                self.commitEdit();
                self.enterEdit(prev.id, null);
                gui.igClearActiveID();
                return;
            }
        }

        // Decorations
        const row_h = @max(draw.measure(spec.font, spec.size, self.edit_buf[0..self.edit_len], text_w).y + pad_y * 2 + 8, line_h + pad_y * 2 + 8);
        if (active) {
            cv.rect(v2(col_x - 8, row_y - 2), v2(col_x + col_w + 8, row_y + row_h), c.accent_soft, 8);
            cv.rect(v2(col_x - 8, row_y - 2), v2(col_x - 5, row_y + row_h), c.accent, 2);
        }
        switch (block.kind) {
            .bullet => cv.circleFilled(v2(col_x + 9, row_y + pad_y + 4 + line_h * 0.45), 3.4, c.accent_text),
            .numbered => {},
            .todo => {
                cv.rect(v2(col_x + 1, row_y + pad_y + 4), v2(col_x + 20, row_y + pad_y + 23), c.panel, 5);
                cv.outline(v2(col_x + 1, row_y + pad_y + 4), v2(col_x + 20, row_y + pad_y + 23), c.border, 5, 1.5);
            },
            .callout => {
                cv.rect(v2(col_x, row_y), v2(col_x + col_w, row_y + row_h), c.accent_soft, 10);
                cv.iconAt(f.regular, 15, v2(col_x + 12, row_y + pad_y + 6), c.accent_text, .circle_info);
            },
            .code => {
                cv.rect(v2(col_x, row_y), v2(col_x + col_w, row_y + row_h), c.code_bg, 10);
                cv.text(f.semibold, 10, v2(col_x + 12, row_y + 5), c.text_faint, "KODE");
            },
            .quote => cv.rect(v2(col_x, row_y + 4), v2(col_x + 3, row_y + row_h - 4), c.accent, 2),
            else => {},
        }

        // InputText widget
        gui.igSetCursorScreenPos(v2(tx, row_y + pad_y));
        gui.igPushFont(spec.font, spec.size);
        theme.pushStyleColor(gui.ImGuiCol_FrameBg, 0);
        theme.pushStyleColor(gui.ImGuiCol_FrameBgHovered, 0);
        theme.pushStyleColor(gui.ImGuiCol_FrameBgActive, 0);
        theme.pushStyleColor(gui.ImGuiCol_Text, c.text);
        theme.pushStyleVarVec2(gui.ImGuiStyleVar_FramePadding, 0, pad_y);
        theme.pushStyleVarFloat(gui.ImGuiStyleVar_ScrollbarSize, 0);
        gui.igSetKeyboardFocusHere(0);
        const flags = gui.ImGuiInputTextFlags_WordWrap | gui.ImGuiInputTextFlags_CtrlEnterForNewLine |
            gui.ImGuiInputTextFlags_EnterReturnsTrue | gui.ImGuiInputTextFlags_CallbackAlways |
            gui.ImGuiInputTextFlags_NoHorizontalScroll;
        const validated = gui.igInputTextMultiline(label, &self.edit_buf, self.edit_buf.len, v2(text_w, line_h + pad_y * 2 + 6), flags, editCallback, @ptrCast(self));
        gui.igPopStyleVar(2);
        gui.igPopStyleColor(4);
        gui.igPopFont();

        self.syncEditToBlock();

        if (self.edit_focus_cursor) |ec| {
            if (gui.igGetActiveID() == input_id) {
                if (gui.igGetInputTextState(input_id)) |st| {
                    gui.ImGuiInputTextState_SetSelection(st, @intCast(ec), @intCast(ec));
                }
            }
            self.edit_focus_cursor = null;
        }

        // Refresh slash menu from live text
        const q = model.slashQuery(self.edit_buf[0..self.edit_len]);
        if (q) |query| {
            self.slash_active = true;
            const qn = @min(query.len, self.slash_query.len - 1);
            @memcpy(self.slash_query[0..qn], query[0..qn]);
            self.slash_query[qn] = 0;
            self.slash_count = 0;
            for (slash_items, 0..) |item, si| {
                if (model.fuzzyScore(query, item.label) != null or model.fuzzyScore(query, item.keys) != null) {
                    self.slash_indices[self.slash_count] = si;
                    self.slash_count += 1;
                }
            }
            if (self.slash_index >= self.slash_count) self.slash_index = 0;
            self.slash_pos = v2(tx, row_y + row_h + 6);
        } else {
            self.slash_active = false;
        }

        if (validated and !self.slash_active) {
            self.handleEnter(page, index);
        }
    }

    fn handleEnter(self: *App, page: *model.Page, index: usize) void {
        const cursor = @min(self.edit_cursor, self.edit_len);
        const left = self.edit_buf[0..cursor];
        const right = self.edit_buf[cursor..self.edit_len];
        const block = &page.blocks.items[index];

        // Apply markdown shortcut to the left part if the user typed one.
        if (block.kind == .paragraph) {
            if (model.detectShortcut(left)) |sc| {
                block.kind = sc.kind;
                self.markDirty();
                if (sc.kind == .divider) {
                    self.ws.setBlockText(block, "") catch {};
                    const nb = self.ws.addBlock(page, index + 1, .paragraph, right) catch return;
                    self.editing_id = 0;
                    self.enterEdit(nb.id, 0);
                    return;
                }
                const rest = left[sc.strip..];
                const combined = std.fmt.allocPrint(self.gpa, "{s}{s}", .{ rest, right }) catch return;
                const rest_len = rest.len;
                self.setEditBuf(combined, rest_len);
                self.gpa.free(combined);
                if (sc.kind == .code) return;
            }
        }

        const empty_left = std.mem.trim(u8, left, " \t").len == 0;
        const cont: ?model.BlockKind = switch (block.kind) {
            .bullet, .numbered, .todo => if (empty_left) null else block.kind,
            .code => .code,
            else => null,
        };
        if (empty_left and (block.kind == .bullet or block.kind == .numbered or block.kind == .todo)) {
            block.kind = .paragraph;
            self.setEditBuf("", 0);
            self.markDirty();
            return;
        }
        const left_copy = self.gpa.dupe(u8, left) catch return;
        const right_copy = self.gpa.dupe(u8, right) catch {
            self.gpa.free(left_copy);
            return;
        };
        self.ws.setBlockText(block, left_copy) catch {};
        self.gpa.free(left_copy);
        self.markDirty();

        const new_block = self.ws.addBlock(page, index + 1, cont orelse .paragraph, right_copy) catch {
            self.gpa.free(right_copy);
            return;
        };
        self.gpa.free(right_copy);
        self.editing_id = 0;
        self.enterEdit(new_block.id, 0);
    }

    fn applySlash(self: *App, page: *model.Page, index: usize) void {
        if (self.slash_count == 0) {
            self.slash_active = false;
            return;
        }
        const si = self.slash_indices[@min(self.slash_index, self.slash_count - 1)];
        const item = slash_items[si];
        const block = &page.blocks.items[index];
        self.slash_active = false;
        if (item.kind == .divider) {
            block.kind = .divider;
            self.ws.setBlockText(block, "") catch {};
            _ = self.ws.addBlock(page, index + 1, .paragraph, "") catch null;
            self.editing_id = 0;
            gui.igClearActiveID();
            self.markDirty();
            return;
        }
        block.kind = item.kind;
        self.setEditBuf("", 0);
        self.markDirty();
    }

    fn renderBlockMenu(self: *App, page: *model.Page, index: usize) void {
        const block = &page.blocks.items[index];
        if (gui.igMenuItem_Bool("Duplikat", null, false, true)) {
            self.ws.duplicateBlock(page, index) catch {};
            self.markDirty();
        }
        if (gui.igMenuItem_Bool("Pindah ke atas", "Alt+Up", false, index > 0)) {
            self.ws.moveBlock(page, index, index - 1);
            self.markDirty();
        }
        if (gui.igMenuItem_Bool("Pindah ke bawah", "Alt+Down", false, index + 1 < page.blocks.items.len)) {
            self.ws.moveBlock(page, index, index + 1);
            self.markDirty();
        }
        if (gui.igMenuItem_Bool("Salin teks", null, false, true)) {
            const text = self.gpa.printSentinel("{s}", .{block.text}, 0) catch return;
            _ = sdl.SDL_SetClipboardText(text.ptr);
            self.gpa.free(text);
            self.toast("Tersalin");
        }
        gui.igSeparator();
        for (slash_items) |item| {
            var menu_label: [64]u8 = undefined;
            if (gui.igMenuItem_Bool(labelZ(&menu_label, "{s}", .{item.label}), null, block.kind == item.kind, true)) {
                block.kind = item.kind;
                self.markDirty();
            }
        }
        gui.igSeparator();
        if (gui.igMenuItem_Bool("Hapus blok", null, false, true)) {
            if (self.editing_id == block.id) {
                self.editing_id = 0;
                gui.igClearActiveID();
            }
            self.ws.removeBlock(page, index);
            self.ws.ensureContent(page);
            self.markDirty();
        }
    }

    fn editCallback(data: [*c]gui.ImGuiInputTextCallbackData) callconv(.c) c_int {
        const app: *App = @ptrCast(@alignCast(data.*.UserData.?));
        const len: usize = @intCast(data.*.BufTextLen);
        const n = @min(len, app.edit_buf.len - 1);
        if (data.*.Buf != null) {
            @memcpy(app.edit_buf[0..n], data.*.Buf[0..n]);
        }
        app.edit_buf[n] = 0;
        app.edit_len = n;
        app.edit_cursor = @intCast(@min(@as(usize, @intCast(data.*.CursorPos)), n));
        app.edit_sel_start = @intCast(@min(@as(usize, @intCast(data.*.SelectionStart)), n));
        app.edit_sel_end = @intCast(@min(@as(usize, @intCast(data.*.SelectionEnd)), n));
        return 0;
    }

    // -----------------------------------------------------------------------
    // Task board
    // -----------------------------------------------------------------------

    fn renderBoard(self: *App, pos: V2, size: V2) void {
        const c = self.colors();
        const cv = draw.Canvas.fromWindow();
        const f = self.fonts;
        const left = pos.x + 40;
        const w = size.x - 80;

        cv.text(f.bold, 28, v2(left, pos.y + 34), c.text, "Papan Tugas");
        cv.text(f.regular, 13.5, v2(left, pos.y + 72), c.text_muted, "Semua to-do dari seluruh halaman. Seret kartu antar kolom untuk mengubah status.");

        // New task input
        const input_y = pos.y + 104;
        cv.rect(v2(left, input_y), v2(left + w, input_y + 42), c.panel, 10);
        cv.outline(v2(left, input_y), v2(left + w, input_y + 42), c.border, 10, 1);
        gui.igSetCursorScreenPos(v2(left + 14, input_y + 6));
        gui.igPushFont(f.regular, 14.5);
        theme.pushStyleColor(gui.ImGuiCol_FrameBg, 0);
        theme.pushStyleVarVec2(gui.ImGuiStyleVar_FramePadding, 0, 5);
        const added = gui.igInputTextWithHint("##new_task", "Tambah tugas baru, lalu tekan Enter…", &self.board_new_buf, self.board_new_buf.len, gui.ImGuiInputTextFlags_EnterReturnsTrue | gui.ImGuiInputTextFlags_NoHorizontalScroll, null, null);
        gui.igPopStyleVar(1);
        gui.igPopStyleColor(1);
        gui.igPopFont();

        if (added) {
            const len = std.mem.indexOfScalar(u8, &self.board_new_buf, 0) orelse self.board_new_buf.len;
            const text = std.mem.trim(u8, self.board_new_buf[0..len], " ");
            if (text.len > 0) {
                const tasks_page = self.ws.ensureTasksPage(self.epoch_now) catch null;
                if (tasks_page) |tp| {
                    _ = self.ws.addBlock(tp, tp.blocks.items.len, .todo, text) catch null;
                    self.markDirty();
                    self.toast("Tugas ditambahkan");
                }
            }
            self.board_new_buf = std.mem.zeroes([256]u8);
        }

        const statuses = [_]model.TodoStatus{ .todo, .doing, .done };
        const titles = [_][]const u8{ "To do", "In progress", "Done" };
        const dots = [_]u32{ c.text_muted, c.warning, c.success };
        const gap: f32 = 20;
        const col_w = (w - gap * 2) / 3.0;
        const col_y = input_y + 68;
        const col_h = @max(280.0, size.y - (col_y - pos.y) - 30);

        for (statuses, 0..) |status, ci| {
            const cx = left + @as(f32, @floatFromInt(ci)) * (col_w + gap);
            cv.rect(v2(cx, col_y), v2(cx + col_w, col_y + col_h), c.sidebar, 12);
            cv.outline(v2(cx, col_y), v2(cx + col_w, col_y + col_h), c.border_soft, 12, 1);
            cv.circleFilled(v2(cx + 18, col_y + 24), 4.5, dots[ci]);
            cv.text(f.semibold, 14, v2(cx + 32, col_y + 14), c.text, titles[ci]);

            var count: usize = 0;
            for (self.ws.pages.items) |p| {
                if (p.trashed) continue;
                for (p.blocks.items) |b| {
                    if (b.kind == .todo and b.todoStatus() == status) count += 1;
                }
            }
            var nb: [16]u8 = undefined;
            const ns = std.fmt.bufPrint(&nb, "{d}", .{count}) catch "0";
            cv.rect(v2(cx + col_w - 36, col_y + 12), v2(cx + col_w - 14, col_y + 34), c.panel_hover, 8);
            cv.text(f.medium, 12, v2(cx + col_w - 30, col_y + 16), c.text_muted, ns);

            var card_y = col_y + 50;
            for (self.ws.pages.items, 0..) |*p, pi| {
                if (p.trashed) continue;
                for (p.blocks.items, 0..) |*b, bi| {
                    if (b.kind != .todo or b.todoStatus() != status) continue;
                    const card_h: f32 = 88;
                    if (card_y + card_h > col_y + col_h - 8) continue;
                    const card_min = v2(cx + 12, card_y);
                    const card_max = v2(cx + col_w - 12, card_y + card_h);

                    cv.rect(v2(card_min.x, card_min.y + 2), v2(card_max.x, card_max.y + 2), c.card_shadow, 10);
                    cv.rect(card_min, card_max, c.panel, 10);
                    cv.outline(card_min, card_max, c.border_soft, 10, 1);

                    // Status checkbox
                    const check_p = v2(card_min.x + 12, card_min.y + 12);
                    cv.rect(check_p, v2(check_p.x + 18, check_p.y + 18), if (status == .done) c.accent else c.input_bg, 5);
                    cv.outline(check_p, v2(check_p.x + 18, check_p.y + 18), if (status == .done) c.accent else c.border, 5, 1.5);
                    if (status == .done) cv.iconCentered(f.semibold, 10, v2(check_p.x + 9, check_p.y + 9), c.on_accent, .check);
                    gui.igSetCursorScreenPos(check_p);
                    if (gui.igInvisibleButton("##card_check", v2(18, 18), 0)) {
                        b.setTodoStatus(if (status == .done) .todo else if (status == .doing) .done else .doing);
                        self.markDirty();
                    }

                    const text_p = v2(card_min.x + 38, card_min.y + 11);
                    const shown = draw.elide(f.medium, 13, b.text, card_max.x - text_p.x - 12, self.scratch_c[0..60]);
                    cv.textWrap(f.medium, 13, text_p, if (status == .done) c.text_faint else c.text, shown, card_max.x - text_p.x - 12);
                    cv.iconAt(f.regular, 10, v2(card_min.x + 12, card_max.y - 24), c.text_faint, p.icon);
                    const page_label = draw.elide(f.regular, 11, p.title, card_max.x - card_min.x - 56, self.scratch_c[0..60]);
                    cv.text(f.regular, 11, v2(card_min.x + 28, card_max.y - 25), c.text_faint, page_label);

                    // Card click + drag source
                    gui.igSetCursorScreenPos(v2(card_min.x + 34, card_min.y + 4));
                    if (gui.igInvisibleButton("##card", v2(card_max.x - card_min.x - 42, 48), 0)) {
                        self.openPage(p.id);
                        self.enterEdit(b.id, null);
                    }
                    self.drag_task_id = b.id;
                    if (gui.igBeginDragDropSource(gui.ImGuiDragDropFlags_None)) {
                        _ = gui.igSetDragDropPayload("VINOTE_TASK", &self.drag_task_id, @sizeOf(u64), gui.ImGuiCond_Always);
                        cv.text(f.medium, 12, v2(gui.igGetMousePos().x + 12, gui.igGetMousePos().y - 10), c.text, "Pindahkan tugas");
                        gui.igEndDragDropSource();
                    }
                    if (gui.igBeginDragDropTarget()) {
                        if (gui.igAcceptDragDropPayload("VINOTE_TASK", gui.ImGuiDragDropFlags_None)) |payload| {
                            if (payloadU64(payload)) |task_id| {
                                self.moveTaskTo(task_id, status);
                            }
                        }
                        gui.igEndDragDropTarget();
                    }
                    card_y += card_h + 10;
                    _ = pi;
                    _ = bi;
                }
            }

            // Empty column drop zone (drawn last so cards keep hover priority)
            gui.igSetCursorScreenPos(v2(cx + 8, col_y + 44));
            _ = gui.igInvisibleButton("##col_drop", v2(col_w - 16, col_h - 52), 0);
            if (gui.igBeginDragDropTarget()) {
                if (gui.igAcceptDragDropPayload("VINOTE_TASK", gui.ImGuiDragDropFlags_None)) |payload| {
                    if (payloadU64(payload)) |task_id| {
                        self.moveTaskTo(task_id, status);
                    }
                }
                gui.igEndDragDropTarget();
            }
        }
    }

    fn moveTaskTo(self: *App, block_id: u64, status: model.TodoStatus) void {
        if (self.ws.findBlock(block_id)) |ref| {
            const b = &self.ws.pages.items[ref.page_index].blocks.items[ref.block_index];
            if (b.kind == .todo) {
                b.setTodoStatus(status);
                self.markDirty();
                self.toast("Status tugas diperbarui");
            }
        }
    }

    // -----------------------------------------------------------------------
    // Trash
    // -----------------------------------------------------------------------

    fn renderTrash(self: *App, pos: V2, size: V2) void {
        const c = self.colors();
        const cv = draw.Canvas.fromWindow();
        const f = self.fonts;
        const left = pos.x + 40;
        const w = size.x - 80;
        const n = self.ws.countTrashed();

        cv.text(f.bold, 28, v2(left, pos.y + 34), c.text, "Sampah");
        cv.text(f.regular, 13.5, v2(left, pos.y + 72), c.text_muted, "Halaman yang dihapus bisa dipulihkan kapan saja.");

        if (n > 0) {
            const btn_w = 150;
            const bx = left + w - btn_w;
            gui.igSetCursorScreenPos(v2(bx, pos.y + 36));
            if (gui.igInvisibleButton("##empty_trash", v2(btn_w, 34), 0)) {
                _ = self.ws.emptyTrash();
                self.markDirty();
                self.toast("Sampah dikosongkan");
            }
            cv.rect(v2(bx, pos.y + 36), v2(bx + btn_w, pos.y + 70), c.danger_soft, 8);
            cv.iconAt(f.regular, 12, v2(bx + 14, pos.y + 47), c.danger, .trash);
            cv.text(f.medium, 12.5, v2(bx + 34, pos.y + 46), c.danger, "Kosongkan sampah");
        }

        var y = pos.y + 108;
        for (self.ws.pages.items) |*p| {
            if (!p.trashed) continue;
            const row_h = 64;
            cv.rect(v2(left, y), v2(left + w, y + row_h), c.panel, 10);
            cv.outline(v2(left, y), v2(left + w, y + row_h), c.border_soft, 10, 1);
            cv.iconAt(f.regular, 18, v2(left + 16, y + 20), c.text_muted, p.icon);
            cv.text(f.medium, 14, v2(left + 48, y + 16), c.text, if (p.title.len == 0) "Tanpa judul" else p.title);
            var rel: [48]u8 = undefined;
            cv.text(f.regular, 11.5, v2(left + 48, y + 38), c.text_faint, model.formatRelativeTime(self.epoch_now, p.updated_at, &rel));

            gui.igSetCursorScreenPos(v2(left + w - 180, y + 15));
            if (gui.igInvisibleButton("##restore", v2(80, 34), 0)) {
                self.ws.restorePage(p.id, self.epoch_now);
                self.markDirty();
                self.toast("Halaman dipulihkan");
            }
            cv.rect(v2(left + w - 180, y + 15), v2(left + w - 100, y + 49), c.panel_hover, 8);
            cv.text(f.medium, 12.5, v2(left + w - 162, y + 24), c.text, "Pulihkan");

            gui.igSetCursorScreenPos(v2(left + w - 92, y + 15));
            if (gui.igInvisibleButton("##delete_forever", v2(80, 34), 0)) {
                _ = self.ws.deletePageForever(p.id);
                self.markDirty();
                self.toast("Dihapus permanen");
            }
            cv.rect(v2(left + w - 92, y + 15), v2(left + w - 12, y + 49), c.danger_soft, 8);
            cv.text(f.medium, 12.5, v2(left + w - 70, y + 24), c.danger, "Hapus");
            y += row_h + 10;
        }
        if (n == 0) {
            cv.text(f.medium, 16, v2(left, pos.y + 130), c.text_faint, "Sampah kosong.");
        }
    }

    // -----------------------------------------------------------------------
    // Overlays: slash menu, icon/cover pickers, palette, shortcuts, toast
    // -----------------------------------------------------------------------

    fn renderOverlays(self: *App, vp: [*c]gui.ImGuiViewport) void {
        const c = self.colors();
        const cv = draw.Canvas.fromWindow();
        const f = self.fonts;

        // Slash menu (positioned right under the active block)
        if (self.slash_active and self.slash_count > 0) {
            const sw: f32 = 310;
            const sh: f32 = @min(340.0, 48.0 + @as(f32, @floatFromInt(self.slash_count)) * 40.0);
            const sx = @min(self.slash_pos.x, vp.*.WorkPos.x + vp.*.WorkSize.x - sw - 12);
            const sy = @min(self.slash_pos.y, vp.*.WorkPos.y + vp.*.WorkSize.y - sh - 12);
            cv.rect(v2(sx + 2, sy + 4), v2(sx + sw + 2, sy + sh + 4), c.shadow, 12);
            cv.rect(v2(sx, sy), v2(sx + sw, sy + sh), c.panel, 12);
            cv.outline(v2(sx, sy), v2(sx + sw, sy + sh), c.border, 12, 1);
            cv.text(f.semibold, 11, v2(sx + 14, sy + 10), c.text_faint, "SISIPKAN BLOK");
            cv.line(v2(sx + 10, sy + 30), v2(sx + sw - 10, sy + 30), c.border_soft, 1);
            var iy: f32 = sy + 36;
            for (0..self.slash_count) |k| {
                gui.igPushID_Int(@intCast(k));
                const item = slash_items[self.slash_indices[k]];
                const active = k == self.slash_index;
                if (active) cv.rect(v2(sx + 6, iy), v2(sx + sw - 6, iy + 36), c.panel_active, 8);
                cv.iconAt(f.regular, 15, v2(sx + 16, iy + 10), if (active) c.accent_text else c.text_muted, item.icon);
                cv.text(f.medium, 13.5, v2(sx + 44, iy + 4), c.text, item.label);
                cv.text(f.regular, 11, v2(sx + 44, iy + 20), c.text_faint, item.hint);
                gui.igSetCursorScreenPos(v2(sx + 6, iy));
                if (gui.igInvisibleButton("##slash_item", v2(sw - 12, 36), 0)) {
                    self.slash_index = k;
                    if (self.activePage()) |p| {
                        if (self.editing_id != 0) {
                            if (self.ws.findBlock(self.editing_id)) |ref| {
                                self.applySlash(p, ref.block_index);
                            }
                        }
                    }
                }
                gui.igPopID();
                iy += 38;
            }
        }

        // Icon picker popup
        if (gui.igBeginPopup("##icon_picker", 0)) {
            const pid = self.icon_picker_page orelse 0;
            cv.text(f.semibold, 12, v2(gui.igGetCursorScreenPos().x + 6, gui.igGetCursorScreenPos().y + 2), c.text_muted, "PILIH IKON HALAMAN");
            gui.igDummy(v2(0, 24));
            const cell: f32 = 44;
            for (icons.page_icons, 0..) |ic, idx| {
                gui.igPushID_Int(@intCast(idx));
                if (idx % 5 != 0) gui.igSameLine(0, 4);
                const p = gui.igGetCursorScreenPos();
                if (gui.igInvisibleButton("##icon_opt", v2(cell, cell), 0)) {
                    if (self.ws.findPage(pid)) |page| page.icon = ic;
                    self.markDirty();
                    gui.igCloseCurrentPopup();
                    self.icon_picker_page = null;
                }
                const hov = gui.igIsItemHovered(gui.ImGuiHoveredFlags_None);
                cv.rect(p, v2(p.x + cell, p.y + cell), if (hov) c.panel_active else c.panel, 9);
                cv.iconAt(f.regular, 20, v2(p.x + 12, p.y + 11), if (hov) c.accent_text else c.text, ic);
                gui.igPopID();
            }
            gui.igEndPopup();
        }

        // Cover picker popup
        if (gui.igBeginPopup("##cover_picker", 0)) {
            const pid = self.cover_picker_page orelse 0;
            cv.text(f.semibold, 12, v2(gui.igGetCursorScreenPos().x + 6, gui.igGetCursorScreenPos().y + 2), c.text_muted, "PILIH SAMPUL");
            gui.igDummy(v2(0, 24));
            for (theme.covers, 0..) |cov, idx| {
                gui.igPushID_Int(@intCast(idx));
                const p = gui.igGetCursorScreenPos();
                if (gui.igInvisibleButton("##cover_opt", v2(116, 62), 0)) {
                    if (self.ws.findPage(pid)) |page| page.cover = @intCast(idx);
                    self.markDirty();
                    gui.igCloseCurrentPopup();
                    self.cover_picker_page = null;
                }
                const hov = gui.igIsItemHovered(gui.ImGuiHoveredFlags_None);
                cv.gradientRounded(p, v2(p.x + 116, p.y + 62), 9, rgb(cov.left), rgb(cov.right));
                if (hov) cv.outline(p, v2(p.x + 116, p.y + 62), c.on_accent, 9, 2);
                cv.text(f.medium, 11, v2(p.x + 8, p.y + 44), rgba(0xFFFFFF, 0.95), cov.name);
                if (idx % 2 == 0) gui.igSameLine(0, 6);
                gui.igPopID();
            }
            gui.igDummy(v2(0, 8));
            if (gui.igMenuItem_Bool("Tanpa sampul", null, false, true)) {
                if (self.ws.findPage(pid)) |page| page.cover = model.no_cover;
                self.markDirty();
                gui.igCloseCurrentPopup();
                self.cover_picker_page = null;
            }
            gui.igEndPopup();
        }

        // Command palette
        if (self.palette_open) {
            const fg = gui.igGetForegroundDrawList_ViewportPtr(vp);
            gui.ImDrawList_AddRectFilled(fg, vp.*.WorkPos, v2(vp.*.WorkPos.x + vp.*.WorkSize.x, vp.*.WorkPos.y + vp.*.WorkSize.y), c.scrim, 0, gui.ImDrawFlags_None);
            const pw: f32 = @min(580, vp.*.WorkSize.x - 40);
            const ph: f32 = @min(460, vp.*.WorkSize.y - 60);
            gui.igSetNextWindowPos(v2(vp.*.WorkPos.x + vp.*.WorkSize.x * 0.5, vp.*.WorkPos.y + 110), gui.ImGuiCond_Always, v2(0.5, 0));
            gui.igSetNextWindowSize(v2(pw, ph), gui.ImGuiCond_Always);
            _ = gui.igBegin("##palette", null, gui.ImGuiWindowFlags_NoDecoration | gui.ImGuiWindowFlags_NoMove | gui.ImGuiWindowFlags_NoSavedSettings);
            defer gui.igEnd();
            const cp = gui.igGetCursorScreenPos();
            const cv2 = draw.Canvas{ .dl = gui.igGetWindowDrawList() };
            cv2.rect(cp, v2(cp.x + pw, cp.y + ph), c.panel, 14);
            cv2.outline(cp, v2(cp.x + pw, cp.y + ph), c.border, 14, 1);

            gui.igSetCursorScreenPos(v2(cp.x + 14, cp.y + 12));
            gui.igSetKeyboardFocusHere(0);
            theme.pushStyleColor(gui.ImGuiCol_FrameBg, c.input_bg);
            theme.pushStyleVarVec2(gui.ImGuiStyleVar_FramePadding, 12, 10);
            _ = gui.igInputTextWithHint("##palette_search", "Cari halaman atau ketik perintah…", &self.palette_buf, self.palette_buf.len, gui.ImGuiInputTextFlags_NoHorizontalScroll, null, null);
            gui.igPopStyleVar(1);
            gui.igPopStyleColor(1);
            cv2.line(v2(cp.x + 10, cp.y + 58), v2(cp.x + pw - 10, cp.y + 58), c.border_soft, 1);

            self.buildPalette();
            const q = std.mem.indexOfScalar(u8, &self.palette_buf, 0) orelse self.palette_buf.len;
            if (keyPressed(gui.ImGuiKey_DownArrow)) {
                eatKey(gui.ImGuiKey_DownArrow);
                if (self.palette_count > 0) self.palette_index = (self.palette_index + 1) % self.palette_count;
            }
            if (keyPressed(gui.ImGuiKey_UpArrow)) {
                eatKey(gui.ImGuiKey_UpArrow);
                if (self.palette_count > 0) self.palette_index = if (self.palette_index == 0) self.palette_count - 1 else self.palette_index - 1;
            }
            const confirm = keyPressed(gui.ImGuiKey_Enter) and self.palette_count > 0;
            if (confirm) eatKey(gui.ImGuiKey_Enter);

            gui.igSetCursorScreenPos(v2(cp.x, cp.y + 64));
            var row_y = cp.y + 64;
            const row_h: f32 = 42;
            var shown: usize = 0;
            for (0..self.palette_count) |i| {
                gui.igPushID_Int(@intCast(i));
                const item = &self.palette_items[i];
                const is_sel = i == self.palette_index;
                gui.igSetCursorScreenPos(v2(cp.x + 8, row_y));
                const clicked = gui.igInvisibleButton("##palette_row", v2(pw - 16, row_h), 0);
                if (is_sel) cv2.rect(v2(cp.x + 8, row_y), v2(cp.x + pw - 8, row_y + row_h), c.panel_active, 8);
                cv2.iconAt(f.regular, 14, v2(cp.x + 22, row_y + 13), if (is_sel) c.accent_text else c.text_muted, item.icon);
                cv2.text(f.medium, 13.5, v2(cp.x + 48, row_y + 12), c.text, item.name());
                const take = clicked or (confirm and is_sel);
                gui.igPopID();
                if (take) {
                    self.runPalette(item);
                    self.palette_open = false;
                    break;
                }
                row_y += row_h;
                shown += 1;
                if (row_y > cp.y + ph - 14) break;
            }
            if (shown == 0) {
                cv2.text(f.regular, 13.5, v2(cp.x + 24, cp.y + 84), c.text_faint, "Tidak ada hasil.");
            }
            _ = q;
        }

        // Shortcuts dialog
        if (self.shortcuts_open) {
            const fg = gui.igGetForegroundDrawList_ViewportPtr(vp);
            gui.ImDrawList_AddRectFilled(fg, vp.*.WorkPos, v2(vp.*.WorkPos.x + vp.*.WorkSize.x, vp.*.WorkPos.y + vp.*.WorkSize.y), c.scrim, 0, gui.ImDrawFlags_None);
            const pw: f32 = 520;
            const ph: f32 = 560;
            gui.igSetNextWindowPos(v2(vp.*.WorkPos.x + vp.*.WorkSize.x * 0.5, vp.*.WorkPos.y + vp.*.WorkSize.y * 0.5), gui.ImGuiCond_Always, v2(0.5, 0.5));
            gui.igSetNextWindowSize(v2(pw, ph), gui.ImGuiCond_Always);
            _ = gui.igBegin("##shortcuts", null, gui.ImGuiWindowFlags_NoDecoration | gui.ImGuiWindowFlags_NoMove | gui.ImGuiWindowFlags_NoSavedSettings);
            defer gui.igEnd();
            const cp = gui.igGetCursorScreenPos();
            const cv2 = draw.Canvas{ .dl = gui.igGetWindowDrawList() };
            cv2.rect(cp, v2(cp.x + pw, cp.y + ph), c.panel, 14);
            cv2.outline(cp, v2(cp.x + pw, cp.y + ph), c.border, 14, 1);
            cv2.iconAt(f.regular, 18, v2(cp.x + 24, cp.y + 22), c.accent_text, .keyboard);
            cv2.text(f.bold, 20, v2(cp.x + 54, cp.y + 20), c.text, "Pintasan Keyboard");
            cv2.text(f.regular, 12, v2(cp.x + 24, cp.y + 54), c.text_faint, "Tekan Esc atau F1 untuk menutup");
            cv2.line(v2(cp.x + 20, cp.y + 78), v2(cp.x + pw - 20, cp.y + 78), c.border_soft, 1);
            var ry = cp.y + 90;
            for (shortcut_rows) |row| {
                cv2.rect(v2(cp.x + 24, ry - 3), v2(cp.x + 142, ry + 21), c.input_bg, 6);
                cv2.text(f.mono, 11.5, v2(cp.x + 32, ry + 1), c.accent_text, row.keys);
                cv2.text(f.regular, 13, v2(cp.x + 158, ry), c.text_muted, row.desc);
                ry += 28;
            }
            const close_p = v2(cp.x + pw - 110, cp.y + ph - 48);
            gui.igSetCursorScreenPos(close_p);
            if (gui.igInvisibleButton("##close_shortcuts", v2(86, 32), 0)) self.shortcuts_open = false;
            cv2.rect(close_p, v2(close_p.x + 86, close_p.y + 32), c.panel_hover, 8);
            cv2.text(f.medium, 13, v2(close_p.x + 26, close_p.y + 8), c.text, "Tutup");
        }
    }

    fn buildPalette(self: *App) void {
        const q = std.mem.indexOfScalar(u8, &self.palette_buf, 0) orelse self.palette_buf.len;
        const needle = self.palette_buf[0..q];
        self.palette_count = 0;

        const cmds = [_]struct { title: []const u8, icon: Icon, action: PaletteAction }{
            .{ .title = "Buat halaman baru", .icon = .square_plus, .action = .new_page },
            .{ .title = "Buka jurnal hari ini", .icon = .calendar_days, .action = .new_journal },
            .{ .title = "Buka Papan Tugas", .icon = .board, .action = .open_board },
            .{ .title = "Buka Sampah", .icon = .trash, .action = .open_trash },
            .{ .title = "Ganti tema terang / gelap", .icon = .sliders, .action = .toggle_theme },
            .{ .title = "Ekspor halaman ke Markdown", .icon = .export_file, .action = .export_markdown },
            .{ .title = "Periksa dan siapkan pembaruan", .icon = .rotate_right, .action = .check_updates },
            .{ .title = "Lihat pintasan keyboard", .icon = .keyboard, .action = .shortcuts },
        };
        for (cmds) |cmd| {
            if (model.fuzzyScore(needle, cmd.title) == null) continue;
            if (self.palette_count >= self.palette_items.len) break;
            const item = &self.palette_items[self.palette_count];
            const n = @min(cmd.title.len, item.title.len);
            @memcpy(item.title[0..n], cmd.title[0..n]);
            item.title_len = n;
            item.icon = cmd.icon;
            item.action = cmd.action;
            item.page_id = 0;
            self.palette_count += 1;
        }
        for (self.ws.pages.items) |p| {
            if (p.trashed) continue;
            if (model.fuzzyScore(needle, p.title) == null) continue;
            if (self.palette_count >= self.palette_items.len) break;
            const item = &self.palette_items[self.palette_count];
            const title = if (p.title.len == 0) "Tanpa judul" else p.title;
            const n = @min(title.len, item.title.len);
            @memcpy(item.title[0..n], title[0..n]);
            item.title_len = n;
            item.icon = p.icon;
            item.action = .open_document;
            item.page_id = p.id;
            self.palette_count += 1;
        }
        if (self.palette_index >= self.palette_count) self.palette_index = 0;
    }

    fn runPalette(self: *App, item: *const PaletteItem) void {
        if (self.editing_id != 0) self.commitEdit();
        switch (item.action) {
            .new_page => self.createPage("", .file, model.no_cover),
            .new_journal => self.findFirstJournal(),
            .open_board => self.view = .board,
            .open_trash => self.view = .trash,
            .open_document => self.openPage(item.page_id),
            .toggle_theme => self.setMode(if (self.mode == .dark) .light else .dark),
            .export_markdown => self.exportMarkdown(),
            .check_updates => self.stageUpdate(),
            .shortcuts => self.shortcuts_open = true,
        }
    }

    fn renderToast(self: *App, vp: [*c]gui.ImGuiViewport) void {
        const t = gui.igGetTime();
        if (t > self.toast_until) return;
        const c = self.colors();
        const f = self.fonts;
        const msg_len = std.mem.indexOfScalar(u8, &self.toast_buf, 0) orelse self.toast_buf.len;
        const msg = self.toast_buf[0..msg_len];
        if (msg.len == 0) return;
        const fg = gui.igGetForegroundDrawList_ViewportPtr(vp);
        const cv = draw.Canvas{ .dl = fg };
        const w = draw.measure(f.medium, 13.5, msg, 0).x + 56;
        const p = v2(vp.*.WorkPos.x + vp.*.WorkSize.x - w - 24, vp.*.WorkPos.y + vp.*.WorkSize.y - 60);
        cv.rect(v2(p.x, p.y + 3), v2(p.x + w, p.y + 43), c.shadow, 10);
        cv.rect(p, v2(p.x + w, p.y + 40), c.panel, 10);
        cv.outline(p, v2(p.x + w, p.y + 40), c.border, 10, 1);
        cv.iconAt(f.regular, 14, v2(p.x + 16, p.y + 13), c.success, .circle_check);
        cv.text(f.medium, 13.5, v2(p.x + 40, p.y + 11), c.text, msg);
    }
};
