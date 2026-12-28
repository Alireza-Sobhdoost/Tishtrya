// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Fetches the programs of others that go into our installer for Windows.
//!
//!     zig run release/tools.zig -- FOLDER
//!
//!     FOLDER/tools/ghdl, yosys, zig     what the installer packs
//!     FOLDER/ghdl-source-....tar.gz     goes next to the installer, as the GPL of GHDL asks
//!
//! Needs Linux on x86-64 with curl, git, tar, unzip, make, CMake, Ninja, Bison, Flex,
//! Python, GCC and GNAT, also those for Windows; .github/workflows/release.yml installs them.  All have a fixed version and
//! checksum.  A download that was cut off goes on where it stopped.
//!
//! GHDL is built here: the ready one for Windows of 2026-12 cannot read abs() of a signal.
//! So is Yosys: the ready one contains readline, whose GPL would ask for more from us.
const std = @import("std");
const Io = std.Io;
const Dir = Io.Dir;

const Fixed = struct { url: []const u8, sum: []const u8 };
const yosys_source: Fixed = .{
    .url = "https://github.com/YosysHQ/yosys/releases/download/v0.72/yosys.tar.gz",
    .sum = "cd12688be4b32e19eb81f0c25d13e2b9a45bac29476da4f568f97cd2e68b8c9c",
};
/// Of 2026-12-27, the first day with abs() of a signal and x**2.
const ghdl_commit = "04fe9addce53f4ee2cc95f583dd9ea77c88efd7d";
const zig: Fixed = .{
    .url = "https://ziglang.org/download/0.16.0/zig-x86_64-windows-0.16.0.zip",
    .sum = "68659eb5f1e4eb1437a722f1dd889c5a322c9954607f5edcf337bc3684a75a7e",
};

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 2) {
        std.debug.print("usage: zig run release/tools.zig -- FOLDER\n", .{});
        return 2;
    }
    const out = try std.fs.path.resolve(arena, &.{ try std.process.currentPathAlloc(init.io, arena), args[1] });
    var f: Fetcher = .{ .io = init.io, .arena = arena, .out = out, .zig = init.environ_map.get("ZIG") orelse "zig" };
    try Dir.cwd().createDirPath(f.io, try f.path("downloads"));
    try Dir.cwd().deleteTree(f.io, try f.path("tools"));
    try Dir.cwd().deleteTree(f.io, try f.path("open"));

    try f.ghdl();

    try f.yosys();

    // Zig.  Its own documentation is large and online.
    try f.unpack(try f.fetch(zig.url, zig.sum), "open/zig");
    try f.move("open/zig/zig-x86_64-windows-0.16.0", "tools/zig");
    try Dir.cwd().deleteTree(f.io, try f.path("tools/zig/doc"));
    try Dir.cwd().deleteTree(f.io, try f.path("open"));
    std.debug.print("ready: {s}\n", .{try f.path("tools")});
    return 0;
}

/// Takes the folder where it was built out of the texts in a program.  It may contain the
/// name of a person.  The texts get shorter, and end with more zeros.
pub fn hide(io: Io, arena: std.mem.Allocator, file: []const u8, folder: []const u8) !void {
    const data = try Dir.cwd().readFileAlloc(io, file, arena, .limited(1 << 30));
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, data, at, folder)) |i| : (at = i) {
        const end = std.mem.indexOfScalarPos(u8, data, i, 0) orelse data.len;
        const rest = data[i + folder.len .. end];
        @memmove(data[i..][0..rest.len], rest);
        @memset(data[i + rest.len .. end], 0);
    }
    // Over the old bytes, so it can still be started.
    try Dir.cwd().writeFile(io, .{ .sub_path = file, .data = data, .flags = .{ .truncate = false } });
}

