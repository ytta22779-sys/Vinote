//! Visual design tokens for Vinote: palettes, cover gradients, embedded
//! fonts (Inter + JetBrains Mono + Font Awesome merged in) and Dear ImGui
//! style setup.
const std = @import("std");
const gui = @import("c.zig").imgui;
const draw = @import("draw.zig");
const font_assets = @import("FontAssets");
const rgb = draw.rgb;
const rgba = draw.rgba;

pub const Mode = enum { dark, light };

pub const Colors = struct {
    bg: u32,
    sidebar: u32,
    panel: u32,
    panel_hover: u32,
    panel_active: u32,
    border: u32,
    border_soft: u32,
    text: u32,
    text_muted: u32,
    text_faint: u32,
    accent: u32,
    accent_hover: u32,
    accent_text: u32,
    accent_soft: u32,
    accent_soft_hover: u32,
    danger: u32,
    danger_soft: u32,
    success: u32,
    success_soft: u32,
    warning: u32,
    warning_soft: u32,
    code_bg: u32,
    input_bg: u32,
    on_accent: u32,
    scrim: u32,
    shadow: u32,
    card_shadow: u32,
    hover_ghost: u32,
    is_dark: bool,
};

pub const dark = Colors{
    .bg = rgb(0x111216),
    .sidebar = rgb(0x16171C),
    .panel = rgb(0x1D1F26),
    .panel_hover = rgb(0x252832),
    .panel_active = rgb(0x2D3140),
    .border = rgb(0x2B2E39),
    .border_soft = rgb(0x21242C),
    .text = rgb(0xECEEF3),
    .text_muted = rgb(0x9CA3B3),
    .text_faint = rgb(0x6C7385),
    .accent = rgb(0x7C6AF7),
    .accent_hover = rgb(0x8F80FA),
    .accent_text = rgb(0xC9C1FF),
    .accent_soft = rgba(0x7C6AF7, 0.16),
    .accent_soft_hover = rgba(0x7C6AF7, 0.26),
    .danger = rgb(0xF26B6B),
    .danger_soft = rgba(0xF26B6B, 0.14),
    .success = rgb(0x4CC38A),
    .success_soft = rgba(0x4CC38A, 0.14),
    .warning = rgb(0xEAB459),
    .warning_soft = rgba(0xEAB459, 0.14),
    .code_bg = rgb(0x0C0D11),
    .input_bg = rgb(0x1B1D24),
    .on_accent = rgb(0xFFFFFF),
    .scrim = rgba(0x05060A, 0.64),
    .shadow = rgba(0x000000, 0.45),
    .card_shadow = rgba(0x000000, 0.32),
    .hover_ghost = rgba(0xFFFFFF, 0.035),
    .is_dark = true,
};

pub const light = Colors{
    .bg = rgb(0xFAFAFC),
    .sidebar = rgb(0xF3F4F7),
    .panel = rgb(0xFFFFFF),
    .panel_hover = rgb(0xE9EBF1),
    .panel_active = rgb(0xE1E4EE),
    .border = rgb(0xDDE0E8),
    .border_soft = rgb(0xEAECF1),
    .text = rgb(0x1B1D24),
    .text_muted = rgb(0x5E6575),
    .text_faint = rgb(0x8E95A6),
    .accent = rgb(0x6254E8),
    .accent_hover = rgb(0x5546D8),
    .accent_text = rgb(0x4B3FD0),
    .accent_soft = rgba(0x6254E8, 0.10),
    .accent_soft_hover = rgba(0x6254E8, 0.17),
    .danger = rgb(0xD9534F),
    .danger_soft = rgba(0xD9534F, 0.10),
    .success = rgb(0x1F9D6B),
    .success_soft = rgba(0x1F9D6B, 0.12),
    .warning = rgb(0xB97A14),
    .warning_soft = rgba(0xB97A14, 0.12),
    .code_bg = rgb(0xF1F3F8),
    .input_bg = rgb(0xFFFFFF),
    .on_accent = rgb(0xFFFFFF),
    .scrim = rgba(0x1B1D24, 0.36),
    .shadow = rgba(0x1B1D24, 0.16),
    .card_shadow = rgba(0x1B1D24, 0.10),
    .hover_ghost = rgba(0x1B1D24, 0.035),
    .is_dark = false,
};

pub fn colors(mode: Mode) Colors {
    return if (mode == .dark) dark else light;
}

pub const Cover = struct {
    name: []const u8,
    left: u32,
    right: u32,
};

