//! Vinote entry point: parses command line flags, opens the SQLite workspace,
//! creates an SDL2 + OpenGL3 + Dear ImGui window (via the C APIs) and runs
//! the immediate-mode UI loop. `--screenshot` renders headlessly to a PNG.
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const build_options = @import("BuildOptions");
const c = @import("c.zig");
const gui = c.imgui;
const sdl = c.sdl;
const sys = c.sys;
const ui = @import("ui.zig");
const db = @import("db.zig");
const model = @import("model.zig");
const theme = @import("theme.zig");
const png = @import("png.zig");
const updater = @import("update.zig");

const Help = "\nVinote — lokal-first workspace untuk catatan, dokumen, dan tugas\n" ++
    "\nPemakaian:\n" ++
    "  vinote [opsi]\n" ++
    "\nOpsi:\n" ++
    "  --db <path>         File SQLite (default: direktori data pengguna)\n" ++
    "  --theme <mode>      dark atau light (default: tersimpan / dark)\n" ++
    "  --view <view>       document, board, atau trash\n" ++
    "  --screenshot <png>  Render beberapa frame lalu simpan PNG dan keluar\n" ++
    "  --frames <n>        Jumlah frame untuk mode screenshot (default: 4)\n" ++
    "  --size <WxH>        Ukuran jendela, mis. 1440x900\n" ++
    "  --version           Tampilkan versi dan target build\n" ++
    "  --update            Unduh dan siapkan pembaruan stabil terbaru\n" ++
    "  --help              Tampilkan bantuan ini\n" ++
    "\nJuga mendukung environment VINOTE_DB dan XDG_DATA_HOME.\n";

