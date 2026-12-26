//! Minimal PNG encoder used by Vinote's screenshot mode. It writes a valid
//! RGBA PNG using uncompressed (stored) DEFLATE blocks, so no external image
//! library is needed.
const std = @import("std");
const Allocator = std.mem.Allocator;

fn crc32(data: []const u8) u32 {
    var crc: u32 = 0xFFFFFFFF;
    for (data) |byte| {
        crc ^= byte;
        var k: u8 = 0;
        while (k < 8) : (k += 1) {
            const mask: u32 = @as(u32, 0) -% (crc & 1);
            crc = (crc >> 1) ^ (0xEDB88320 & mask);
        }
    }
    return ~crc;
}

fn adler32(data: []const u8) u32 {
    var a: u32 = 1;
    var b: u32 = 0;
    for (data) |byte| {
        a = (a + byte) % 65521;
        b = (b + a) % 65521;
    }
    return (b << 16) | a;
}

fn appendU32Be(out: *std.ArrayList(u8), gpa: Allocator, value: u32) !void {
    try out.append(gpa, @intCast((value >> 24) & 0xFF));
    try out.append(gpa, @intCast((value >> 16) & 0xFF));
    try out.append(gpa, @intCast((value >> 8) & 0xFF));
    try out.append(gpa, @intCast(value & 0xFF));
}

fn appendChunk(out: *std.ArrayList(u8), gpa: Allocator, chunk_type: *const [4]u8, data: []const u8) !void {
    try appendU32Be(out, gpa, @intCast(data.len));
    const start = out.items.len;
    try out.appendSlice(gpa, chunk_type);
    try out.appendSlice(gpa, data);
    const crc = crc32(out.items[start..]);
    try appendU32Be(out, gpa, crc);
}

/// Encode RGBA pixels (rows ordered bottom-up, matching glReadPixels) as PNG.
/// Caller owns the returned buffer.
pub fn encodeRgbaBottomUp(gpa: Allocator, width: u32, height: u32, pixels: []const u8) ![]u8 {
    const stride: usize = @as(usize, width) * 4;
    if (pixels.len < stride * height) return error.InvalidPixels;
    if (width == 0 or height == 0) return error.InvalidDimensions;

    // Build filtered scanlines (filter type 0 = None), flipping vertically.
    const raw_len = @as(usize, height) * (stride + 1);
    const raw = try gpa.alloc(u8, raw_len);
    defer gpa.free(raw);
    var y: u32 = 0;
    while (y < height) : (y += 1) {
        const src_row = @as(usize, height - 1 - y);
        const dst = @as(usize, y) * (stride + 1);
        raw[dst] = 0;
        @memcpy(raw[dst + 1 .. dst + 1 + stride], pixels[src_row * stride .. src_row * stride + stride]);
    }

    var zlib: std.ArrayList(u8) = .empty;
    defer zlib.deinit(gpa);
    // Zlib header: CMF=0x78 (deflate, 32K window), FLG=0x01 (no dict, fastest).
    try zlib.appendSlice(gpa, &.{ 0x78, 0x01 });

    const max_block = 65535;
    var offset: usize = 0;
    while (offset < raw.len) {
        const remaining = raw.len - offset;
        const chunk_len = @min(remaining, max_block);
        const is_final = offset + chunk_len >= raw.len;
        try zlib.append(gpa, if (is_final) 0x01 else 0x00);
        const len16: u16 = @intCast(chunk_len);
        const nlen16: u16 = ~len16;
        try zlib.append(gpa, @intCast(len16 & 0xFF));
        try zlib.append(gpa, @intCast(len16 >> 8));
        try zlib.append(gpa, @intCast(nlen16 & 0xFF));
        try zlib.append(gpa, @intCast(nlen16 >> 8));
        try zlib.appendSlice(gpa, raw[offset .. offset + chunk_len]);
        offset += chunk_len;
    }
    try appendU32Be(&zlib, gpa, adler32(raw));

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, &.{ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A });

    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], width, .big);
    std.mem.writeInt(u32, ihdr[4..8], height, .big);
    ihdr[8] = 8; // bit depth
    ihdr[9] = 6; // color type RGBA
    ihdr[10] = 0; // compression
    ihdr[11] = 0; // filter
    ihdr[12] = 0; // interlace
    try appendChunk(&out, gpa, "IHDR", &ihdr);
    try appendChunk(&out, gpa, "IDAT", zlib.items);
    try appendChunk(&out, gpa, "IEND", &.{});

    return out.toOwnedSlice(gpa);
}

test "png header and chunks" {
    const gpa = std.testing.allocator;
    const pixels = [_]u8{ 255, 0, 0, 255, 0, 255, 0, 255 };
    const png = try encodeRgbaBottomUp(gpa, 2, 1, &pixels);
    defer gpa.free(png);
    try std.testing.expectEqualSlices(u8, &[_]u8{ 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A }, png[0..8]);
    try std.testing.expectEqualSlices(u8, "IHDR", png[12..16]);
    try std.testing.expectEqual(@as(u32, 2), std.mem.readInt(u32, png[16..20], .big));
    try std.testing.expectEqual(@as(u32, 1), std.mem.readInt(u32, png[20..24], .big));
    try std.testing.expectEqual(crc32("IEND"), std.mem.readInt(u32, png[png.len - 4 ..], .big));
}