const Fetcher = struct {
    io: Io,
    arena: std.mem.Allocator,
    out: []const u8,
    zig: []const u8,

    fn path(f: *Fetcher, name: []const u8) ![]const u8 {
        return std.fs.path.join(f.arena, &.{ f.out, name });
    }

    /// Everything it writes stays without change: the source goes next to the installer.
    fn ghdl(f: *Fetcher) !void {
        const source = try f.path("open/ghdl");
        const linux = try f.path("open/ghdl-linux");
        const windows = try f.path("open/ghdl-windows");
        for ([_][]const u8{ source, linux, windows }) |x| try Dir.cwd().createDirPath(f.io, x);
        try f.run(&.{ "git", "-C", source, "init", "-q" });
        try f.run(&.{ "git", "-C", source, "fetch", "-q", "--depth", "1", "https://github.com/ghdl/ghdl.git", ghdl_commit });
        try f.run(&.{ "git", "-C", source, "checkout", "-q", "FETCH_HEAD" });
        const name = "ghdl-" ++ ghdl_commit[0..9];
        try f.run(&.{ "git", "-C", source, "archive", "--prefix", name ++ "/", "-o", try f.path("ghdl-source-" ++ ghdl_commit[0..9] ++ ".tar.gz"), "FETCH_HEAD" });
        const jobs = try std.fmt.allocPrint(f.arena, "-j{d}", .{@min(8, std.Thread.getCpuCount() catch 2)});
        const configure = try f.path("open/ghdl/configure");

        // One for this computer translates the libraries.  They are the same for every system.
        try f.runIn(linux, &.{ configure, "--prefix=/usr", "--enable-optimize", "--disable-libghdl" });
        try f.runIn(linux, &.{ "make", jobs, try std.fmt.allocPrint(f.arena, "GNATMAKE=gnatmake {s}", .{jobs}) });
        try f.runIn(linux, &.{ "make", "install", try std.fmt.allocPrint(f.arena, "DESTDIR={s}", .{try f.path("open/installed")}) });
        const for_windows = "x86_64-w64-mingw32-";
        try f.runIn(windows, &.{ "env", "CC=" ++ for_windows ++ "gcc", "GNATMAKE=" ++ for_windows ++ "gnatmake", configure, "--enable-optimize", "--disable-libghdl" });
        try f.runIn(windows, &.{ "make", jobs, try std.fmt.allocPrint(f.arena, "GNATMAKE=" ++ for_windows ++ "gnatmake {s}", .{jobs}), "LDFLAGS=-static", "ghdl_mcode.exe" });

        try Dir.cwd().createDirPath(f.io, try f.path("tools/ghdl/bin"));
        try Dir.cwd().createDirPath(f.io, try f.path("tools/ghdl/lib"));
        try f.run(&.{ for_windows ++ "strip", "-o", try f.path("tools/ghdl/bin/ghdl.exe"), try f.path("open/ghdl-windows/ghdl_mcode.exe") });
        try hide(f.io, f.arena, try f.path("tools/ghdl/bin/ghdl.exe"), try f.path("open/"));
        try f.move("open/installed/usr/lib/ghdl", "tools/ghdl/lib/ghdl");
        try f.run(&.{ "cp", try f.path("open/ghdl/COPYING.md"), try f.path("tools/ghdl/COPYING.md") });
    }

    /// The usual one, with ABC.  Without readline and Tcl: they are only for typing commands,
    /// and readline has the GPL.
    fn yosys(f: *Fetcher) !void {
        try f.unpack(try f.fetch(yosys_source.url, yosys_source.sum), "open/yosys");
        const build = try f.path("open/yosys-windows");
        const tools = try std.fs.path.resolve(f.arena, &.{ try std.process.currentPathAlloc(f.io, f.arena), "release/windows.cmake" });
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(f.arena, &.{ "cmake", "-S", try f.path("open/yosys"), "-B", build, "-G", "Ninja", "-DCMAKE_BUILD_TYPE=Release", "-DBUILD_SHARED_LIBS=OFF", "-DYOSYS_ENABLE_UNIT_TESTS=OFF" });
        try argv.append(f.arena, try std.fmt.allocPrint(f.arena, "-DCMAKE_TOOLCHAIN_FILE={s}", .{tools}));
        try argv.append(f.arena, try std.fmt.allocPrint(f.arena, "-DCMAKE_INSTALL_PREFIX={s}", .{try f.path("tools/yosys")}));
        for ([_][]const u8{ "READLINE", "EDITLINE", "TCL", "LIBFFI", "ZLIB" }) |x| try argv.append(f.arena, try std.fmt.allocPrint(f.arena, "-DYOSYS_WITHOUT_{s}=ON", .{x}));
        try f.run(argv.items);
        try f.run(&.{ "ninja", "-C", build });
        try f.run(&.{ "cmake", "--install", build, "--strip" });
        try f.run(&.{ "cp", try f.path("open/yosys/COPYING"), try f.path("tools/yosys/COPYING") });
        try f.run(&.{ "cp", try f.path("open/yosys/abc/copyright.txt"), try f.path("tools/yosys/COPYING-abc") });
    }

    fn run(f: *Fetcher, argv: []const []const u8) !void {
        return f.runIn(".", argv);
    }
    fn runIn(f: *Fetcher, folder: []const u8, argv: []const []const u8) !void {
        var child = try std.process.spawn(f.io, .{ .argv = argv, .cwd = .{ .path = folder }, .stdin = .ignore });
        const term = try child.wait(f.io);
        if (term != .exited or term.exited != 0) {
            std.debug.print("failed: {s}\n", .{try std.mem.join(f.arena, " ", argv)});
            return error.ProgramFailed;
        }
    }
    fn read(f: *Fetcher, argv: []const []const u8) ![]const u8 {
        const r = try std.process.run(f.arena, f.io, .{ .argv = argv });
        if (r.term != .exited or r.term.exited != 0) return error.ProgramFailed;
        return r.stdout;
    }

    fn hasSum(f: *Fetcher, file: []const u8, sum: []const u8) !bool {
        const data = Dir.cwd().readFileAlloc(f.io, file, f.arena, .limited(1 << 30)) catch return false;
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(data, &digest, .{});
        return std.mem.eql(u8, &std.fmt.bytesToHex(digest, .lower), sum);
    }

    /// Returns the path of the file, with the right checksum.
    fn fetch(f: *Fetcher, url: []const u8, sum: []const u8) ![]const u8 {
        const to = try f.path(try std.fmt.allocPrint(f.arena, "downloads/{s}", .{std.fs.path.basenamePosix(url)}));
        if (try f.hasSum(to, sum)) return to;
        std.debug.print("{s}\n", .{url});
        f.run(&.{ "curl", "-fL", "--retry", "5", "-C", "-", "-o", to, url }) catch {};
        if (try f.hasSum(to, sum)) return to;
        // Perhaps the rest of an older one.
        Dir.cwd().deleteFile(f.io, to) catch {};
        try f.run(&.{ "curl", "-fL", "--retry", "5", "-o", to, url });
        if (try f.hasSum(to, sum)) return to;
        std.debug.print("wrong checksum: {s}\n", .{url});
        return error.WrongChecksum;
    }

    fn unpack(f: *Fetcher, file: []const u8, name: []const u8) !void {
        const to = try f.path(name);
        try Dir.cwd().createDirPath(f.io, to);
        if (std.mem.indexOf(u8, file, ".tar.") != null) return f.run(&.{ "tar", "xf", file, "-C", to });
        try f.run(&.{ "unzip", "-qo", file, "-d", to });
    }

    fn move(f: *Fetcher, from: []const u8, to: []const u8) !void {
        try Dir.cwd().rename(try f.path(from), Dir.cwd(), try f.path(to), f.io);
    }
};