const Options = struct {
    db_path: ?[]const u8 = null,
    theme: ?theme.Mode = null,
    view: ?ui.View = null,
    screenshot: ?[]const u8 = null,
    frames: u32 = 4,
    width: c_int = 1280,
    height: c_int = 800,
    version: bool = false,
    update: bool = false,
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);

    var opts = Options{};
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            std.debug.print("{s}", .{Help});
            return;
        } else if (std.mem.eql(u8, arg, "--version")) {
            opts.version = true;
        } else if (std.mem.eql(u8, arg, "--update")) {
            opts.update = true;
        } else if (std.mem.eql(u8, arg, "--db") and i + 1 < args.len) {
            i += 1;
            opts.db_path = args[i];
        } else if (std.mem.eql(u8, arg, "--theme") and i + 1 < args.len) {
            i += 1;
            if (std.mem.eql(u8, args[i], "light")) opts.theme = .light else if (std.mem.eql(u8, args[i], "dark")) opts.theme = .dark;
        } else if (std.mem.eql(u8, arg, "--view") and i + 1 < args.len) {
            i += 1;
            if (std.mem.eql(u8, args[i], "board")) opts.view = .board else if (std.mem.eql(u8, args[i], "trash")) opts.view = .trash else opts.view = .document;
        } else if (std.mem.eql(u8, arg, "--screenshot") and i + 1 < args.len) {
            i += 1;
            opts.screenshot = args[i];
        } else if (std.mem.eql(u8, arg, "--frames") and i + 1 < args.len) {
            i += 1;
            opts.frames = std.fmt.parseInt(u32, args[i], 10) catch 4;
        } else if (std.mem.eql(u8, arg, "--size") and i + 1 < args.len) {
            i += 1;
            if (std.mem.indexOfScalar(u8, args[i], 'x')) |sep| {
                opts.width = std.fmt.parseInt(c_int, args[i][0..sep], 10) catch 1280;
                opts.height = std.fmt.parseInt(c_int, args[i][sep + 1 ..], 10) catch 800;
            }
        }
    }
    if (opts.screenshot != null and opts.width == 1280 and opts.height == 800) {
        opts.width = 1440;
        opts.height = 900;
    }
    if (opts.version) {
        std.debug.print("Vinote {s} ({s}-{s})\n", .{
            build_options.version,
            @tagName(builtin.os.tag),
            @tagName(builtin.cpu.arch),
        });
        return;
    }

    const db_path = try resolveDbPath(gpa, init.environ_map, opts.db_path);
    defer gpa.free(db_path);
    if (std.fs.path.dirname(db_path)) |dir| {
        std.Io.Dir.cwd().createDirPath(io, dir) catch |err| {
            std.log.err("tidak bisa membuat direktori data '{s}': {}", .{ dir, err });
            return error.DataDir;
        };
    }
    const data_dir = std.fs.path.dirname(db_path) orelse ".";
    if (!opts.update and opts.screenshot == null) {
        if (try updater.launchStagedIfNewer(gpa, io, data_dir, build_options.version, args)) return;
    }
    if (opts.update) {
        const result = try updater.stageLatest(gpa, io, init.environ_map, data_dir, build_options.version);
        switch (result) {
            .up_to_date => |version| {
                defer gpa.free(version);
                std.debug.print("Vinote {s} sudah versi terbaru.\n", .{version});
            },
            .staged => |update| {
                defer gpa.free(update.version);
                defer gpa.free(update.executable_path);
                std.debug.print("Pembaruan {s} siap di {s}. Buka kembali Vinote untuk menerapkannya.\n", .{
                    update.version,
                    update.executable_path,
                });
            },
        }
        return;
    }

    var store = try db.Store.open(gpa, db_path);
    defer store.close();
    if (!store.isInitialized()) {
        var ws = model.Workspace.init(gpa);
        defer ws.deinit();
        try db.seedDemo(&ws, model.now());
        try store.save(&ws);
        store.markInitialized();
    }

    // --- SDL2 (C) ---
    if (sdl.SDL_Init(sdl.SDL_INIT_VIDEO | sdl.SDL_INIT_TIMER) != 0) {
        std.log.err("SDL_Init gagal: {s}", .{std.mem.span(sdl.SDL_GetError())});
        return error.SdlInit;
    }
    defer sdl.SDL_Quit();

    _ = sdl.SDL_GL_SetAttribute(sdl.SDL_GL_CONTEXT_FLAGS, 0);
    _ = sdl.SDL_GL_SetAttribute(sdl.SDL_GL_CONTEXT_PROFILE_MASK, sdl.SDL_GL_CONTEXT_PROFILE_CORE);
    _ = sdl.SDL_GL_SetAttribute(sdl.SDL_GL_CONTEXT_MAJOR_VERSION, 3);
    _ = sdl.SDL_GL_SetAttribute(sdl.SDL_GL_CONTEXT_MINOR_VERSION, 0);
    _ = sdl.SDL_GL_SetAttribute(sdl.SDL_GL_DOUBLEBUFFER, 1);
    _ = sdl.SDL_GL_SetAttribute(sdl.SDL_GL_MULTISAMPLEBUFFERS, 1);
    _ = sdl.SDL_GL_SetAttribute(sdl.SDL_GL_MULTISAMPLESAMPLES, 4);

    const window_flags = sdl.SDL_WINDOW_OPENGL | sdl.SDL_WINDOW_RESIZABLE | sdl.SDL_WINDOW_ALLOW_HIGHDPI;
    var window_opt = sdl.SDL_CreateWindow(
        "Vinote",
        sdl.SDL_WINDOWPOS_CENTERED,
        sdl.SDL_WINDOWPOS_CENTERED,
        opts.width,
        opts.height,
        window_flags,
    );
    if (window_opt == null) {
        _ = sdl.SDL_GL_SetAttribute(sdl.SDL_GL_MULTISAMPLEBUFFERS, 0);
        _ = sdl.SDL_GL_SetAttribute(sdl.SDL_GL_MULTISAMPLESAMPLES, 0);
        window_opt = sdl.SDL_CreateWindow(
            "Vinote",
            sdl.SDL_WINDOWPOS_CENTERED,
            sdl.SDL_WINDOWPOS_CENTERED,
            opts.width,
            opts.height,
            window_flags,
        );
    }
    const window = window_opt orelse {
        std.log.err("SDL_CreateWindow gagal: {s}", .{std.mem.span(sdl.SDL_GetError())});
        return error.SdlWindow;
    };
    defer sdl.SDL_DestroyWindow(window);
    sdl.SDL_SetWindowMinimumSize(window, 860, 560);

    const gl_context = sdl.SDL_GL_CreateContext(window) orelse {
        std.log.err("SDL_GL_CreateContext gagal: {s}", .{std.mem.span(sdl.SDL_GetError())});
        return error.SdlGl;
    };
    defer sdl.SDL_GL_DeleteContext(gl_context);
    _ = sdl.SDL_GL_MakeCurrent(window, gl_context);
    _ = sdl.SDL_GL_SetSwapInterval(1);

    // --- Dear ImGui (C++ via cimgui C API) ---
    const ctx = gui.igCreateContext(null) orelse return error.ImGuiContext;
    defer gui.igDestroyContext(ctx);
    _ = gui.ImGui_ImplSDL2_InitForOpenGL(@ptrCast(window), @ptrCast(gl_context));
    defer gui.ImGui_ImplSDL2_Shutdown();
    _ = gui.ImGui_ImplOpenGL3_Init("#version 130");
    defer gui.ImGui_ImplOpenGL3_Shutdown();

    const io_imgui = gui.igGetIO_Nil();
    io_imgui.*.IniFilename = null;
    const fonts = theme.loadFonts(io_imgui);

    var app = try ui.App.init(gpa, &store, io, fonts, init.environ_map);
    defer app.deinit();
    if (opts.theme) |m| app.mode = m;
    if (opts.view) |v| app.view = v;

    var running = true;
    var frame: u32 = 0;
    const max_frames: ?u32 = if (opts.screenshot != null) @max(opts.frames, 1) else null;

    while (running) {
        var event: sdl.SDL_Event = undefined;
        while (sdl.SDL_PollEvent(&event) != 0) {
            _ = gui.ImGui_ImplSDL2_ProcessEvent(@ptrCast(&event));
            if (event.type == sdl.SDL_QUIT) running = false;
            if (event.type == sdl.SDL_WINDOWEVENT and event.window.event == sdl.SDL_WINDOWEVENT_CLOSE) running = false;
        }

        gui.ImGui_ImplOpenGL3_NewFrame();
        gui.ImGui_ImplSDL2_NewFrame();
        gui.igNewFrame();

        app.render();

        gui.igRender();
        var w: c_int = 0;
        var h: c_int = 0;
        sdl.SDL_GL_GetDrawableSize(window, &w, &h);
        sys.glViewport(0, 0, w, h);
        const bg = theme.colors(app.mode).bg;
        sys.glClearColor(
            @as(f32, @floatFromInt((bg >> 16) & 0xFF)) / 255.0,
            @as(f32, @floatFromInt((bg >> 8) & 0xFF)) / 255.0,
            @as(f32, @floatFromInt(bg & 0xFF)) / 255.0,
            1.0,
        );
        sys.glClear(sys.GL_COLOR_BUFFER_BIT);
        gui.ImGui_ImplOpenGL3_RenderDrawData(gui.igGetDrawData());

        frame += 1;
        if (max_frames) |limit| {
            if (frame >= limit) {
                if (opts.screenshot) |path| {
                    try capturePng(gpa, io, w, h, path);
                }
                running = false;
            }
        }
        sdl.SDL_GL_SwapWindow(window);
    }

    app.flush();
}

