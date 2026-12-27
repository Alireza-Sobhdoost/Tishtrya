// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! A virtual VGA monitor.  It sees only hsync, vsync and the colours, like a real
//! one, and turns them into pictures of 640 x 480.
//!
//!              ┌───────┬──────┬───────────────┬───────┐
//!   one line   │ hsync │ back │    visible    │ front │   800 pixels
//!              └───────┴──────┴───────────────┴───────┘
//!              96      48     640             16
//!
//! Lines form a frame in the same way: 2 + 33 + 480 + 10 = 525.
//!
//! How many clocks a pixel takes is measured: the time from one hsync to the next,
//! divided by 800.  Every pixel is read in its middle.
//!
//! Vsync may begin together with hsync, or with the visible part of a line.  Both
//! are common.  In the second case the first hsync comes late, and the picture is
//! one line earlier when counted from there.
//!
//! Some designs put the picture in another place, for example with front and back
//! porch swapped.  Monitors adjust to that, so this one does too: if something is
//! visible outside the window, the window moves there and stays there.
const std = @import("std");
const board = @import("board.zig");
const Engine = @import("engine.zig").Engine;

pub const width = 640;
pub const height = 480;
const line_pixels = 800;
const frame_lines = 525;
pub const standard_x = 96 + 48;
const standard_y = 2 + 33;

