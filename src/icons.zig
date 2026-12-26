//! Icon table for Vinote. Glyphs come from Font Awesome 6 Free Solid
//! (assets/fonts/fa-solid-900.ttf, SIL OFL 1.1 / CC BY 4.0).
const std = @import("std");

pub const Icon = enum(u8) {
    // ---- page icons (offered in the icon picker) ----
    file,
    bulb,
    rocket,
    book,
    code,
    heart,
    star,
    flag,
    compass,
    pen,
    chart,
    globe,
    calendar,
    coffee,
    music,
    leaf,
    sun,
    moon,
    flame,
    check,
    // ---- interface icons ----
    plus,
    search,
    board,
    trash,
    xmark,
    bars,
    ellipsis,
    ellipsis_v,
    grip,
    arrow_up,
    arrow_down,
    arrow_right,
    arrow_left,
    chevron_down,
    chevron_right,
    chevron_up,
    circle_check,
    circle_half,
    spinner,
    copy,
    export_file,
    quote,
    list_ul,
    list_ol,
    square_check,
    paragraph,
    heading,
    minus,
    keyboard,
    circle_info,
    clock,
    inbox,
    layer_group,
    pen_to_square,
    square_plus,
    wand,
    circle_question,
    folder,
    sliders,
    rotate_left,
    rotate_right,
    file_lines,
    calendar_days,
    check_double,
    thumbtack,
    link,
    circle_plus,
    circle_caret_right,
};

const glyphs = [_]u21{
    // page icons
    0xf15b, // file
    0xf0eb, // bulb
    0xf135, // rocket
    0xf02d, // book
    0xf121, // code
    0xf004, // heart
    0xf005, // star
    0xf024, // flag
    0xf14e, // compass
    0xf304, // pen
    0xf201, // chart
    0xf0ac, // globe
    0xf133, // calendar
    0xf0f4, // coffee
    0xf001, // music
    0xf06c, // leaf
    0xf185, // sun
    0xf186, // moon
    0xf06d, // flame
    0xf00c, // check
    // interface icons
    0xf067, // plus
    0xf002, // search
    0xf0db, // board (table-columns)
    0xf1f8, // trash
    0xf00d, // xmark
    0xf0c9, // bars
    0xf141, // ellipsis
    0xf142, // ellipsis_v
    0xf58e, // grip
    0xf062, // arrow_up
    0xf063, // arrow_down
    0xf061, // arrow_right
    0xf060, // arrow_left
    0xf078, // chevron_down
    0xf054, // chevron_right
    0xf077, // chevron_up
    0xf058, // circle_check
    0xf042, // circle_half
    0xf110, // spinner
    0xf0c5, // copy
    0xf56e, // export_file
    0xf10d, // quote
    0xf0ca, // list_ul
    0xf0cb, // list_ol
    0xf14a, // square_check
    0xf1dd, // paragraph
    0xf1dc, // heading
    0xf068, // minus
    0xf11c, // keyboard
    0xf05a, // circle_info
    0xf017, // clock
    0xf01c, // inbox
    0xf5fd, // layer_group
    0xf044, // pen_to_square
    0xf0fe, // square_plus
    0xf72b, // wand
    0xf059, // circle_question
    0xf07b, // folder
    0xf1de, // sliders
    0xf2ea, // rotate_left
    0xf2f9, // rotate_right
    0xf15c, // file_lines
    0xf073, // calendar_days
    0xf560, // check_double
    0xf08d, // thumbtack
    0xf0c1, // link
    0xf055, // circle_plus
    0xf0da, // circle_caret_right
};

const icon_names = [_][]const u8{
    "file",            "bulb",         "rocket",       "book",        "code",               "heart",        "star",
    "flag",            "compass",      "pen",          "chart",       "globe",              "calendar",     "coffee",
    "music",           "leaf",         "sun",          "moon",        "flame",              "check",        "plus",
    "search",          "board",        "trash",        "xmark",       "bars",               "ellipsis",     "ellipsis-v",
    "grip",            "arrow-up",     "arrow-down",   "arrow-right", "arrow-left",         "chevron-down", "chevron-right",
    "chevron-up",      "circle-check", "circle-half",  "spinner",     "copy",               "export-file",  "quote",
    "list-ul",         "list-ol",      "square-check", "paragraph",   "heading",            "minus",        "keyboard",
    "circle-info",     "clock",        "inbox",        "layer-group", "pen-to-square",      "square-plus",  "wand",
    "circle-question", "folder",       "sliders",      "rotate-left", "rotate-right",       "file-lines",   "calendar-days",
    "check-double",    "thumbtack",    "link",         "circle-plus", "circle-caret-right",
};

comptime {
    if (glyphs.len != icon_names.len or glyphs.len != @typeInfo(Icon).@"enum".field_names.len) {
        @compileError("icons.zig: glyphs, icon_names and Icon enum are out of sync");
    }
}

pub const page_icons = [_]Icon{
    .file,  .bulb,  .rocket,   .book,   .code,  .heart, .star, .flag, .compass, .pen,
    .chart, .globe, .calendar, .coffee, .music, .leaf,  .sun,  .moon, .flame,   .check,
};

pub fn glyph(icon: Icon) u21 {
    return glyphs[@backingInt(icon)];
}

pub fn name(icon: Icon) []const u8 {
    return icon_names[@backingInt(icon)];
}

pub fn fromName(s: []const u8) Icon {
    for (icon_names, 0..) |n, i| {
        if (std.mem.eql(u8, n, s)) return @fromBackingInt(@intCast(@as(u8, @intCast(i))));
    }
    return .file;
}

/// Encode a Unicode code point as UTF-8 into `buf`, returning the used slice.
pub fn encodeUtf8(cp: u21, buf: *[4]u8) []const u8 {
    if (cp < 0x80) {
        buf[0] = @intCast(cp);
        return buf[0..1];
    } else if (cp < 0x800) {
        buf[0] = @intCast(0xC0 | (cp >> 6));
        buf[1] = @intCast(0x80 | (cp & 0x3F));
        return buf[0..2];
    } else if (cp < 0x10000) {
        buf[0] = @intCast(0xE0 | (cp >> 12));
        buf[1] = @intCast(0x80 | ((cp >> 6) & 0x3F));
        buf[2] = @intCast(0x80 | (cp & 0x3F));
        return buf[0..3];
    } else {
        buf[0] = @intCast(0xF0 | (cp >> 18));
        buf[1] = @intCast(0x80 | ((cp >> 12) & 0x3F));
        buf[2] = @intCast(0x80 | ((cp >> 6) & 0x3F));
        buf[3] = @intCast(0x80 | (cp & 0x3F));
        return buf[0..4];
    }
}

pub fn utf8(icon: Icon, buf: *[4]u8) []const u8 {
    return encodeUtf8(glyph(icon), buf);
}

test "icons encode to utf8" {
    var buf: [4]u8 = undefined;
    const s = utf8(.plus, &buf);
    try std.testing.expectEqual(@as(usize, 3), s.len);
    try std.testing.expectEqual(Icon.bulb, fromName("bulb"));
    try std.testing.expectEqual(Icon.file, fromName("nope"));
}
