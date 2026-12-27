// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! `tishtrya skills`: puts the guides for AI agents where agents look for them.  They are in
//! the open format of https://agentskills.io: a folder with a file SKILL.md.
const std = @import("std");
const system = @import("system.zig");
const Allocator = std.mem.Allocator;

pub const usage =
    \\       tishtrya skills [--here]
    \\
    \\Teach AI agents to work with Tishtrya: copy its skills to ~/.claude/skills and
    \\~/.agents/skills, or with --here only for the project in this folder.
    \\
;

const File = struct { path: []const u8, text: []const u8 };
const all = [_]File{
    file("tishtrya/SKILL.md"),
    file("tishtrya-debug/SKILL.md"),
    file("vhdl-for-boards/SKILL.md"),
    file("vhdl-for-boards/references/vga.md"),
};

fn file(comptime path: []const u8) File {
    return .{ .path = path, .text = @embedFile("skills/" ++ path) };
}

/// The first is for Claude Code, the second for Codex, opencode, pi and others.
const folders = [_][]const u8{ ".claude/skills", ".agents/skills" };

pub fn run(io: std.Io, arena: Allocator, environ: *const std.process.Environ.Map, args: []const [:0]const u8) !u8 {
    var base: []const u8 = system.home(environ);
    for (args) |a| if (std.mem.eql(u8, a, "--here")) {
        base = ".";
    } else {
        std.debug.print("{s}", .{usage});
        return 2;
    };
    var out: std.Io.Writer.Allocating = .init(arena);
    for (folders) |folder| {
        for (all) |f| {
            const path = try std.fs.path.join(arena, &.{ base, folder, f.path });
            try std.Io.Dir.cwd().createDirPath(io, std.fs.path.dirname(path).?);
            std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = f.text }) catch |e| {
                std.debug.print("tishtrya: cannot write {s}: {s}\n", .{ path, @errorName(e) });
                return 1;
            };
        }
        try out.writer.print("{s}/{s}: tishtrya, tishtrya-debug, vhdl-for-boards\n", .{ base, folder });
    }
    try out.writer.writeAll(
        \\
        \\To connect your agent to the board too:
        \\  claude mcp add tishtrya -- tishtrya mcp
        \\  codex mcp add tishtrya -- tishtrya mcp
        \\  opencode mcp add tishtrya -- tishtrya mcp
        \\Agents without MCP use the command line.
        \\
    );
    try std.Io.File.stdout().writeStreamingAll(io, out.written());
    return 0;
}

test "every skill says its name and when to use it" {
    for (all) |f| {
        if (!std.mem.endsWith(u8, f.path, "SKILL.md")) continue;
        const name = std.fs.path.dirname(f.path).?;
        try std.testing.expect(std.mem.startsWith(u8, f.text, "---\nname: "));
        try std.testing.expect(std.mem.startsWith(u8, f.text[10..], name));
        const from = std.mem.indexOf(u8, f.text, "\ndescription: ").? + 14;
        const line = f.text[from..std.mem.indexOfScalarPos(u8, f.text, from, '\n').?];
        try std.testing.expect(line.len <= 1024);
        // In YAML, that would begin a new value.
        try std.testing.expect(std.mem.indexOf(u8, line, ": ") == null);
    }
}
