//! Tiny immediate-mode drawing toolkit on top of Dear ImGui's ImDrawList
//! and font API. Vinote draws most of its surfaces by hand so the layout can
//! feel like a modern note-taking app instead of default ImGui widgets.
const std = @import("std");
const gui = @import("c.zig").imgui;
const icons = @import("icons.zig");

pub const V2 = gui.ImVec2_c;
pub const V4 = gui.ImVec4_c;

pub fn v2(x: f32, y: f32) V2 {
    return .{ .x = x, .y = y };
}

pub fn v4(hex: u32, a: f32) V4 {
    const r: f32 = @as(f32, @floatFromInt((hex >> 16) & 0xFF)) / 255.0;
    const g: f32 = @as(f32, @floatFromInt((hex >> 8) & 0xFF)) / 255.0;
    const b: f32 = @as(f32, @floatFromInt(hex & 0xFF)) / 255.0;
    return .{ .x = r, .y = g, .z = b, .w = a };
}

fn hexChannel(hex: u32, shift: u5) f32 {
    return @as(f32, @floatFromInt((hex >> shift) & 0xFF)) / 255.0;
}

/// Pack 0xRRGGBB into Abgr32 (ImU32) with full alpha.
pub fn rgb(hex: u32) u32 {
    return 0xFF000000 | ((hex & 0xFF) << 16) | (hex & 0xFF00) | ((hex >> 16) & 0xFF);
}

pub fn rgba(hex: u32, alpha: f32) u32 {
    return withAlpha(rgb(hex), alpha);
}

/// Replace the alpha channel of an Abgr32 color.
pub fn withAlpha(col: u32, alpha: f32) u32 {
    const a: u32 = @intFromFloat(std.math.clamp(alpha, 0.0, 1.0) * 255.0 + 0.5);
    return (col & 0x00FFFFFF) | (a << 24);
}

/// Convert a packed Abgr32 color into an ImVec4 (for ImGui style colors).
pub fn toV4(col: u32) V4 {
    return .{
        .x = @as(f32, @floatFromInt(col & 0xFF)) / 255.0,
        .y = @as(f32, @floatFromInt((col >> 8) & 0xFF)) / 255.0,
        .z = @as(f32, @floatFromInt((col >> 16) & 0xFF)) / 255.0,
        .w = @as(f32, @floatFromInt((col >> 24) & 0xFF)) / 255.0,
    };
}

pub fn alphaOf(col: u32) f32 {
    return @as(f32, @floatFromInt((col >> 24) & 0xFF)) / 255.0;
}

pub fn setAlpha(col: u32, a: f32) u32 {
    return (col & 0x00FFFFFF) | (@as(u32, @intFromFloat(std.math.clamp(a, 0.0, 1.0) * 255.0 + 0.5)) << 24);
}

/// Linear blend between two colors (Abgr32). Alpha is interpolated as well.
pub fn mixColor(a: u32, b: u32, t_in: f32) u32 {
    const t = std.math.clamp(t_in, 0.0, 1.0);
    if (t <= 0.0) return a;
    if (t >= 1.0) return b;
    var out: u32 = 0;
    var shift: u5 = 0;
    while (shift < 32) : (shift += 8) {
        const ca: f32 = @floatFromInt((a >> shift) & 0xFF);
        const cb: f32 = @floatFromInt((b >> shift) & 0xFF);
        const v: u32 = @intFromFloat(ca + (cb - ca) * t + 0.5);
        out |= (v & 0xFF) << shift;
    }
    return out;
}

pub fn mixHex(a: u32, b: u32, t: f32) u32 {
    const ta = std.math.clamp(t, 0.0, 1.0);
    const ar: f32 = hexChannel(a, 16);
    const ag: f32 = hexChannel(a, 8);
    const ab: f32 = hexChannel(a, 0);
    const br: f32 = hexChannel(b, 16);
    const bg: f32 = hexChannel(b, 8);
    const bb: f32 = hexChannel(b, 0);
    const r: u32 = @intFromFloat((ar + (br - ar) * ta) * 255.0 + 0.5);
    const g: u32 = @intFromFloat((ag + (bg - ag) * ta) * 255.0 + 0.5);
    const bl: u32 = @intFromFloat((ab + (bb - ab) * ta) * 255.0 + 0.5);
    return (r << 16) | (g << 8) | bl;
}

pub fn lerp(a: f32, b: f32, t: f32) f32 {
    return a + (b - a) * t;
}

