// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! What differs between operating systems and Zig's own library does not hide.
const std = @import("std");
const builtin = @import("builtin");
/// Of Tishtrya, from build.zig.zon.
pub const version = @import("facts").version;

const windows = builtin.os.tag == .windows;

const win = struct {
    extern "kernel32" fn LoadLibraryA(name: [*:0]const u8) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GetProcAddress(library: *anyopaque, name: [*:0]const u8) callconv(.winapi) ?*const anyopaque;
    extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
    extern "kernel32" fn MoveFileExW(from: [*:0]const u16, to: [*:0]const u16, flags: u32) callconv(.winapi) i32;
};

/// A library that is loaded while the program runs.  std.DynLib has none for Windows.
/// It is never unloaded.
pub const Library = struct {
    inner: if (windows) *anyopaque else std.DynLib,

    pub fn open(path: []const u8) !Library {
        if (!windows) return .{ .inner = try std.DynLib.open(path) };
        var buffer: [1024]u8 = undefined;
        const name = std.fmt.bufPrintZ(&buffer, "{s}", .{path}) catch return error.NameTooLong;
        return .{ .inner = win.LoadLibraryA(name) orelse return error.FileNotFound };
    }

    pub fn lookup(l: *Library, comptime T: type, name: [:0]const u8) ?T {
        if (!windows) return l.inner.lookup(T, name);
        return @ptrCast(@alignCast(win.GetProcAddress(l.inner, name) orelse return null));
    }
};

pub fn processId() u64 {
    return if (windows) win.GetCurrentProcessId() else @intCast(std.c.getpid());
}

/// Gives a file or folder another name, also a program that runs: std.Io.Dir.rename wants to
/// write to it, which Windows does not allow then.
pub fn rename(io: std.Io, arena: std.mem.Allocator, from: []const u8, to: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    if (!windows) return cwd.rename(from, cwd, to, io);
    const replace_existing = 1;
    const a = try std.unicode.wtf8ToWtf16LeAllocZ(arena, from);
    const b = try std.unicode.wtf8ToWtf16LeAllocZ(arena, to);
    if (win.MoveFileExW(a, b, replace_existing) == 0) return error.CannotMove;
}

/// The person's own folder.
pub fn home(environ: *const std.process.Environ.Map) []const u8 {
    return environ.get("HOME") orelse environ.get("USERPROFILE") orelse ".";
}

/// For std.process.spawn: Ctrl+C in this terminal does not end the other program.
pub const own_group: @FieldType(std.process.SpawnOptions, "pgid") = if (windows) null else 0;
