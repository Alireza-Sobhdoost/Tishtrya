// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Finds out how VHDL files belong together, so that nobody has to write that down:
//! which entity is the whole design, and which files it needs.
//!
//! It reads only names, not meaning.  GHDL checks everything afterwards.
const std = @import("std");
const Allocator = std.mem.Allocator;
const unread = @import("unread.zig");
const Token = unread.Token;

pub const File = struct {
    path: []const u8,
    /// Entities and packages that it contains, in lower case.
    units: []const Unit,
    /// Entities and packages that it uses, in lower case.
    uses: []const []const u8,
    /// Of its text, to see whether it changed.
    hash: u64 = 0,
};
pub const Unit = struct {
    name: []const u8,
    /// As it is written in the file.
    shown: []const u8,
    entity: bool,
    /// Test benches have none.
    ports: bool = false,
};

pub fn isVhdl(path: []const u8) bool {
    const extension = std.fs.path.extension(path);
    return std.ascii.eqlIgnoreCase(extension, ".vhd") or std.ascii.eqlIgnoreCase(extension, ".vhdl");
}

pub fn scan(arena: Allocator, path: []const u8, text: []const u8) !File {
    const tokens = try unread.split(arena, text);
    var units: std.ArrayList(Unit) = .empty;
    var uses: std.ArrayList([]const u8) = .empty;
    for (tokens, 0..) |t, i| {
        const rest = tokens[i + 1 ..];
        const first = i == 0 or is(tokens[i - 1], ";");
        if (rest.len < 2) break;
        if (first and is(t, "entity") and rest[0].name and is(rest[1], "is")) {
            var unit: Unit = .{ .name = try lower(arena, rest[0].text), .shown = rest[0].text, .entity = true };
            for (rest[2..]) |x| {
                if (is(x, "end")) break;
                if (is(x, "port")) unit.ports = true;
            }
            try units.append(arena, unit);
        } else if (is(t, "package") and first and rest[0].name and is(rest[1], "is")) {
            try units.append(arena, .{ .name = try lower(arena, rest[0].text), .shown = rest[0].text, .entity = false });
        } else if (is(t, "work") and is(rest[0], ".") and rest[1].name) {
            try uses.append(arena, try lower(arena, rest[1].text));
        } else if (is(t, ":") and rest[0].name) {
            // label : name port map (...), with "component" or not
            const j: usize = if (is(rest[0], "component")) 1 else 0;
            if (rest.len > j + 2 and (is(rest[j + 1], "port") or is(rest[j + 1], "generic")) and is(rest[j + 2], "map"))
                try uses.append(arena, try lower(arena, rest[j].text));
        } else if (is(t, "body") and i != 0 and is(tokens[i - 1], "package") and rest[0].name) {
            try uses.append(arena, try lower(arena, rest[0].text));
        }
    }
    return .{ .path = path, .units = units.items, .uses = uses.items, .hash = std.hash.Wyhash.hash(0, text) };
}

fn is(t: Token, text: []const u8) bool {
    return std.ascii.eqlIgnoreCase(t.text, text);
}
fn lower(arena: Allocator, text: []const u8) ![]const u8 {
    return std.ascii.allocLowerString(arena, text);
}

/// Entities with ports that no other one uses, the one that needs most files first.
/// `preferred` files count more: those that the person chose.
pub fn tops(arena: Allocator, files: []const File, preferred: []const []const u8) ![]const []const u8 {
    const Top = struct { shown: []const u8, files: usize, chosen: bool };
    var list: std.ArrayList(Top) = .empty;
    for (files) |*f| for (f.units) |u| {
        if (!u.entity or !u.ports) continue;
        const used = for (files) |*other| {
            // A test bench uses the design, but is not above it.
            const bench = for (other.units) |x| {
                if (x.entity and x.ports) break false;
            } else other.units.len != 0 and other.units[0].entity;
            if (bench) continue;
            const uses = for (other.uses) |x| {
                if (std.mem.eql(u8, x, u.name)) break true;
            } else false;
            if (uses) break true;
        } else false;
        if (used) continue;
        const chosen = has(preferred, f.path);
        try list.append(arena, .{ .shown = u.shown, .files = (try needed(arena, files, u.name, preferred)).len, .chosen = chosen });
    };
    std.mem.sort(Top, list.items, {}, struct {
        fn better(_: void, a: Top, b: Top) bool {
            return if (a.chosen != b.chosen) a.chosen else a.files > b.files;
        }
    }.better);
    const names = try arena.alloc([]const u8, list.items.len);
    for (names, list.items) |*n, t| n.* = t.shown;
    return names;
}

