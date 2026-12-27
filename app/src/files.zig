// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! What the window needs from the computer around it: the file window, files that are
//! dropped, the clipboard, the person's editor, and pictures of the window itself.
const std = @import("std");
const Backend = @import("sdl-backend");
const tishtrya = @import("tishtrya");
const main = @import("window.zig");
const c = Backend.c;

pub const Why = enum { vhdl, pins, design, folder, dropped, ghdl, yosys, zig };
pub const Got = struct { why: Why, paths: []const []const u8 };

/// SDL answers whenever and from wherever it likes, so the paths wait here.
var lock: std.Io.Mutex = .init;
var io: std.Io = undefined;
var window: ?*c.SDL_Window = null;
var paths: std.ArrayList([]const u8) = .empty;
var why: Why = .dropped;
var complete = false;
const gpa = std.heap.smp_allocator;

pub fn init(given: std.Io, w: ?*c.SDL_Window) void {
    io = given;
    window = w;
    _ = c.SDL_AddEventWatch(watch, null);
}

/// Before the window opens: desktops find its icon by this name.
pub fn name() void {
    _ = c.SDL_SetAppMetadata("Tishtrya", tishtrya.system.version, "tishtrya");
}

pub const can_add_icon = @import("builtin").os.tag == .linux;

/// Desktops on Linux only show icons of programs that they have in their list.  This puts
/// the window there, for this person.
pub fn addToApps(on: std.Io, arena: std.mem.Allocator, environ: *const std.process.Environ.Map) !void {
    const data = environ.get("XDG_DATA_HOME") orelse try std.fmt.allocPrint(arena, "{s}/.local/share", .{environ.get("HOME") orelse return error.NoHome});
    const cwd = std.Io.Dir.cwd();
    const icons = try std.fmt.allocPrint(arena, "{s}/icons/hicolor/512x512/apps", .{data});
    try cwd.createDirPath(on, icons);
    try cwd.createDirPath(on, try std.fmt.allocPrint(arena, "{s}/applications", .{data}));
    const icon = try std.fmt.allocPrint(arena, "{s}/tishtrya.png", .{icons});
    try cwd.writeFile(on, .{ .sub_path = icon, .data = @embedFile("logo") });
    // An AppImage runs from a folder that is gone afterwards, but says where it is itself.
    const self = environ.get("APPIMAGE") orelse try std.process.executablePathAlloc(on, arena);
    try cwd.writeFile(on, .{ .sub_path = try std.fmt.allocPrint(arena, "{s}/applications/tishtrya.desktop", .{data}), .data = try std.fmt.allocPrint(arena,
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Tishtrya
        \\Comment=Write VHDL and see it run on a virtual board
        \\Exec="{s}" %F
        \\Icon={s}
        \\Terminal=false
        \\Categories=Development;Electronics;
        \\StartupWMClass=tishtrya
        \\
    , .{ self, icon }) });
}

fn watch(_: ?*anyopaque, event: [*c]c.SDL_Event) callconv(.c) bool {
    const kind = event.*.type;
    if (kind != c.SDL_EVENT_DROP_FILE and kind != c.SDL_EVENT_DROP_COMPLETE) return true;
    lock.lockUncancelable(io);
    defer lock.unlock(io);
    if (kind == c.SDL_EVENT_DROP_FILE) {
        add(std.mem.span(event.*.drop.data orelse return true));
        why = .dropped;
    } else {
        complete = paths.items.len != 0;
        main.refresh();
    }
    return true;
}

fn add(path: []const u8) void {
    const copy = gpa.dupe(u8, path) catch return;
    paths.append(gpa, copy) catch gpa.free(copy);
}

/// What came since the last call.
pub fn take(arena: std.mem.Allocator) ?Got {
    lock.lockUncancelable(io);
    defer lock.unlock(io);
    if (!complete) return null;
    complete = false;
    defer {
        for (paths.items) |p| gpa.free(p);
        paths.clearRetainingCapacity();
    }
    const list = arena.alloc([]const u8, paths.items.len) catch return null;
    for (list, paths.items) |*to, p| to.* = arena.dupe(u8, p) catch return null;
    return .{ .why = why, .paths = list };
}

const vhdl_filter = [_]c.SDL_DialogFileFilter{ .{ .name = "VHDL", .pattern = "vhd;vhdl" }, .{ .name = "All files", .pattern = "*" } };
const pins_filter = [_]c.SDL_DialogFileFilter{ .{ .name = "Pin files (.qsf .xdc .ucf .lpf .pcf)", .pattern = "qsf;xdc;ucf;lpf;pcf" }, .{ .name = "All files", .pattern = "*" } };

/// Opens the file window of the computer, in this folder.  The answer comes through take().
pub fn choose(what: Why, from: []const u8) void {
    // SDL copies it.  With the stroke at the end every kind of file window goes into the
    // folder, and does not only mark it.
    var buffer: [std.fs.max_path_bytes + 2]u8 = undefined;
    const place: [*c]const u8 = if (from.len == 0) null else (std.fmt.bufPrintZ(&buffer, "{s}/", .{std.mem.trimEnd(u8, from, "/")}) catch return).ptr;
    const user: ?*anyopaque = @ptrFromInt(@as(usize, @intFromEnum(what)) + 1);
    switch (what) {
        .folder, .design, .ghdl, .yosys, .zig => c.SDL_ShowOpenFolderDialog(chosen, user, window, place, false),
        .pins => c.SDL_ShowOpenFileDialog(chosen, user, window, &pins_filter, pins_filter.len, place, true),
        else => c.SDL_ShowOpenFileDialog(chosen, user, window, &vhdl_filter, vhdl_filter.len, place, true),
    }
}

