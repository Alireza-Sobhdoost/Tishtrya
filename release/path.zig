// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Puts a folder on the PATH of the person, or takes it away again.  For our installer: its
//! own language cuts long texts, and a PATH that is cut would break other programs.
//!
//!     path.exe add|remove FOLDER [VALUE]      VALUE is another name than Path, for tests
const std = @import("std");
const w = std.unicode.utf8ToUtf16LeStringLiteral;

const Key = *anyopaque;
const current_user: Key = @ptrFromInt(@as(usize, @bitCast(@as(isize, @as(i32, @bitCast(@as(u32, 0x80000001)))))));
const read_and_write = 0x20019 | 0x20006;
const text_kind = 1;
const text_with_variables = 2;
extern "advapi32" fn RegOpenKeyExW(key: Key, name: [*:0]const u16, options: u32, access: u32, out: *Key) callconv(.winapi) i32;
extern "advapi32" fn RegQueryValueExW(key: Key, name: [*:0]const u16, reserved: ?*u32, kind: ?*u32, data: ?[*]u8, size: *u32) callconv(.winapi) i32;
extern "advapi32" fn RegSetValueExW(key: Key, name: [*:0]const u16, reserved: u32, kind: u32, data: [*]const u8, size: u32) callconv(.winapi) i32;
extern "user32" fn SendMessageTimeoutW(window: usize, message: u32, w: usize, l: [*:0]const u16, flags: u32, ms: u32, result: ?*usize) callconv(.winapi) isize;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 3) return 2;
    const add = std.mem.eql(u8, args[1], "add");
    if (!add and !std.mem.eql(u8, args[1], "remove")) return 2;
    const folder = try std.unicode.utf8ToUtf16LeAlloc(arena, args[2]);
    const name = try std.unicode.utf8ToUtf16LeAllocZ(arena, if (args.len > 3) args[3] else "Path");

    var key: Key = undefined;
    if (RegOpenKeyExW(current_user, w("Environment"), 0, read_and_write, &key) != 0) return 1;
    var kind: u32 = text_with_variables;
    var size: u32 = 0;
    var old: []const u16 = &.{};
    switch (RegQueryValueExW(key, name, null, &kind, null, &size)) {
        0 => {
            const room = try arena.alloc(u16, size / 2 + 1);
            size = @intCast(room.len * 2);
            if (RegQueryValueExW(key, name, null, &kind, @ptrCast(room.ptr), &size) != 0) return 1;
            old = std.mem.trimEnd(u16, room[0 .. size / 2], &.{0});
        },
        2 => {}, // there is none yet
        else => return 1,
    }
    // Something else than text: not ours to change.
    if (kind != text_kind and kind != text_with_variables) return 1;
    const new = try changed(arena, old, folder, add) orelse return 0;
    if (RegSetValueExW(key, name, 0, kind, @ptrCast(new.ptr), @intCast((new.len + 1) * 2)) != 0) return 1;
    // New terminals should know it without signing in again.
    _ = SendMessageTimeoutW(0xffff, 0x1a, 0, w("Environment"), 2, 2000, null);
    return 0;
}

/// Null if nothing changes.  All other folders stay exactly as they are.
fn changed(arena: std.mem.Allocator, old: []const u16, folder: []const u16, add: bool) !?[:0]const u16 {
    var new: std.ArrayList(u16) = .empty;
    var there = false;
    var parts = std.mem.splitScalar(u16, old, ';');
    var first = true;
    while (parts.next()) |x| {
        if (same(x, folder)) {
            there = true;
            continue;
        }
        if (!first) try new.append(arena, ';');
        first = false;
        try new.appendSlice(arena, x);
    }
    if (there == add) return null;
    if (add) {
        if (new.items.len != 0 and new.items[new.items.len - 1] != ';') try new.append(arena, ';');
        try new.appendSlice(arena, folder);
    }
    return try new.toOwnedSliceSentinel(arena, 0);
}

fn same(a: []const u16, b: []const u16) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (x != y and (x > 127 or y > 127 or std.ascii.toLower(@intCast(x)) != std.ascii.toLower(@intCast(y)))) return false;
    return true;
}

test changed {
    var memory: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer memory.deinit();
    const a = memory.allocator();
    const eq = std.testing.expectEqualSlices;
    try eq(u16, w("C:\\a;%X%\\b;C:\\T"), (try changed(a, w("C:\\a;%X%\\b"), w("C:\\T"), true)).?);
    try eq(u16, w("C:\\a;C:\\T"), (try changed(a, w("C:\\a;"), w("C:\\T"), true)).?);
    try eq(u16, w("C:\\T"), (try changed(a, w(""), w("C:\\T"), true)).?);
    try std.testing.expectEqual(null, try changed(a, w("C:\\a;c:\\t"), w("C:\\T"), true));
    try std.testing.expectEqual(null, try changed(a, w("C:\\a;"), w("C:\\T"), false));
    try eq(u16, w("C:\\a;;b"), (try changed(a, w("C:\\a;C:\\T;;b"), w("C:\\T"), false)).?);
}
