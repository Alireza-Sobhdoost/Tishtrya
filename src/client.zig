// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! The command line's way to the board that is open (see host.zig).  Whatever is done
//! here happens in the window too, because it is the same board.
const std = @import("std");
const system = @import("system.zig");
const Allocator = std.mem.Allocator;
const nl = @import("netlist.zig");
const host = @import("host.zig");
const project = @import("project.zig");
const words = @import("words.zig");

pub const Connection = struct {
    io: std.Io,
    stream: std.Io.net.Stream,
    in: std.Io.net.Stream.Reader,
    out: std.Io.net.Stream.Writer,

    /// To the program that was started last, or null if none runs.
    pub fn open(io: std.Io, arena: Allocator, environ: *const std.process.Environ.Map) !?*Connection {
        const stream = try find(io, arena, environ) orelse return null;
        const c = try arena.create(Connection);
        c.* = .{
            .io = io,
            .stream = stream,
            // A picture as text is long.
            .in = stream.reader(io, try arena.alloc(u8, 1 << 24)),
            .out = stream.writer(io, try arena.alloc(u8, 1 << 14)),
        };
        return c;
    }

    pub fn close(c: *Connection) void {
        c.stream.close(c.io);
    }

    /// Sends one command and waits for its answer, which is valid until the next one.
    pub fn ask(c: *Connection, text: []const u8) ![]const u8 {
        // One command is one line.
        for (text) |x| try c.out.interface.writeByte(if (x == '\n') ' ' else x);
        try c.out.interface.writeByte('\n');
        try c.out.interface.flush();
        return try c.in.interface.takeDelimiter('\n') orelse error.EndOfStream;
    }
};

fn find(io: std.Io, arena: Allocator, environ: *const std.process.Environ.Map) !?std.Io.net.Stream {
    if (environ.get("TISHTRYA_SOCKET")) |path| {
        const address: std.Io.net.UnixAddress = try .init(path);
        return address.connect(io) catch null;
    }
    const path = try host.Host.directory(arena, environ);
    var dir = std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch return null;
    defer dir.close(io);
    const Found = struct { path: []const u8, time: i96 };
    var all: std.ArrayList(Found) = .empty;
    var files = dir.iterate();
    while (try files.next(io)) |f| {
        if (!std.mem.endsWith(u8, f.name, ".sock")) continue;
        // Windows opens a socket like a file only if it need not follow it.
        const time = if (dir.statFile(io, f.name, .{ .follow_symlinks = false })) |s| s.mtime.nanoseconds else |_| 0;
        try all.append(arena, .{ .path = try std.fs.path.join(arena, &.{ path, f.name }), .time = time });
    }
    std.mem.sort(Found, all.items, {}, struct {
        fn newer(_: void, a: Found, b: Found) bool {
            return a.time > b.time;
        }
    }.newer);
    for (all.items) |f| {
        const address = std.Io.net.UnixAddress.init(f.path) catch continue;
        return address.connect(io) catch {
            // Its program did not end properly.
            std.Io.Dir.cwd().deleteFile(io, f.path) catch {};
            continue;
        };
    }
    return null;
}

/// Starts a window, or a board without one, and connects to it.
pub fn start(io: std.Io, arena: Allocator, environ: *const std.process.Environ.Map, windowed: bool, problem: *nl.Problem) !*Connection {
    const self = try std.process.executablePathAlloc(io, arena);
    var argv: []const []const u8 = &.{ self, "host" };
    if (windowed) {
        const dir = std.fs.path.dirname(self).?;
        const places = [_][]const u8{
            try std.fs.path.join(arena, &.{ dir, "tishtrya-window" }),
            try std.fs.path.join(arena, &.{ dir, "../../app/zig-out/bin/tishtrya-window" }),
        };
        const program = for (places) |p| {
            if (project.exists(io, p)) break p;
        } else if (project.onPath(io, arena, environ, "tishtrya-window")) "tishtrya-window" else return project.fail(arena, problem, "the window program tishtrya-window is not here. Build it in app/, or use --no-window", .{});
        argv = try arena.dupe([]const u8, &.{program});
    }
    // In a group of its own, so that Ctrl+C here does not end it.
    const log_path = try std.fs.path.join(arena, &.{ try host.Host.directory(arena, environ), "start.log" });
    std.Io.Dir.cwd().createDirPath(io, std.fs.path.dirname(log_path).?) catch {};
    const log: ?std.Io.File = std.Io.Dir.cwd().createFile(io, log_path, .{}) catch null;
    defer if (log) |f| f.close(io);
    _ = std.process.spawn(io, .{ .argv = argv, .stdin = .ignore, .stdout = .ignore, .stderr = if (log) |f| .{ .file = f } else .ignore, .pgid = system.own_group }) catch |e|
        return project.fail(arena, problem, "cannot start {s}: {s}", .{ argv[0], @errorName(e) });
    for (0..500) |_| {
        io.sleep(.fromMilliseconds(20), .awake) catch {};
        if (try Connection.open(io, arena, environ)) |c| return c;
    }
    const said = std.Io.Dir.cwd().readFileAlloc(io, log_path, arena, .limited(1 << 16)) catch "";
    return project.fail(arena, problem, "{s} did not start, or cannot be reached. It says: {s}", .{ argv[0], if (said.len != 0) std.mem.trim(u8, said, "\r\n ") else "nothing" });
}