/// The files that this entity needs, with the one that contains it.  Folders often have
/// more than one version of the same thing: then a `preferred` file counts, or else the
/// first.
pub fn needed(arena: Allocator, files: []const File, top: []const u8, preferred: []const []const u8) ![]const []const u8 {
    const in = try arena.alloc(bool, files.len);
    @memset(in, false);
    var open: std.ArrayList([]const u8) = .empty;
    try open.append(arena, try lower(arena, top));
    var i: usize = 0;
    while (i < open.items.len) : (i += 1) {
        const name = open.items[i];
        for (open.items[0..i]) |x| {
            if (std.mem.eql(u8, x, name)) break;
        } else {
            var best: ?usize = null;
            for (files, 0..) |*f, k| for (f.units) |u| {
                if (!std.mem.eql(u8, u.name, name)) continue;
                // One that is there for something else already has it.
                if (best == null or in[k] or (!in[best.?] and has(preferred, f.path) and !has(preferred, files[best.?].path))) best = k;
            };
            for (files, in, 0..) |*f, *taken, k| {
                // A package body, or the architecture of an entity, may be in a file of its own.
                if (taken.* or !(k == best or f.units.len == 0 and has(f.uses, name))) continue;
                taken.* = true;
                try open.appendSlice(arena, f.uses);
            }
        }
    }
    var list: std.ArrayList([]const u8) = .empty;
    for (files, in) |*f, taken| if (taken) try list.append(arena, f.path);
    return list.items;
}

/// Every name that this design uses is in one of the files.  Parts of a chip, such as a
/// PLL, are in none, so this can be false for a good design.
pub fn complete(arena: Allocator, files: []const File, top: []const u8, preferred: []const []const u8) !bool {
    const taken = try needed(arena, files, top, preferred);
    for (files) |*f| {
        if (!has(taken, f.path)) continue;
        for (f.uses) |name| {
            const known = search: for (files) |*other| {
                for (other.units) |u| if (std.mem.eql(u8, u.name, name)) break :search true;
            } else false;
            if (!known) return false;
        }
    }
    return true;
}

fn has(list: []const []const u8, name: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, name)) return true;
    return false;
}

pub const Port = struct { name: []const u8, input: bool, width: u32, clock: bool = false };

/// The ports of an entity, as far as the text alone says it: before GHDL has read it, a
/// width that is calculated is taken as 1.  Empty if there is no such entity.
pub fn ports(arena: Allocator, texts: []const []const u8, entity: []const u8) ![]const Port {
    var list: std.ArrayList(Port) = .empty;
    for (texts) |text| {
        const tokens = try unread.split(arena, text);
        var i = for (tokens, 0..) |t, k| {
            if (k + 2 < tokens.len and is(t, "entity") and is(tokens[k + 1], entity) and is(tokens[k + 2], "is")) break k + 3;
        } else continue;
        while (i + 1 < tokens.len and !is(tokens[i], "port")) : (i += 1) if (is(tokens[i], "end")) break;
        if (i + 1 >= tokens.len or !is(tokens[i], "port")) continue;
        i += 2;
        while (i < tokens.len and !is(tokens[i], ")")) {
            const first = list.items.len;
            while (i < tokens.len and !is(tokens[i], ":")) : (i += 1)
                if (tokens[i].name and !is(tokens[i], "signal")) try list.append(arena, .{ .name = tokens[i].text, .input = true, .width = 1 });
            i += 1;
            if (i >= tokens.len) break;
            const mode = tokens[i];
            const start = i;
            var depth: u32 = 0;
            while (i < tokens.len) : (i += 1) {
                if (is(tokens[i], "(")) depth += 1;
                if (is(tokens[i], ")")) if (depth == 0) break else {
                    depth -= 1;
                };
                if (depth == 0 and is(tokens[i], ";")) break;
            }
            const width = widthOf(tokens[start..i]);
            if (is(mode, "inout")) list.shrinkRetainingCapacity(first);
            for (list.items[first..]) |*p| {
                p.input = !is(mode, "out") and !is(mode, "buffer");
                p.width = width;
            }
            if (i < tokens.len and is(tokens[i], ";")) i += 1;
        }
        break;
    }
    // rising_edge(clk), clk'event
    for (texts) |text| {
        const tokens = try unread.split(arena, text);
        for (tokens, 0..) |t, k| {
            if (k + 2 >= tokens.len) break;
            const name = if ((is(t, "rising_edge") or is(t, "falling_edge")) and is(tokens[k + 1], "(")) tokens[k + 2] else if (is(tokens[k + 1], "'") and is(tokens[k + 2], "event")) t else continue;
            for (list.items) |*p| if (p.input and p.width == 1 and is(name, p.name)) {
                p.clock = true;
            };
        }
    }
    return list.items;
}