pub const Monitor = struct {
    /// Everything seen in this frame, also outside the visible part.  RGB.
    raster: []u8,
    /// The last complete picture, RGB, top line first.
    picture: []u8,
    pictures: u64 = 0,
    /// Where the visible part starts in the raster.
    x0: u32 = standard_x,
    y0: u32 = standard_y,
    /// Where it would start by the standard.
    expected_y: u32 = standard_y,
    /// Size of the last frame.
    lines: u32 = 0,
    frame_clocks: u64 = 0,

    /// Clocks since hsync began, and how many the last line took (0: unknown).
    since: u64 = 0,
    line_clocks: u64 = 0,
    seen_hsync: bool = false,
    /// Next pixel to read in this line.
    x: u32 = 0,
    /// Line in the frame; null until the first vsync.
    line: ?u32 = null,
    /// Clocks since the frame began.
    age: u64 = 0,
    checked_vsync: bool = false,
    /// Clocks since vsync began.
    vsync_age: u64 = 0,
    vsync_level: bool = true,
    // A sync that is already active at the start is not a beginning.
    hsync: bool = true,
    vsync: bool = true,

    pub fn init(arena: std.mem.Allocator) !Monitor {
        const m: Monitor = .{
            .raster = try arena.alloc(u8, line_pixels * frame_lines * 3),
            .picture = try arena.alloc(u8, width * height * 3),
        };
        @memset(m.raster, 0);
        @memset(m.picture, 0);
        return m;
    }

    /// Copies everything except the pixels.
    pub fn place(m: *Monitor, from: *const Monitor) void {
        const raster = m.raster;
        const picture = m.picture;
        m.* = from.*;
        m.raster = raster;
        m.picture = picture;
    }

    /// Copies the pixels too, not only where they are.
    pub fn copy(m: *Monitor, from: *const Monitor) void {
        m.place(from);
        @memcpy(m.raster, from.raster);
        @memcpy(m.picture, from.picture);
    }

    /// The pixel of the picture that is drawn next, or null outside the visible part.
    pub fn position(m: *const Monitor) ?[2]u32 {
        const line = m.line orelse return null;
        if (m.x < m.x0 or m.x >= m.x0 + width or line < m.y0 or line >= m.y0 + height) return null;
        return .{ m.x - m.x0, line - m.y0 };
    }

    /// Call once per clock.  `pins` has hsync(), vsync() and colour().  Returns
    /// true when `picture` is a new one.
    pub fn tick(m: *Monitor, pins: anytype) bool {
        const hsync = !pins.hsync(); // active low in this mode
        m.since += 1;
        m.age += 1;
        m.vsync_age += 1;
        const vsync = !pins.vsync();
        if (vsync and !m.vsync_level) m.vsync_age = 0;
        m.vsync_level = vsync;
        if (hsync and !m.hsync) {
            if (m.seen_hsync) m.line_clocks = m.since;
            m.seen_hsync = true;
            m.since = 0;
            m.x = 0;
            m.checked_vsync = false;
        }
        m.hsync = hsync;
        if (!m.seen_hsync) return false;
        if (m.line_clocks == 0) {
            // The first line only follows vsync, when hsync ends.
            if (hsync or m.checked_vsync) return false;
            m.checked_vsync = true;
            return m.startLine(vsync);
        }
        var complete = false;
        while (m.x < line_pixels and m.since >= m.middleOf(m.x)) : (m.x += 1) {
            if (m.x == 0) complete = m.startLine(vsync);
            const line = m.line orelse continue;
            if (line >= frame_lines) continue;
            m.raster[(line * line_pixels + m.x) * 3 ..][0..3].* = pins.colour();
        }
        return complete;
    }

    /// The clock in which the middle of a pixel falls.  If it falls exactly
    /// between two clocks, that is the first of them.
    fn middleOf(m: *const Monitor, x: u32) u64 {
        const parts = 2 * line_pixels;
        return (m.line_clocks * (2 * x + 1) + parts - 1) / parts - 1;
    }

    fn startLine(m: *Monitor, vsync: bool) bool {
        defer m.vsync = vsync;
        if (!vsync or m.vsync) {
            if (m.line) |*line| line.* += 1;
            return false;
        }
        const complete = m.line != null;
        if (m.line) |line| {
            m.lines = line + 1;
            m.frame_clocks = m.age;
            m.finish();
        }
        if (m.pictures == 0) {
            if (m.vsync_age * 2 > m.line_clocks and m.line_clocks != 0) m.expected_y = standard_y - 1;
            m.y0 = m.expected_y;
        }
        m.line = 0;
        m.age = 0;
        @memset(m.raster, 0);
        return complete;
    }

    fn finish(m: *Monitor) void {
        // The part of the raster that is not black
        var left: u32 = line_pixels;
        var right: u32 = 0;
        var top: u32 = frame_lines;
        var bottom: u32 = 0;
        for (0..frame_lines) |y| {
            const row = m.raster[y * line_pixels * 3 ..][0 .. line_pixels * 3];
            const first = std.mem.indexOfNone(u8, row, &.{0}) orelse continue;
            const last = std.mem.lastIndexOfNone(u8, row, &.{0}).?;
            left = @min(left, @as(u32, @intCast(first / 3)));
            right = @max(right, @as(u32, @intCast(last / 3)));
            top = @min(top, @as(u32, @intCast(y)));
            bottom = @intCast(y);
        }
        if (left <= right) {
            m.x0 = moved(m.x0, width, left, right);
            m.y0 = moved(m.y0, height, top, bottom);
        }
        for (0..height) |y| {
            const from = ((m.y0 + y) * line_pixels + m.x0) * 3;
            @memcpy(m.picture[y * width * 3 ..][0 .. width * 3], m.raster[from..][0 .. width * 3]);
        }
        m.pictures += 1;
    }

    pub fn isMoved(m: *const Monitor) bool {
        return m.x0 != standard_x or m.y0 != m.expected_y;
    }
    pub fn isStandard(m: *const Monitor) bool {
        return m.lines == frame_lines;
    }
};

/// Moves the window as little as possible so that everything visible is in it.
/// If that cannot be, it stays: then the design does not blank its colours.
fn moved(start: u32, size: u32, first: u32, last: u32) u32 {
    if (last - first >= size) return start;
    if (first < start) return first;
    if (last >= start + size) return last + 1 - size;
    return start;
}

/// The monitor's cable: reads the pins of a running design.
pub const Cable = struct {
    engine: *const Engine,
    pins: *const board.Screen,

    fn read(c: Cable, p: board.Pin) u64 {
        return (c.engine.get(p.port) & p.mask()) >> p.shift;
    }
    pub fn hsync(c: Cable) bool {
        return c.read(c.pins.hsync) != 0;
    }
    pub fn vsync(c: Cable) bool {
        return c.read(c.pins.vsync) != 0;
    }
    pub fn colour(c: Cable) [3]u8 {
        return .{ c.channel(c.pins.red), c.channel(c.pins.green), c.channel(c.pins.blue) };
    }
    fn channel(c: Cable, p: board.Pin) u8 {
        return toByte(c.read(p), p.width);
    }
};