pub const covers = [_]Cover{
    .{ .name = "Aurora", .left = 0x6A5AF9, .right = 0xC264F5 },
    .{ .name = "Sunset", .left = 0xFB7B5A, .right = 0xD6336C },
    .{ .name = "Ocean", .left = 0x1FB6D6, .right = 0x2563EB },
    .{ .name = "Forest", .left = 0x2BC48A, .right = 0x0E8F7E },
    .{ .name = "Ember", .left = 0xF7A84B, .right = 0xE0506B },
    .{ .name = "Midnight", .left = 0x64748B, .right = 0x4338CA },
};

pub const Fonts = struct {
    regular: [*c]gui.ImFont,
    medium: [*c]gui.ImFont,
    semibold: [*c]gui.ImFont,
    bold: [*c]gui.ImFont,
    mono: [*c]gui.ImFont,
};

fn addSource(atlas: [*c]gui.ImFontAtlas, data: []const u8, merge: bool, size_px: f32) [*c]gui.ImFont {
    const cfg = gui.ImFontConfig_ImFontConfig();
    defer gui.ImFontConfig_destroy(cfg);
    cfg.*.FontDataOwnedByAtlas = false;
    cfg.*.MergeMode = merge;
    cfg.*.SizePixels = size_px;
    cfg.*.RasterizerDensity = 1.0;
    const ptr: ?*anyopaque = @ptrCast(@constCast(data.ptr));
    return gui.ImFontAtlas_AddFontFromMemoryTTF(atlas, ptr, @intCast(data.len), size_px, cfg, null);
}

fn addFamily(atlas: [*c]gui.ImFontAtlas, data: []const u8) [*c]gui.ImFont {
    const font = addSource(atlas, data, false, 16.0);
    _ = addSource(atlas, font_assets.font_awesome, true, 0.0);
    return font;
}

/// Register the embedded fonts on the ImGui atlas. Must be called once after
/// the ImGui context has been created and before the first frame.
pub fn loadFonts(io: [*c]gui.ImGuiIO) Fonts {
    const atlas = io.*.Fonts;
    const regular = addFamily(atlas, font_assets.inter_regular);
    const medium = addFamily(atlas, font_assets.inter_medium);
    const semibold = addFamily(atlas, font_assets.inter_semibold);
    const bold = addFamily(atlas, font_assets.inter_bold);
    const mono = addSource(atlas, font_assets.jetbrains_mono, false, 14.0);

    if (regular == null) {
        // Should never happen with the embedded fonts, but never leave the
        // app without a usable font.
        const fallback = gui.ImFontAtlas_AddFontDefault(atlas, null);
        return .{
            .regular = fallback,
            .medium = fallback,
            .semibold = fallback,
            .bold = fallback,
            .mono = fallback,
        };
    }
    return .{
        .regular = regular,
        .medium = if (medium != null) medium else regular,
        .semibold = if (semibold != null) semibold else regular,
        .bold = if (bold != null) bold else regular,
        .mono = if (mono != null) mono else regular,
    };
}

fn setCol(idx: c_int, col: u32) void {
    const st = gui.igGetStyle();
    st.*.Colors[@intCast(idx)] = draw.toV4(col);
}

