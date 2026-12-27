// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Finds the files that a design reads while it is built: the program of a processor, a
//! picture, a font.  In VHDL they are only a name in quotes, and every tool looks for them
//! in another folder.  Here a file may lie next to the VHDL that names it, or in one of the
//! folders above, as in  cpu/program.data  and  cpu/src/rom.vhd.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Dir = Io.Dir;

/// `name` is what the VHDL says.  GHDL finds a file that is `beside` the VHDL itself.
pub const Data = struct { name: []const u8, path: []const u8, beside: bool };

/// How many folders above that of the VHDL are looked through.
const levels = 3;

/// `sources` have full paths.
pub fn find(io: Io, arena: Allocator, sources: []const []const u8) ![]const Data {
    var found: std.ArrayList(Data) = .empty;
    for (sources) |source| {
        const text = Dir.cwd().readFileAlloc(io, source, arena, .limited(1 << 26)) catch continue;
        next: for (try names(arena, text)) |name| {
            for (found.items) |x| if (std.mem.eql(u8, x.name, name)) continue :next;
            var folder = std.fs.path.dirname(source);
            for (0..levels + 1) |level| {
                const path = try std.fs.path.resolve(arena, &.{ folder orelse break, name });
                const s = Dir.cwd().statFile(io, path, .{}) catch null;
                if (s != null and s.?.kind == .file) {
                    try found.append(arena, .{ .name = name, .path = path, .beside = level == 0 or std.fs.path.isAbsolute(name) });
                    break;
                }
                folder = std.fs.path.dirname(folder.?);
            }
        }
    }
    return found.items;
}

/// For somebody who needs the list longer than `find` had its memory.
pub fn copy(arena: Allocator, list: []const Data) ![]const Data {
    const to = try arena.dupe(Data, list);
    for (to) |*x| {
        x.name = try arena.dupe(u8, x.name);
        x.path = try arena.dupe(u8, x.path);
    }
    return to;
}

/// Puts those that GHDL would not find into its folder, under the name in the VHDL.
pub fn bring(io: Io, arena: Allocator, list: []const Data, folder: []const u8) !void {
    for (list) |x| {
        // A name with ".." would lead out of the folder.
        if (x.beside or std.mem.indexOf(u8, x.name, "..") != null) continue;
        const to = try std.fs.path.join(arena, &.{ folder, x.name });
        try Dir.cwd().createDirPath(io, std.fs.path.dirname(to).?);
        try Dir.cwd().copyFile(x.path, Dir.cwd(), to, io, .{});
    }
}

/// Everything in quotes that can be the name of a file, each once.
fn names(arena: Allocator, text: []const u8) ![]const []const u8 {
    var found: std.StringArrayHashMapUnmanaged(void) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        const rest = text[i..];
        if (std.mem.startsWith(u8, rest, "--")) {
            i += std.mem.indexOfScalar(u8, rest, '\n') orelse rest.len;
        } else if (std.mem.startsWith(u8, rest, "/*")) {
            i += if (std.mem.indexOf(u8, rest, "*/")) |end| end + 2 else rest.len;
        } else if (std.mem.startsWith(u8, rest, "'\"'")) {
            i += 3;
        } else if (rest[0] == '"') {
            const name = rest[1..][0 .. std.mem.indexOfAny(u8, rest[1..], "\"\n") orelse break];
            i += name.len + 2;
            // Without a point or a slash it is most likely a number or a word.
            if (name.len < 256 and std.mem.indexOfAny(u8, name, "./") != null) try found.put(arena, name, {});
        } else i += 1;
    }
    return found.keys();
}

test "names of files in VHDL" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const found = try names(state.allocator(),
        \\-- "old.data"
        \\signal a : t := load("program.data"); /* "no.mif" */ constant q : character := '"';
        \\signal b : t := load("../roms/font.hex"); x <= "0101"; signal c : t := load("program.data");
        \\report "not closed.
    );
    try std.testing.expectEqual(2, found.len);
    try std.testing.expectEqualStrings("program.data", found[0]);
    try std.testing.expectEqualStrings("../roms/font.hex", found[1]);
}
