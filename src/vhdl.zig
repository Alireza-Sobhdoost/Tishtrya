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
