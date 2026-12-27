// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Minimal PNG encoder: 8-bit RGB, no interlace.  Compression uses the
//! standard library's deflate (std.compress.flate), so no C library is needed.
const std = @import("std");
const Allocator = std.mem.Allocator;
const flate = std.compress.flate;

fn putU32Be(out: *std.ArrayList(u8), gpa: Allocator, v: u32) !void {
    var b: [4]u8 = undefined;
    std.mem.writeInt(u32, &b, v, .big);
    try out.appendSlice(gpa, &b);
}

/// Append a chunk: length, type, data, CRC of type + data.
fn putChunk(out: *std.ArrayList(u8), gpa: Allocator, chunk_type: *const [4]u8, data: []const u8) !void {
    try putU32Be(out, gpa, @intCast(data.len));
    var crc = std.hash.Crc32.init();
    crc.update(chunk_type);
    crc.update(data);
    try out.appendSlice(gpa, chunk_type);
    try out.appendSlice(gpa, data);
    try putU32Be(out, gpa, crc.final());
}

fn levelOptions(level: u4) flate.Compress.Options {
    return switch (level) {
        0, 1 => .level_1,
        2 => .level_2,
        3 => .level_3,
        4 => .level_4,
        5 => .level_5,
        6 => .level_6,
        7 => .level_7,
        8 => .level_8,
        else => .level_9,
    };
}

/// Encode `width` x `height` pixels of packed RGB (3 bytes each, rows top to
/// bottom).  `level` is 1 (fast) to 9 (small).  The caller owns the result.
pub fn encodeRgb(gpa: Allocator, rgb: []const u8, width: u32, height: u32, level: u4) ![]u8 {
    // Filtered scanlines: each row starts with a filter byte.  Row 0 uses
    // "None", the others "Up" (difference with the row above), which makes
    // the flat areas typical of VGA output compress very well.
    const stride = @as(usize, width) * 3;
    const raw = try gpa.alloc(u8, height * (stride + 1));
    defer gpa.free(raw);
    for (0..height) |y| {
        const dst = raw[y * (stride + 1) ..][0 .. stride + 1];
        const row = rgb[y * stride ..][0..stride];
        if (y == 0) {
            dst[0] = 0;
            @memcpy(dst[1..], row);
        } else {
            dst[0] = 2;
            const above = rgb[(y - 1) * stride ..][0..stride];
            for (dst[1..], row, above) |*d, r, a| d.* = r -% a;
        }
    }

    // zlib stream for IDAT.  The compressor keeps ~224 KiB of tables, so it
    // lives on the heap rather than on the (thread) stack.
    var z: std.Io.Writer.Allocating = try .initCapacity(gpa, raw.len / 8 + 64);
    defer z.deinit();
    const window = try gpa.alloc(u8, flate.max_window_len);
    defer gpa.free(window);
    const comp = try gpa.create(flate.Compress);
    defer gpa.destroy(comp);
    comp.* = try flate.Compress.init(&z.writer, window, .zlib, levelOptions(level));
    try comp.writer.writeAll(raw);
    try comp.finish();
    const zdata = z.written();

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.ensureTotalCapacity(gpa, zdata.len + 64);
    try out.appendSlice(gpa, &.{ 0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n' });

    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], width, .big);
    std.mem.writeInt(u32, ihdr[4..8], height, .big);
    ihdr[8] = 8; // bits per channel
    ihdr[9] = 2; // colour type: RGB
    ihdr[10] = 0; // compression: deflate
    ihdr[11] = 0; // filter method
    ihdr[12] = 0; // no interlace
    try putChunk(&out, gpa, "IHDR", &ihdr);
    try putChunk(&out, gpa, "IDAT", zdata);
    try putChunk(&out, gpa, "IEND", "");
    return out.toOwnedSlice(gpa);
}