pub const Never = struct { line: u32, signal: []const u8 };

/// Edges of a signal that are tested while there is an edge of another one:
///     if rising_edge(clk) then ... if rising_edge(tick) then ...
/// Two signals never change in the same moment if one makes the other, so what is inside
/// never happens.  GHDL makes a constant 0 of it without a word.
pub fn never(arena: Allocator, text: []const u8) ![]const Never {
    const tokens = try unread.split(arena, text);
    var found: std.ArrayList(Never) = .empty;
    // For every open if: the signal whose edge its branch waits for.
    var open: std.ArrayList(?[]const u8) = .empty;
    var i: usize = 0;
    while (i < tokens.len) : (i += 1) {
        const t = tokens[i];
        if (is(t, "process")) open.clearRetainingCapacity();
        if (is(t, "end")) {
            if (i + 1 < tokens.len and is(tokens[i + 1], "if")) {
                _ = open.pop();
                i += 1;
            }
            continue;
        }
        if (is(t, "else") and open.items.len != 0) {
            // Not of "a when b else c"
            if (i > 0 and is(tokens[i - 1], ";")) open.items[open.items.len - 1] = null;
            continue;
        }
        const other = is(t, "elsif");
        if (!other and !is(t, "if")) continue;
        var last = i + 1;
        while (last < tokens.len and !is(tokens[last], "then") and !is(tokens[last], "generate") and !is(tokens[last], ";")) last += 1;
        if (last == tokens.len or !is(tokens[last], "then")) continue;
        if (other) _ = open.pop();
        var edge: ?[]const u8 = null;
        for (tokens[i + 1 .. last], i + 1..) |x, k| {
            if (k + 2 >= last) break;
            const signal = if ((is(x, "rising_edge") or is(x, "falling_edge")) and is(tokens[k + 1], "("))
                tokens[k + 2]
            else if (x.name and is(tokens[k + 1], "'") and is(tokens[k + 2], "event")) x else continue;
            for (open.items) |outer| if (outer) |name| {
                if (!is(signal, name)) try found.append(arena, .{ .line = signal.line, .signal = signal.text });
                break;
            };
            edge = edge orelse signal.text;
        }
        try open.append(arena, edge);
        i = last;
    }
    return found.items;
}

test "an edge inside the edge of another signal" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const list = try never(state.allocator(),
        \\process (clk) begin
        \\  if rising_edge(clk) then
        \\    if reset = '0' then a <= 0;
        \\    elsif rising_edge(tick) then a <= 1; end if;
        \\    if clk'event then b <= 1; end if;
        \\  end if;
        \\  if falling_edge(other) then c <= 1; end if;
        \\end process;
        \\process (clk, reset) begin
        \\  if reset = '1' then a <= 0;
        \\  elsif clk'event and clk = '1' then
        \\    if x then null; else if slow'event then a <= 2; end if; end if;
        \\  end if;
        \\end process;
        \\g : if n = 1 generate process (z) begin if rising_edge(z) then a <= 1; end if; end process; end generate;
    );
    try std.testing.expectEqual(2, list.len);
    try std.testing.expectEqualStrings("tick", list[0].signal);
    try std.testing.expectEqual(4, list[0].line);
    try std.testing.expectEqualStrings("slow", list[1].signal);
}

/// (7 downto 0) is 8.
fn widthOf(tokens: []const Token) u32 {
    for (tokens, 0..) |t, i| {
        if (!is(t, "downto") and !is(t, "to") or i < 2 or i + 2 >= tokens.len) continue;
        if (!is(tokens[i - 2], "(") or !is(tokens[i + 2], ")")) return 1;
        const a = std.fmt.parseInt(u32, tokens[i - 1].text, 10) catch return 1;
        const b = std.fmt.parseInt(u32, tokens[i + 1].text, 10) catch return 1;
        return @min(@max(a, b) - @min(a, b) + 1, 1 << 16);
    }
    return 1;
}