/// Exponential smoothing that is independent of the frame rate.
pub fn approach(current: f32, target: f32, dt: f32, speed: f32) f32 {
    const k = 1.0 - @exp(-speed * @max(dt, 0.0001));
    var next = current + (target - current) * k;
    if (@abs(target - next) < 0.001) next = target;
    return next;
}

pub const Canvas = struct {
    dl: [*c]gui.ImDrawList,

    pub fn fromWindow() Canvas {
        return .{ .dl = gui.igGetWindowDrawList() };
    }

    pub fn rect(self: Canvas, min: V2, max: V2, col: u32, rounding: f32) void {
        if (max.x <= min.x or max.y <= min.y) return;
        gui.ImDrawList_AddRectFilled(self.dl, min, max, col, rounding, gui.ImDrawFlags_RoundAll);
    }

    pub fn rectFlags(self: Canvas, min: V2, max: V2, col: u32, rounding: f32, flags: gui.ImDrawFlags) void {
        if (max.x <= min.x or max.y <= min.y) return;
        gui.ImDrawList_AddRectFilled(self.dl, min, max, col, rounding, flags);
    }

    pub fn outline(self: Canvas, min: V2, max: V2, col: u32, rounding: f32, thickness: f32) void {
        if (max.x <= min.x or max.y <= min.y) return;
        gui.ImDrawList_AddRect(self.dl, min, max, col, rounding, thickness, gui.ImDrawFlags_RoundAll);
    }

    pub fn line(self: Canvas, p1: V2, p2: V2, col: u32, thickness: f32) void {
        gui.ImDrawList_AddLine(self.dl, p1, p2, col, thickness, gui.ImDrawFlags_None);
    }

    pub fn circle(self: Canvas, center: V2, radius: f32, col: u32, thickness: f32) void {
        gui.ImDrawList_AddCircle(self.dl, center, radius, col, 0, thickness, gui.ImDrawFlags_None);
    }

    pub fn circleFilled(self: Canvas, center: V2, radius: f32, col: u32) void {
        gui.ImDrawList_AddCircleFilled(self.dl, center, radius, col, 0);
    }

    pub fn triangle(self: Canvas, a: V2, b: V2, c: V2, col: u32) void {
        gui.ImDrawList_AddTriangleFilled(self.dl, a, b, c, col);
    }

    pub fn gradientH(self: Canvas, min: V2, max: V2, left: u32, right: u32) void {
        if (max.x <= min.x or max.y <= min.y) return;
        gui.ImDrawList_AddRectFilledMultiColor(self.dl, min, max, left, right, right, left);
    }

    /// Rounded rectangle filled with a horizontal gradient. ImGui only offers
    /// square-cornered gradient rects, so the rounded caps are painted row by
    /// row following the corner circle.
    pub fn gradientRounded(self: Canvas, min: V2, max: V2, rounding_in: f32, left: u32, right: u32) void {
        const w = max.x - min.x;
        const h = max.y - min.y;
        if (w <= 0 or h <= 0) return;
        const r: f32 = @min(rounding_in, @min(w, h) * 0.5);
        if (r < 0.5) {
            self.gradientH(min, max, left, right);
            return;
        }
        // Base rounded shape in the left color keeps the corners nice.
        self.rect(min, max, left, r);
        // Middle band spans the full width between the corner regions.
        const mid_top = min.y + r;
        const mid_bot = max.y - r;
        if (mid_bot > mid_top) {
            self.gradientH(v2(min.x, mid_top), v2(max.x, mid_bot), left, right);
        }
        const rows: usize = @intFromFloat(@ceil(r));
        var i: usize = 0;
        while (i < rows) : (i += 1) {
            const y_off: f32 = @floatFromInt(i);
            const dy = r - (y_off + 0.5);
            const inset = r - @sqrt(@max(0.0, r * r - dy * dy));
            const x0 = min.x + inset;
            const x1 = max.x - inset;
            if (x1 <= x0) continue;
            const c0 = mixColor(left, right, (x0 - min.x) / w);
            const c1 = mixColor(left, right, (x1 - min.x) / w);
            const ty = min.y + y_off;
            self.gradientH(v2(x0, ty), v2(x1, ty + 1.0), c0, c1);
            const by = max.y - y_off - 1.0;
            self.gradientH(v2(x0, by), v2(x1, by + 1.0), c0, c1);
        }
    }

    pub fn text(self: Canvas, font: [*c]gui.ImFont, size: f32, pos: V2, col: u32, str: []const u8) void {
        if (str.len == 0) return;
        gui.ImDrawList_AddText_FontPtr(self.dl, font, size, pos, col, str.ptr, str.ptr + str.len, 0.0, null);
    }

    pub fn textWrap(self: Canvas, font: [*c]gui.ImFont, size: f32, pos: V2, col: u32, str: []const u8, wrap_width: f32) void {
        if (str.len == 0) return;
        gui.ImDrawList_AddText_FontPtr(self.dl, font, size, pos, col, str.ptr, str.ptr + str.len, wrap_width, null);
    }

    /// Draw an icon glyph at the top-left of a square of side `box`.
    pub fn iconAt(self: Canvas, font: [*c]gui.ImFont, size: f32, pos: V2, col: u32, icon: icons.Icon) void {
        var buf: [4]u8 = undefined;
        const glyph = icons.utf8(icon, &buf);
        self.text(font, size, pos, col, glyph);
    }

    /// Draw an icon glyph visually centered around `center`.
    pub fn iconCentered(self: Canvas, font: [*c]gui.ImFont, size: f32, center: V2, col: u32, icon: icons.Icon) void {
        var buf: [4]u8 = undefined;
        const glyph = icons.utf8(icon, &buf);
        const m = measure(font, size, glyph, 0);
        self.text(font, size, v2(center.x - m.x * 0.5, center.y - m.y * 0.5), col, glyph);
    }

    pub fn strokeLine(self: Canvas, from: V2, to: V2, col: u32, thickness: f32) void {
        self.line(from, to, col, thickness);
    }
};

