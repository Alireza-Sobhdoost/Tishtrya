// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Says what went wrong when the window cannot go on.  A program that begins with a double
//! click has no terminal, so without this it would just vanish.
//!
//! On Windows all messages also go to window.log in Tishtrya's own folder.
const std = @import("std");
const builtin = @import("builtin");
const Backend = @import("sdl-backend");
const tishtrya = @import("tishtrya");
const windows = builtin.os.tag == .windows;

const win = struct {
    const access_write = 0x40000000;
    const share_all = 7;
    const create_always = 2;
    const normal_file = 0x80;
    const standard_error: u32 = @bitCast(@as(i32, -12));
    extern "kernel32" fn CreateFileA(name: [*:0]const u8, access: u32, share: u32, security: ?*anyopaque, how: u32, flags: u32, template: ?*anyopaque) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn GetStdHandle(which: u32) callconv(.winapi) ?*anyopaque;
    extern "kernel32" fn SetStdHandle(which: u32, handle: ?*anyopaque) callconv(.winapi) i32;
    extern "kernel32" fn GetFileType(handle: ?*anyopaque) callconv(.winapi) u32;
    extern "user32" fn MessageBoxA(owner: ?*anyopaque, text: [*:0]const u8, title: [*:0]const u8, kind: u32) callconv(.winapi) i32;
};

/// Somebody is there to press OK.
var watched = false;
var log: []const u8 = "";

pub fn begin(io: std.Io, arena: std.mem.Allocator, environ: *const std.process.Environ.Map) void {
    watched = environ.get("SDL_VIDEODRIVER") == null;
    if (!windows) return;
    // Somebody already collects them, for example a test.
    if (win.GetStdHandle(win.standard_error)) |h| if (win.GetFileType(h) != 0) return;
    const place = tishtrya.project.Place.init(io, arena, environ) catch return;
    std.Io.Dir.cwd().createDirPath(io, place.home) catch return;
    const path = std.fs.path.joinZ(arena, &.{ place.home, "window.log" }) catch return;
    const file = win.CreateFileA(path, win.access_write, win.share_all, null, win.create_always, win.normal_file, null) orelse return;
    if (@intFromPtr(file) == std.math.maxInt(usize)) return;
    _ = win.SetStdHandle(win.standard_error, file);
    log = path;
    std.debug.print("Tishtrya {s}, {s}\n", .{ tishtrya.system.version, @tagName(builtin.cpu.arch) });
}

/// The window ends because of an error.
pub fn failed(e: anyerror) void {
    const why = std.mem.span(Backend.c.SDL_GetError());
    std.debug.print("the window cannot go on: {s} {s}\n", .{ @errorName(e), why });
    var buffer: [1000]u8 = undefined;
    const text = std.fmt.bufPrintZ(&buffer, "Tishtrya cannot go on: {s}\n{s}\n\n{s}{s}", .{ @errorName(e), why, if (log.len == 0) "" else "More is in ", log }) catch return;
    if (watched) _ = Backend.c.SDL_ShowSimpleMessageBox(Backend.c.SDL_MESSAGEBOX_ERROR, "Tishtrya", text, null);
}

/// The program found a mistake in itself.
pub fn panic(message: []const u8, address: ?usize) noreturn {
    if (windows and watched) {
        std.debug.print("panic: {s}\n", .{message});
        var buffer: [1000]u8 = undefined;
        if (std.fmt.bufPrintZ(&buffer, "Tishtrya found a mistake in itself: {s}\n\nPlease send us the file {s}", .{ message, log })) |text| {
            _ = win.MessageBoxA(null, text, "Tishtrya", 0x10);
        } else |_| {}
    }
    std.debug.defaultPanic(message, address);
}
