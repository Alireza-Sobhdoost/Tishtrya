// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! `tishtrya unread`: finds signals and variables that are assigned but never read.
//!
//! GHDL leaves them out without a word, so this reads the VHDL text itself.  A name counts
//! as read as soon as it stands anywhere in its file except as the target of an
//! assignment.  So a warning is never wrong, but some are missed: two processes with a
//! variable of the same name, for example, are seen as one.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const usage =
    \\       tishtrya unread FILE.vhd...
    \\
    \\Show the signals and variables that are assigned but never read.
    \\
;

pub const Name = struct { line: u32, shown: []const u8, assigned: bool = false, read: bool = false };
pub const Token = struct { text: []const u8, line: u32, name: bool };

pub fn run(io: std.Io, arena: Allocator, files: []const [:0]const u8) !void {
    var buffer: [4096]u8 = undefined;
    var file = std.Io.File.stdout().writer(io, &buffer);
    for (files) |path| {
        const text = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 26)) catch |e| {
            std.debug.print("tishtrya: cannot read {s}: {s}\n", .{ path, @errorName(e) });
            continue;
        };
        for (try find(arena, text)) |n| try file.interface.print("{s}:{d}: \"{s}\"\n", .{ std.fs.path.basename(path), n.line, n.shown });
    }
    try file.interface.flush();
}

pub fn find(arena: Allocator, text: []const u8) ![]const Name {
    const tokens = try split(arena, text);
    var names: std.StringArrayHashMapUnmanaged(Name) = .empty;
    // First all declarations, because others may come before them in the file.
    const declares = try arena.alloc(bool, tokens.len);
    @memset(declares, false);
    var depth: usize = 0;
    for (tokens, 0..) |t, i| {
        if (is(t, "(")) depth += 1;
        if (is(t, ")")) depth -|= 1;
        // Inside brackets these are parameters of a procedure.
        if (depth != 0 or !(is(t, "signal") or is(t, "variable"))) continue;
        var j = i + 1;
        while (j < tokens.len and (tokens[j].name or is(tokens[j], ","))) : (j += 1) {
            if (!tokens[j].name) continue;
            declares[j] = true;
            const entry = try names.getOrPut(arena, try std.ascii.allocLowerString(arena, tokens[j].text));
            if (!entry.found_existing) entry.value_ptr.* = .{ .line = tokens[j].line, .shown = tokens[j].text };
        }
    }

    depth = 0;
    var starts = false; // a statement can start here
    var assigns = false; // behind the target of an assignment
    for (tokens, declares, 0..) |t, declared, i| {
        if (is(t, "(")) depth += 1;
        if (is(t, ")")) depth -|= 1;
        if (t.name and !declared) if (names.getPtr(try std.ascii.allocLowerString(arena, t.text))) |n| {
            if (starts and isTarget(tokens[i + 1 ..])) {
                n.assigned = true;
                assigns = true;
            } else n.read = true;
        };
        if (is(t, ";")) assigns = false;
        starts = !assigns and depth == 0 and for ([_][]const u8{ ";", ":", "=>", "begin", "then", "else", "loop", "generate" }) |x| {
            if (is(t, x)) break true;
        } else false;
    }

    var found: std.ArrayList(Name) = .empty;
    for (names.values()) |n| if (n.assigned and !n.read) try found.append(arena, n);
    return found.items;
}

/// Whether an assignment follows, perhaps after an index or a field.
fn isTarget(after: []const Token) bool {
    var i: usize = 0;
    while (i < after.len) : (i += 1) {
        if (is(after[i], ".")) {
            i += 1;
        } else if (is(after[i], "(")) {
            var depth: usize = 1;
            while (depth != 0) {
                i += 1;
                if (i == after.len) return false;
                if (is(after[i], "(")) depth += 1;
                if (is(after[i], ")")) depth -= 1;
            }
        } else return is(after[i], "<=") or is(after[i], ":=");
    }
    return false;
}

fn is(t: Token, text: []const u8) bool {
    return std.ascii.eqlIgnoreCase(t.text, text);
}

/// Without comments, texts and characters.
pub fn split(arena: Allocator, text: []const u8) ![]const Token {
    var tokens: std.ArrayList(Token) = .empty;
    var line: u32 = 1;
    var i: usize = 0;
    while (i < text.len) {
        const c = text[i];
        const rest = text[i..];
        var length: usize = 1;
        var kept = true;
        if (std.mem.startsWith(u8, rest, "--")) {
            length = std.mem.indexOfScalar(u8, rest, '\n') orelse rest.len;
            kept = false;
        } else if (std.mem.startsWith(u8, rest, "/*")) {
            length = if (std.mem.indexOf(u8, rest, "*/")) |end| end + 2 else rest.len;
            kept = false;
        } else if (c == '"') {
            length = if (std.mem.indexOfScalar(u8, rest[1..], '"')) |end| end + 2 else rest.len;
            kept = false;
        } else if (c == '\\') {
            length = if (std.mem.indexOfScalar(u8, rest[1..], '\\')) |end| end + 2 else rest.len;
        } else if (c == '\'' and rest.len > 2 and rest[2] == '\'' and !(tokens.items.len != 0 and tokens.items[tokens.items.len - 1].name and rest[1] == '(')) {
            length = 3;
            kept = false;
        } else if (std.ascii.isAlphanumeric(c) or c == '_') {
            while (length < rest.len and (std.ascii.isAlphanumeric(rest[length]) or rest[length] == '_')) length += 1;
        } else if (rest.len > 1 and rest[1] == '=' and std.mem.indexOfScalar(u8, "<:>/", c) != null or std.mem.startsWith(u8, rest, "=>")) {
            length = 2;
        } else kept = !std.ascii.isWhitespace(c);
        if (kept) try tokens.append(arena, .{ .text = rest[0..length], .line = line, .name = std.ascii.isAlphabetic(c) or c == '\\' });
        line += @intCast(std.mem.count(u8, rest[0..length], "\n"));
        i += length;
    }
    return tokens.items;
}

test "only names that are assigned and never read" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const found = try find(state.allocator(),
        \\architecture a of b is
        \\  signal Lost, used : integer := 0; -- lost, "used
        \\  signal list : numbers;
        \\  signal nothing, compared, chosen, index : integer;
        \\  procedure p (signal inner : out integer) is begin inner <= 1; end;
        \\begin
        \\  lost <= used + 1;
        \\  label1 : list(index).x <= 3 when c = '"' else compared <= 4;
        \\  process (clk) variable v, w : t'('0'); begin
        \\    if chosen <= 3 then V := 1; else w := w + 1; end if;
        \\    case s is when others => used <= 1; compared <= 1; chosen <= 1; index <= 1; end case;
        \\  end process;
        \\end;
    );
    const expected = [_]Name{ .{ .line = 2, .shown = "Lost" }, .{ .line = 3, .shown = "list" }, .{ .line = 9, .shown = "v" } };
    try std.testing.expectEqual(expected.len, found.len);
    for (expected, found) |e, f| {
        try std.testing.expectEqualStrings(e.shown, f.shown);
        try std.testing.expectEqual(e.line, f.line);
    }
}