fn resolveDbPath(gpa: Allocator, environ: *std.process.Environ.Map, override: ?[]const u8) ![:0]u8 {
    if (override) |p| return gpa.printSentinel("{s}", .{p}, 0);
    if (environ.get("VINOTE_DB")) |p| return gpa.printSentinel("{s}", .{p}, 0);
    if (environ.get("XDG_DATA_HOME")) |base| {
        return gpa.printSentinel("{s}/vinote/vinote.db", .{base}, 0);
    }
    if (environ.get("LOCALAPPDATA")) |base| {
        return gpa.printSentinel("{s}/Vinote/vinote.db", .{base}, 0);
    }
    if (environ.get("HOME")) |home| {
        return gpa.printSentinel("{s}/.local/share/vinote/vinote.db", .{home}, 0);
    }
    if (environ.get("USERPROFILE")) |home| {
        return gpa.printSentinel("{s}/AppData/Local/Vinote/vinote.db", .{home}, 0);
    }
    return gpa.printSentinel("vinote.db", .{}, 0);
}

fn capturePng(gpa: Allocator, io: std.Io, width: c_int, height: c_int, path: []const u8) !void {
    if (width <= 0 or height <= 0) return error.InvalidSize;
    const w: usize = @intCast(width);
    const h: usize = @intCast(height);
    const pixels = try gpa.alloc(u8, w * h * 4);
    defer gpa.free(pixels);
    sys.glPixelStorei(sys.GL_PACK_ALIGNMENT, 1);
    sys.glFinish();
    sys.glReadPixels(0, 0, width, height, sys.GL_RGBA, sys.GL_UNSIGNED_BYTE, pixels.ptr);
    const encoded = try png.encodeRgbaBottomUp(gpa, @intCast(w), @intCast(h), pixels);
    defer gpa.free(encoded);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = encoded });
    std.debug.print("screenshot: {s} ({d}x{d})\n", .{ path, w, h });
}