pub fn hasDisplay(environ: *const std.process.Environ.Map) bool {
    if (@import("builtin").os.tag != .linux) return true;
    return environ.get("DISPLAY") != null or environ.get("WAYLAND_DISPLAY") != null;
}

/// `tishtrya VERB ...`.  Returns the exit code.
pub fn run(io: std.Io, arena: Allocator, environ: *const std.process.Environ.Map, args: []const []const u8, problem: *nl.Problem) !u8 {
    var raw = false;
    var windowed = hasDisplay(environ);
    for (args) |a| {
        if (std.mem.eql(u8, a, "--json")) raw = true;
        if (std.mem.eql(u8, a, "--no-window")) windowed = false;
    }
    const steps = try words.translate(io, arena, args, problem);
    const first = steps[0].verb;
    const connection = try Connection.open(io, arena, environ) orelse switch (first) {
        .open, .new => try start(io, arena, environ, windowed, problem),
        else => if (needsBoard(first)) return project.fail(arena, problem, "no board is open. Open one with: tishtrya open FILE.vhd", .{}) else null,
    };
    defer if (connection) |c| c.close();
    var buffer: [4096]u8 = undefined;
    var file = std.Io.File.stdout().writerStreaming(io, &buffer);
    const out = &file.interface;
    for (steps) |s| {
        const answer = if (connection) |c| c.ask(s.json) catch |e| return project.fail(arena, problem, "the program with the board went away ({s})", .{@errorName(e)}) else try alone(io, arena, environ, s.json);
        var said: std.Io.Writer.Allocating = .init(arena);
        const ok = if (raw) raw: {
            try said.writer.print("{s}\n", .{answer});
            break :raw std.mem.indexOf(u8, answer[0..@min(answer.len, 200)], "\"ok\":true") != null;
        } else try words.show(arena, &said.writer, s.verb, answer);
        if (!ok) {
            try out.flush();
            std.debug.print("{s}{s}", .{ if (raw) "" else "tishtrya: ", said.written() });
            return 1;
        }
        try out.writeAll(said.written());
        try out.flush();
    }
    return 0;
}

/// False for lists and settings, which are files.
pub fn needsBoard(verb: words.Verb) bool {
    return switch (verb) {
        .entities, .setup, .boards, .board, .projects, .forget, .theme, .settings, .tools => false,
        else => true,
    };
}

/// Does a command that needs no board, while no program runs.
pub fn alone(io: std.Io, arena: Allocator, environ: *const std.process.Environ.Map, json: []const u8) ![]const u8 {
    host.Host.awake_target = nothing;
    var h: host.Host = try .init(io, std.heap.smp_allocator, arena, environ, false, nothing);
    return h.do(json, .terminal);
}

fn nothing() void {}

/// `tishtrya host`
pub fn runHost(io: std.Io, gpa: Allocator, arena: Allocator, environ: *const std.process.Environ.Map) !void {
    host.Host.awake_target = nothing;
    var h: host.Host = try .init(io, gpa, arena, environ, false, nothing);
    try h.start(arena);
    std.debug.print("Ready. Use it with: tishtrya open FILE.vhd\n", .{});
    while (true) io.sleep(.fromSeconds(3600), .awake) catch return;
}
