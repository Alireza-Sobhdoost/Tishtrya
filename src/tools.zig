// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! The programs of others that Tishtrya needs: GHDL, Yosys and Zig.  They come from our
//! installer or from PATH, unless the person chose a folder for one of them in the settings.  A program that a
//! desktop starts has another PATH than a terminal, so each of them can be shown.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Environ = std.process.Environ.Map;
const windows = @import("builtin").os.tag == .windows;

pub const Tool = enum {
    ghdl,
    yosys,
    zig,

    /// The variable that names it, for the script and for people who set it themselves.
    pub fn variable(t: Tool) []const u8 {
        return switch (t) {
            .ghdl => "GHDL",
            .yosys => "YOSYS",
            .zig => "ZIG",
        };
    }
};

/// Paths of programs.  Empty for the one on PATH.
pub const Chosen = struct {
    ghdl: []const u8 = "",
    yosys: []const u8 = "",
    zig: []const u8 = "",

    pub fn get(c: *const Chosen, t: Tool) []const u8 {
        return switch (t) {
            inline else => |x| @field(c, @tagName(x)),
        };
    }
    pub fn set(c: *Chosen, t: Tool, path: []const u8) void {
        switch (t) {
            inline else => |x| @field(c, @tagName(x)) = path,
        }
    }

    /// What to start.
    pub fn program(c: *const Chosen, environ: *const Environ, t: Tool) []const u8 {
        if (c.get(t).len != 0) return c.get(t);
        return environ.get(t.variable()) orelse @tagName(t);
    }

    /// Where that is, or null if it is not there.
    pub fn where(c: *const Chosen, io: std.Io, arena: Allocator, environ: *const Environ, t: Tool) ?[]const u8 {
        return find(io, arena, environ, c.program(environ, t));
    }
};

/// Our installer for Windows puts them into tools/ next to the program.  Those come before
/// the ones on PATH, because we know that they fit.
pub fn useOwn(io: std.Io, arena: Allocator, environ: *Environ) void {
    const self = std.process.executablePathAlloc(io, arena) catch return;
    const folder = std.fs.path.join(arena, &.{ std.fs.path.dirname(self) orelse return, "tools" }) catch return;
    for (std.enums.values(Tool)) |t| {
        if (environ.get(t.variable()) != null) continue;
        const path = (inside(io, arena, std.fs.path.join(arena, &.{ folder, @tagName(t) }) catch return, t) catch return) orelse continue;
        environ.put(t.variable(), path) catch return;
    }
}

/// The first program with this name on PATH.
pub fn find(io: std.Io, arena: Allocator, environ: *const Environ, name: []const u8) ?[]const u8 {
    if (std.mem.indexOfAny(u8, name, if (windows) "/\\" else "/") != null) return if (isFile(io, name)) name else null;
    var dirs = std.mem.tokenizeScalar(u8, environ.get("PATH") orelse "", std.fs.path.delimiter);
    while (dirs.next()) |d| if (in(io, arena, d, name) catch null) |path| return path;
    return null;
}

/// The person gives the program itself, its folder, or the folder where it is installed.
pub fn inside(io: std.Io, arena: Allocator, path: []const u8, t: Tool) !?[]const u8 {
    if (isFile(io, path)) return path;
    const name = @tagName(t);
    for ([_][]const []const u8{ &.{path}, &.{ path, "bin" }, &.{ path, name, "bin" } }) |parts|
        if (try in(io, arena, try std.fs.path.join(arena, parts), name)) |found| return found;
    return null;
}

/// The environment that this program needs.  On Windows the OSS CAD Suite keeps the libraries
/// of bin/yosys.exe in lib/, and Windows only looks for them on PATH.
pub fn surroundings(arena: Allocator, environ: *const Environ, path: []const u8) !*const Environ {
    if (!windows) return environ;
    const bin = std.fs.path.dirname(path) orelse return environ;
    const new = try arena.create(Environ);
    new.* = try environ.clone(arena);
    try new.put("PATH", try std.mem.join(arena, ";", &.{ bin, try std.fs.path.join(arena, &.{ bin, "..", "lib" }), environ.get("PATH") orelse "" }));
    return new;
}

/// The first line that it says about itself.  Empty if it does not start.
pub fn version(io: std.Io, arena: Allocator, environ: *const Environ, path: []const u8, t: Tool) []const u8 {
    const argument = switch (t) {
        .ghdl => "--version",
        .yosys => "-V",
        .zig => "version",
    };
    const result = std.process.run(arena, io, .{ .argv = &.{ path, argument }, .environ_map = surroundings(arena, environ, path) catch return "" }) catch return "";
    if (result.term != .exited or result.term.exited != 0) return "";
    const text = std.mem.trim(u8, result.stdout, " \r\n");
    const line = std.mem.trimEnd(u8, text[0 .. std.mem.indexOfScalar(u8, text, '\n') orelse text.len], "\r");
    return if (t == .zig) std.fmt.allocPrint(arena, "Zig {s}", .{line}) catch line else line;
}

fn in(io: std.Io, arena: Allocator, folder: []const u8, name: []const u8) !?[]const u8 {
    const path = try std.fs.path.join(arena, &.{ folder, name });
    if (isFile(io, path)) return path;
    if (windows) {
        const exe = try std.mem.concat(arena, u8, &.{ path, ".exe" });
        if (isFile(io, exe)) return exe;
    }
    return null;
}

/// A folder can have the name of a program too.
fn isFile(io: std.Io, path: []const u8) bool {
    return (std.Io.Dir.cwd().statFile(io, path, .{}) catch return false).kind == .file;
}