/// Configure ImGui's global style for the selected palette. Called every frame
/// so switching between dark and light mode is instantaneous.
pub fn applyStyle(mode: Mode) void {
    const c = colors(mode);
    const st = gui.igGetStyle();

    st.*.WindowPadding = draw.v2(0, 0);
    st.*.WindowRounding = 0.0;
    st.*.WindowBorderSize = 0.0;
    st.*.ChildRounding = 0.0;
    st.*.ChildBorderSize = 0.0;
    st.*.PopupRounding = 12.0;
    st.*.PopupBorderSize = 1.0;
    st.*.FrameRounding = 8.0;
    st.*.FrameBorderSize = 0.0;
    st.*.FramePadding = draw.v2(10, 6);
    st.*.ItemSpacing = draw.v2(8, 6);
    st.*.ItemInnerSpacing = draw.v2(6, 4);
    st.*.CellPadding = draw.v2(8, 6);
    st.*.IndentSpacing = 18.0;
    st.*.ScrollbarSize = 10.0;
    st.*.ScrollbarRounding = 8.0;
    st.*.GrabRounding = 8.0;
    st.*.GrabMinSize = 20.0;
    st.*.TabRounding = 8.0;
    st.*.ButtonTextAlign = draw.v2(0.5, 0.5);
    st.*.SelectableTextAlign = draw.v2(0.0, 0.5);
    st.*.AntiAliasedLines = true;
    st.*.AntiAliasedFill = true;
    st.*.CurveTessellationMaxError = 0.35;
    st.*.FontSizeBase = 16.0;
    st.*.FontScaleMain = 1.0;
    st.*.InputTextCursorSize = 1.6;

    setCol(gui.ImGuiCol_Text, c.text);
    setCol(gui.ImGuiCol_TextDisabled, c.text_faint);
    setCol(gui.ImGuiCol_WindowBg, c.bg);
    setCol(gui.ImGuiCol_ChildBg, 0x00000000);
    setCol(gui.ImGuiCol_PopupBg, c.panel);
    setCol(gui.ImGuiCol_Border, c.border);
    setCol(gui.ImGuiCol_BorderShadow, 0x00000000);
    setCol(gui.ImGuiCol_FrameBg, c.panel);
    setCol(gui.ImGuiCol_FrameBgHovered, c.panel_hover);
    setCol(gui.ImGuiCol_FrameBgActive, c.panel_hover);
    setCol(gui.ImGuiCol_TitleBg, c.sidebar);
    setCol(gui.ImGuiCol_TitleBgActive, c.sidebar);
    setCol(gui.ImGuiCol_MenuBarBg, c.panel);
    setCol(gui.ImGuiCol_ScrollbarBg, 0x00000000);
    setCol(gui.ImGuiCol_ScrollbarGrab, rgba(0x8C93A5, 0.28));
    setCol(gui.ImGuiCol_ScrollbarGrabHovered, rgba(0x8C93A5, 0.45));
    setCol(gui.ImGuiCol_ScrollbarGrabActive, rgba(0x8C93A5, 0.60));
    setCol(gui.ImGuiCol_CheckMark, c.accent);
    setCol(gui.ImGuiCol_SliderGrab, c.accent);
    setCol(gui.ImGuiCol_SliderGrabActive, c.accent_hover);
    setCol(gui.ImGuiCol_Button, c.panel_hover);
    setCol(gui.ImGuiCol_ButtonHovered, c.panel_active);
    setCol(gui.ImGuiCol_ButtonActive, c.panel_active);
    setCol(gui.ImGuiCol_Header, c.panel_hover);
    setCol(gui.ImGuiCol_HeaderHovered, c.panel_hover);
    setCol(gui.ImGuiCol_HeaderActive, c.panel_active);
    setCol(gui.ImGuiCol_Separator, c.border);
    setCol(gui.ImGuiCol_SeparatorHovered, c.accent);
    setCol(gui.ImGuiCol_SeparatorActive, c.accent);
    setCol(gui.ImGuiCol_ResizeGrip, 0x00000000);
    setCol(gui.ImGuiCol_ResizeGripHovered, c.accent);
    setCol(gui.ImGuiCol_ResizeGripActive, c.accent);
    setCol(gui.ImGuiCol_InputTextCursor, c.accent);
    setCol(gui.ImGuiCol_TableHeaderBg, c.panel);
    setCol(gui.ImGuiCol_TableBorderStrong, c.border);
    setCol(gui.ImGuiCol_TableBorderLight, c.border_soft);
    setCol(gui.ImGuiCol_TableRowBg, 0x00000000);
    setCol(gui.ImGuiCol_TableRowBgAlt, c.hover_ghost);
    setCol(gui.ImGuiCol_TextSelectedBg, c.accent_soft_hover);
    setCol(gui.ImGuiCol_DragDropTarget, c.accent);
    setCol(gui.ImGuiCol_NavCursor, c.accent);
    setCol(gui.ImGuiCol_ModalWindowDimBg, c.scrim);
}

// ---------------------------------------------------------------------------
// ImGui style push helpers (used around standard widgets like InputText)
// ---------------------------------------------------------------------------

pub fn pushStyleColor(idx: c_int, col: u32) void {
    gui.igPushStyleColor_Vec4(idx, draw.toV4(col));
}

pub fn pushStyleVarFloat(idx: c_int, value: f32) void {
    gui.igPushStyleVar_Float(idx, value);
}

pub fn pushStyleVarVec2(idx: c_int, x: f32, y: f32) void {
    gui.igPushStyleVar_Vec2(idx, draw.v2(x, y));
}

test "palettes are complete" {
    inline for (.{ dark, light }) |p| {
        try std.testing.expect(p.text != p.bg);
        try std.testing.expect(p.accent != 0);
    }
}