fn chosen(user: ?*anyopaque, list: [*c]const [*c]const u8, _: c_int) callconv(.c) void {
    // Null means that it could not be shown, an empty list that the person changed their mind.
    if (list == null) return;
    lock.lockUncancelable(io);
    defer lock.unlock(io);
    var i: usize = 0;
    while (list[i] != null) : (i += 1) add(std.mem.span(list[i]));
    why = @enumFromInt(@intFromPtr(user) - 1);
    complete = i != 0;
    main.refresh();
}

/// The picture as PNG, until something else is copied.
var clip: []const u8 = "";

pub fn copyPicture(a: std.mem.Allocator, rgb: []const u8, w: u32, h: u32) bool {
    const made = tishtrya.png.encodeRgb(a, rgb, w, h, 6) catch return false;
    defer a.free(made);
    const data = gpa.dupe(u8, made) catch return false;
    // SDL calls clean() for the old one here.
    var types = [_][*c]const u8{"image/png"};
    if (!c.SDL_SetClipboardData(give, clean, null, &types, 1)) {
        gpa.free(data);
        return false;
    }
    clip = data;
    return true;
}
fn give(_: ?*anyopaque, _: [*c]const u8, size: [*c]usize) callconv(.c) ?*const anyopaque {
    size.* = clip.len;
    return clip.ptr;
}
fn clean(_: ?*anyopaque) callconv(.c) void {
    gpa.free(clip);
    clip = "";
}

/// Editors with a window, and how each wants to hear the line.
const editors = [_]struct { name: []const u8, line: enum { goto, colon, plus, dash, none } }{
    .{ .name = "code", .line = .goto },
    .{ .name = "codium", .line = .goto },
    .{ .name = "cursor", .line = .goto },
    .{ .name = "zed", .line = .colon },
    .{ .name = "subl", .line = .colon },
    .{ .name = "kate", .line = .dash },
    .{ .name = "gvim", .line = .plus },
    .{ .name = "emacs", .line = .plus },
    .{ .name = "gedit", .line = .plus },
    .{ .name = "gnome-text-editor", .line = .none },
    .{ .name = "xdg-open", .line = .none },
    .{ .name = "open", .line = .none },
};

/// Returns the program that was started.
pub fn edit(on: std.Io, arena: std.mem.Allocator, environ: *const std.process.Environ.Map, told: []const u8, path: []const u8, row: u32) ![]const u8 {
    const program = if (told.len != 0) told else for (editors) |e| {
        if (tishtrya.project.onPath(on, arena, environ, e.name)) break e.name;
    } else return error.NoEditor;
    const how = for (editors) |e| {
        if (std.mem.eql(u8, e.name, std.fs.path.basename(program))) break e.line;
    } else .none;
    const argv: []const []const u8 = if (row == 0 or how == .none) &.{ program, path } else switch (how) {
        .goto => &.{ program, "-g", try std.fmt.allocPrint(arena, "{s}:{d}", .{ path, row }) },
        .colon => &.{ program, try std.fmt.allocPrint(arena, "{s}:{d}", .{ path, row }) },
        .plus => &.{ program, try std.fmt.allocPrint(arena, "+{d}", .{row}), path },
        .dash => &.{ program, "-l", try std.fmt.allocPrint(arena, "{d}", .{row}), path },
        .none => unreachable,
    };
    _ = try std.process.spawn(on, .{ .argv = argv, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore, .pgid = tishtrya.system.own_group });
    return program;
}

/// Saves what is on the window now as a PNG file.
pub fn savePixels(on: std.Io, a: std.mem.Allocator, renderer: *c.SDL_Renderer, path: []const u8) !void {
    const read: *c.SDL_Surface = c.SDL_RenderReadPixels(renderer, null) orelse return error.NoPixels;
    defer c.SDL_DestroySurface(read);
    const s: *c.SDL_Surface = c.SDL_ConvertSurface(read, c.SDL_PIXELFORMAT_RGB24) orelse return error.NoPixels;
    defer c.SDL_DestroySurface(s);
    const w: usize = @intCast(s.w);
    const h: usize = @intCast(s.h);
    const rgb = try a.alloc(u8, w * h * 3);
    defer a.free(rgb);
    const from: [*]const u8 = @ptrCast(s.pixels.?);
    for (0..h) |y| @memcpy(rgb[y * w * 3 ..][0 .. w * 3], from[y * @as(usize, @intCast(s.pitch)) ..][0 .. w * 3]);
    const data = try tishtrya.png.encodeRgb(a, rgb, @intCast(w), @intCast(h), 6);
    defer a.free(data);
    try std.Io.Dir.cwd().writeFile(on, .{ .sub_path = path, .data = data });
}