pub fn pushFont(font: [*c]gui.ImFont, size: f32) void {
    gui.igPushFont(font, size);
}

pub fn popFont() void {
    gui.igPopFont();
}

/// Measure text using the given font/size. `wrap_width` <= 0 disables wrapping.
pub fn measure(font: [*c]gui.ImFont, size: f32, str: []const u8, wrap_width: f32) V2 {
    if (str.len == 0) return v2(0, lineHeight(font, size));
    pushFont(font, size);
    defer popFont();
    return gui.igCalcTextSize(str.ptr, str.ptr + str.len, false, @max(wrap_width, 0));
}

pub fn lineHeight(font: [*c]gui.ImFont, size: f32) f32 {
    _ = font;
    _ = size;
    // The natural line height of Inter at 16px is ~19.5px. ImGui's CalcTextSize
    // on a single character gives an exact value for the currently pushed font.
    return 20.0;
}

pub fn naturalLineHeight(font: [*c]gui.ImFont, size: f32) f32 {
    pushFont(font, size);
    defer popFont();
    return gui.igCalcTextSize("Ag", "Ag".ptr + 2, false, 0).y;
}

pub fn prevCodepointStart(s: []const u8, end_in: usize) usize {
    var i = end_in;
    while (i > 0) {
        i -= 1;
        if ((s[i] & 0xC0) != 0x80) return i;
    }
    return 0;
}

/// Truncate `str` with an ellipsis so it fits in `max_width` pixels.
pub fn elide(font: [*c]gui.ImFont, size: f32, str: []const u8, max_width: f32, buf: []u8) []const u8 {
    if (buf.len == 0) return "";
    if (str.len == 0) return "";
    if (max_width <= 0) return "";
    if (measure(font, size, str, 0).x <= max_width) return str;
    const ellipsis = "\u{2026}";
    const ell_w = measure(font, size, ellipsis, 0).x;
    if (max_width <= ell_w) return ellipsis;
    var end = str.len;
    while (end > 0) {
        end = prevCodepointStart(str, end);
        const w = measure(font, size, str[0..end], 0).x + ell_w;
        if (w <= max_width) {
            const copy_len = @min(end, buf.len);
            @memcpy(buf[0..copy_len], str[0..copy_len]);
            var out = copy_len;
            const e = @min(ellipsis.len, buf.len - out);
            @memcpy(buf[out .. out + e], ellipsis[0..e]);
            out += e;
            return buf[0..out];
        }
    }
    return ellipsis;
}

pub fn formatBuf(buf: []u8, comptime fmt: []const u8, args: anytype) []const u8 {
    const s = std.fmt.bufPrint(buf, fmt, args) catch return "";
    return s;
}

test "color packing and mixing" {
    try std.testing.expectEqual(@as(u32, 0xFF332211), rgb(0x112233));
    const m = mixColor(rgb(0x000000), rgb(0xFFFFFF), 0.5);
    try std.testing.expectEqual(@as(u32, 128), (m >> 16) & 0xFF);
    try std.testing.expectEqual(@as(u32, 128), (m >> 8) & 0xFF);
    try std.testing.expectEqual(@as(u32, 128), m & 0xFF);
    try std.testing.expectEqual(@as(u32, 0xFF112233), setAlpha(0x00112233, 1.0));
}