/// Stretches a channel of 1 to 16 bits to the full range of 8 bits.
fn toByte(v: u64, bits: u32) u8 {
    if (bits >= 8) return @intCast(v >> @intCast(bits - 8));
    const most = (@as(u64, 1) << @intCast(bits)) - 1;
    return @intCast((v * 255 + most / 2) / most);
}

/// Draws a picture with its corner at (left, top) of the raster.
const TestSignal = struct {
    clock: u64 = 0,
    clocks_per_pixel: u64,
    left: u64,
    top: u64,
    /// Pixels that vsync begins before hsync.
    vsync_early: u64 = 0,
    black: bool = false,

    fn at(s: TestSignal) [2]u64 {
        const pixel = s.clock / s.clocks_per_pixel;
        return .{ pixel % line_pixels, pixel / line_pixels % frame_lines };
    }
    pub fn hsync(s: TestSignal) bool {
        return s.at()[0] >= 96;
    }
    pub fn vsync(s: TestSignal) bool {
        const pixel = s.clock / s.clocks_per_pixel + s.vsync_early;
        return pixel / line_pixels % frame_lines >= 2;
    }
    pub fn colour(s: TestSignal) [3]u8 {
        const x, const y = s.at();
        if (x < s.left or x >= s.left + width or y < s.top or y >= s.top + height or (s.black and y < s.top + 9)) return .{ 0, 0, 0 };
        return expected(x - s.left, y - s.top);
    }
    fn expected(x: u64, y: u64) [3]u8 {
        return .{ @truncate(x), @truncate(y), @intCast(1 + x / 256 + y / 256 * 4) };
    }
};

test "every pixel is in its place" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    // The standard place, both porches swapped, and one clock per pixel.
    for ([_][3]u64{ .{ 2, 144, 35 }, .{ 2, 112, 12 }, .{ 1, 144, 35 }, .{ 3, 160, 45 } }) |c| {
        _ = arena.reset(.retain_capacity);
        var m = try Monitor.init(arena.allocator());
        var s: TestSignal = .{ .clocks_per_pixel = c[0], .left = c[1], .top = c[2] };
        const frame = line_pixels * frame_lines * c[0];
        while (s.clock < 2 * frame + 5000) : (s.clock += 1) _ = m.tick(s);
        // The run begins inside a vsync, so the first frame does not count.
        try std.testing.expectEqual(1, m.pictures);
        try std.testing.expectEqual(frame, m.frame_clocks);
        try std.testing.expect(m.isStandard());
        try std.testing.expectEqual(c[1] != 144, m.isMoved());
        for (0..height) |y| for (0..width) |x|
            try std.testing.expectEqual(TestSignal.expected(x, y), m.picture[(y * width + x) * 3 ..][0..3].*);
    }
}

test "vsync in the middle of a line" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var m = try Monitor.init(arena.allocator());
    // The upper lines are black, so only the syncs tell where they are.
    var s: TestSignal = .{ .clocks_per_pixel = 2, .left = 144, .top = 34, .vsync_early = 656, .black = true };
    while (s.clock < 4 * line_pixels * frame_lines + 5000) : (s.clock += 1) _ = m.tick(s);
    try std.testing.expectEqual(1, m.pictures);
    try std.testing.expect(!m.isMoved());
    try std.testing.expectEqual([3]u8{ 0, 0, 0 }, m.picture[8 * width * 3 ..][0..3].*);
    try std.testing.expectEqual(TestSignal.expected(5, 9), m.picture[(9 * width + 5) * 3 ..][0..3].*);
}

test "the window moves only if it helps" {
    try std.testing.expectEqual(144, moved(144, 640, 200, 300));
    try std.testing.expectEqual(112, moved(144, 640, 112, 300));
    try std.testing.expectEqual(160, moved(144, 640, 200, 799));
    try std.testing.expectEqual(144, moved(144, 640, 0, 799));
}

test "colours use the full range" {
    try std.testing.expectEqual(255, toByte(1, 1));
    try std.testing.expectEqual(0x22, toByte(2, 4));
    try std.testing.expectEqual(255, toByte(15, 4));
    try std.testing.expectEqual(0xab, toByte(0xab, 8));
    try std.testing.expectEqual(0xff, toByte(1023, 10));
}