test "ports from the text" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const list = try ports(state.allocator(), &.{
        "entity other is port (x : in bit); end;",
        \\entity Top is
        \\  generic (n : integer := 3);
        \\  port (clk, rst : in std_logic := '0'; -- comment
        \\        sda : inout std_logic;
        \\        HEX0, HEX1 : out std_logic_vector(6 downto 0);
        \\        odd : out std_logic_vector(n - 1 downto 0);
        \\        n2 : in integer range 0 to 7);
        \\end Top;
        \\architecture a of Top is begin process (clk) begin if rising_edge(clk) then end if; end process; end;
    }, "top");
    try std.testing.expectEqual(6, list.len);
    try std.testing.expect(list[0].clock and list[0].input and !list[1].clock);
    try std.testing.expectEqualStrings("HEX1", list[3].name);
    try std.testing.expectEqual(7, list[3].width);
    try std.testing.expect(!list[3].input);
    try std.testing.expectEqual(1, list[4].width);
}

/// How often a design asks whether a signal is '0', and whether it is '1'.
pub const Tested = struct { name: []const u8, zeros: u32 = 0, ones: u32 = 0 };

/// `reset = '0'` tells more about a level than the name does.
pub fn tested(arena: Allocator, texts: []const []const u8) ![]const Tested {
    var list: std.ArrayList(Tested) = .empty;
    for (texts) |text| {
        const tokens = try unread.split(arena, text);
        for (tokens, 0..) |t, i| {
            if (!is(t, "=") or i == 0) continue;
            const after = std.mem.trimStart(u8, text[@intFromPtr(t.text.ptr) - @intFromPtr(text.ptr) + 1 ..], " \t\r\n");
            const zero = std.mem.startsWith(u8, after, "'0'");
            if (!zero and !std.mem.startsWith(u8, after, "'1'")) continue;
            var k = i - 1;
            // btn(2) = '0'
            if (is(tokens[k], ")")) {
                while (k > 0 and !is(tokens[k], "(")) k -= 1;
                k -|= 1;
            }
            // The part of a record is not a port.
            if (!tokens[k].name or (k > 0 and is(tokens[k - 1], "."))) continue;
            const one = for (list.items) |*x| {
                if (is(tokens[k], x.name)) break x;
            } else new: {
                try list.append(arena, .{ .name = tokens[k].text });
                break :new &list.items[list.items.len - 1];
            };
            if (zero) one.zeros += 1 else one.ones += 1;
        }
    }
    return list.items;
}

test "how ports are tested" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const list = try tested(state.allocator(), &.{"if Reset = '0' then x <= '1'; elsif old = '1' and btn(2)='0' and RESET ='0' then y := '0'; elsif r.go = '1' then"});
    try std.testing.expectEqual(3, list.len);
    try std.testing.expectEqualStrings("Reset", list[0].name);
    try std.testing.expectEqual(2, list[0].zeros);
    try std.testing.expectEqual(1, list[1].ones);
    try std.testing.expectEqualStrings("btn", list[2].name);
}

test "finds the whole design and its files" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const files = [_]File{
        try scan(a, "sync.vhd", "library ieee; use ieee.std_logic_1164.all;\nentity Sync is port (clk : in bit); end; architecture a of Sync is begin end;"),
        try scan(a, "types.vhd", "package Types is type t is (a, b); end;"),
        try scan(a, "body.vhd", "package body types is end;"),
        try scan(a, "game.vhd", "use work.types.all; entity Game is port (clk : in bit); end; architecture a of Game is begin s : sync port map (clk); end;"),
        try scan(a, "tb.vhd", "entity tb is end; architecture a of tb is begin g : entity work.game port map (clk); end;"),
        try scan(a, "other.vhd", "entity other is port (x : in bit); end;"),
    };
    const found = try tops(a, &files, &.{});
    try std.testing.expectEqual(2, found.len);
    try std.testing.expectEqualStrings("Game", found[0]);
    try std.testing.expectEqualStrings("other", (try tops(a, &files, &.{"other.vhd"}))[0]);
    const need = try needed(a, &files, "Game", &.{});
    try std.testing.expectEqual(4, need.len);
    try std.testing.expectEqualStrings("body.vhd", need[2]);
    // Two versions of the same entity
    const twice = files ++ [_]File{try scan(a, "sync old.vhd", "entity sync is port (clk : in bit); end; architecture a of sync is begin end;")};
    try std.testing.expectEqual(4, (try needed(a, &twice, "Game", &.{})).len);
    const old = try needed(a, &twice, "Game", &.{"sync old.vhd"});
    try std.testing.expectEqual(4, old.len);
    try std.testing.expectEqualStrings("sync old.vhd", old[3]);
}
