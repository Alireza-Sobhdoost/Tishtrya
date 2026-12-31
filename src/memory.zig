// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Read-only snapshots of the arrays that survive synthesis. Read the stored
//! words, not the design's read ports: inspection does not move the clock,
//! change an address signal, or depend on a memory's read latency.
const std = @import("std");
const Engine = @import("engine.zig").Engine;
const Allocator = std.mem.Allocator;

pub const usual_count = 64;
pub const max_count = 128;

pub const Info = struct {
    name: []const u8,
    width: u32,
    size: u32,
    offset: u32,
    writable: bool,
};

pub const Request = struct {
    index: u32 = 0,
    address: ?u32 = null,
    count: u32 = usual_count,
};

pub const Page = struct {
    index: u32,
    first: u32,
    clock: u64,
    values: []const []const u8,
};

pub fn describe(arena: Allocator, e: *const Engine) ![]const Info {
    const list = try arena.alloc(Info, e.memories.len);
    for (list, e.memories) |*to, m| to.* = .{
        .name = m.name,
        .width = m.width,
        .size = m.size,
        .offset = m.offset,
        .writable = m.writable,
    };
    return list;
}

pub fn range(e: *const Engine, request: Request) error{ NoSuchMemory, AddressOutOfRange, InvalidCount }!struct { first: u32, count: u32 } {
    if (request.index >= e.memories.len) return error.NoSuchMemory;
    if (request.count == 0 or request.count > max_count) return error.InvalidCount;
    const m = e.memories[request.index];
    const first = request.address orelse m.offset;
    if (first < m.offset or first - m.offset >= m.size) return error.AddressOutOfRange;
    return .{ .first = first, .count = @min(request.count, m.size - (first - m.offset)) };
}

pub fn snapshot(arena: Allocator, e: *const Engine, clock: u64, request: Request) !Page {
    const span = try range(e, request);
    const m = e.memories[request.index];
    const digits = std.math.divCeil(u32, m.width, 4) catch unreachable;
    const strings = try arena.alloc([]const u8, span.count);
    errdefer arena.free(strings);
    const text = try arena.alloc(u8, @as(usize, digits) * span.count);
    const base = m.base + @as(usize, span.first - m.offset) * m.words;
    for (strings, 0..) |*to, i| {
        const word = text[i * digits ..][0..digits];
        const start = base + i * m.words;
        hex(word, e.values[start..][0..m.words], m.width);
        to.* = word;
    }
    return .{ .index = request.index, .first = span.first, .clock = clock, .values = strings };
}

/// The engine stores low limbs first; print the exact width, high nibble first.
fn hex(to: []u8, limbs: []const u64, width: u32) void {
    for (to, 0..) |*digit, i| {
        const bit = (to.len - 1 - i) * 4;
        const mask: u64 = (@as(u64, 1) << @intCast(@min(4, width - bit))) - 1;
        digit.* = "0123456789ABCDEF"[(limbs[bit / 64] >> @intCast(bit % 64)) & mask];
    }
}

test "memory page uses absolute addresses and preserves wide and partial hex words" {
    const memories = [_]@import("engine.zig").Memory{
        .{ .name = "unit.tags", .writable = true, .width = 13, .base = 1, .words = 1, .size = 2, .offset = 16, .readers = &.{} },
        .{ .name = "unit.lines", .writable = false, .width = 69, .base = 3, .words = 2, .size = 2, .offset = 0, .readers = &.{} },
    };
    var values = [_]u64{ 0xBAD, 0x83, 0xFFFF, 0xFEDCBA9876543210, 0xF5, 0x1234, 0 };
    var e: Engine = undefined;
    e.values = &values;
    e.memories = &memories;
    var scratch: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer scratch.deinit();
    const arena = scratch.allocator();
    const info = try describe(arena, &e);
    try std.testing.expectEqualStrings("unit.tags", info[0].name);
    try std.testing.expect(info[0].writable and !info[1].writable);
    const tags = try snapshot(arena, &e, 22, .{});
    try std.testing.expectEqual(22, tags.clock);
    try std.testing.expectEqual(16, tags.first);
    try std.testing.expectEqual(2, tags.values.len);
    try std.testing.expectEqualStrings("0083", tags.values[0]);
    try std.testing.expectEqualStrings("1FFF", tags.values[1]);
    const lines = try snapshot(arena, &e, 23, .{ .index = 1, .count = 2 });
    try std.testing.expectEqualStrings("15FEDCBA9876543210", lines.values[0]);
    try std.testing.expectEqualStrings("000000000000001234", lines.values[1]);
    try std.testing.expectError(error.NoSuchMemory, range(&e, .{ .index = 2 }));
    try std.testing.expectError(error.AddressOutOfRange, range(&e, .{ .address = 15 }));
    try std.testing.expectError(error.AddressOutOfRange, range(&e, .{ .address = 18 }));
    try std.testing.expectError(error.InvalidCount, range(&e, .{ .count = max_count + 1 }));
    const last = try snapshot(arena, &e, 0, .{ .address = 17 });
    try std.testing.expectEqual(17, last.first);
    try std.testing.expectEqual(1, last.values.len);
    try std.testing.expectEqualStrings("1FFF", last.values[0]);
}
