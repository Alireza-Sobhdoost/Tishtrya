// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! What Tishtrya would tell the person about their design: waste, slow logic, probable
//! mistakes, and things that are good to know.
//!
//! It comes from what GHDL and Yosys said while the netlist was made (build.log, where
//! every warning is a line "Warning: ...:" with places under it), and from the netlist.
const std = @import("std");
const Allocator = std.mem.Allocator;
const nl = @import("netlist.zig");
const analysis = @import("analysis.zig");
const board = @import("board.zig");
const engine = @import("engine.zig");

pub const Kind = enum {
    mistake,
    waste,
    speed,
    note,

    pub fn title(k: Kind) []const u8 {
        return switch (k) {
            .mistake => "Careful",
            .waste => "Waste",
            .speed => "Speed",
            .note => "Good to know",
        };
    }
};

pub const Advice = struct {
    kind: Kind,
    text: []const u8,
    /// Name of a file without its folder, if there is one.
    file: []const u8 = "",
    line: u32 = 0,
    signals: []const []const u8 = &.{},
    /// A part of the design can never run.
    stuck: bool = false,
};

const Warning = struct { has: []const u8, kind: Kind, text: []const u8, stuck: bool = false };
/// Which words of a warning in build.log mean what.
const warnings = [_]Warning{
    .{ .has = "never happens", .kind = .mistake, .stuck = true, .text = "This waits for the edge of a signal while it is already at the edge of another one. That never happens, so everything in this branch stands still, in a VHDL simulator as well. Instead, keep the old value in a register and compare: tick = '1' and tick_old = '0'." },
    .{ .has = "nothing reads them", .kind = .waste, .text = "Nobody reads these signals. They cost logic and do nothing." },
    .{ .has = "latches", .kind = .mistake, .text = "These keep their old value in some cases (a latch). Usually a branch of an if or a case is missing." },
    .{ .has = "feeds itself", .kind = .mistake, .text = "A register here feeds itself without waiting for a clock. On a real board it runs freely, like a random number." },
};

/// More steps of logic than this between two registers are worth a word.
const deep = 60;

/// Everything returned lives in `arena`.
pub fn make(arena: Allocator, log: []const u8, n: *const nl.Netlist, a: *const analysis.Analysis, e: *const engine.Engine, b: ?*const board.Board) ![]const Advice {
    var list: std.ArrayList(Advice) = .empty;
    try fromLog(arena, log, &list);
    for (a.clocks) |c| if (!c.from_input) try list.append(arena, .{
        .kind = .mistake,
        .text = try std.fmt.allocPrint(arena, "{s} is a clock made by logic. On a real board that is unreliable. Better: one clock for everything, and an enable signal.", .{c.name}),
        .signals = try arena.dupe([]const u8, &.{c.name}),
    });
    if (a.depth > deep) {
        var slow: []const u8 = "";
        var most: u32 = 0;
        for (a.outputs) |o| if (o.depth > most) {
            most = o.depth;
            slow = o.name;
        };
        try list.append(arena, .{
            .kind = .speed,
            .text = try std.fmt.allocPrint(arena, "The longest path has {d} steps of logic. Divide the work over several clocks to allow a faster clock.", .{a.depth}),
            .signals = if (slow.len == 0) &.{} else try arena.dupe([]const u8, &.{slow}),
        });
    }
    if (b) |x| if (x.unused.len != 0) {
        var names: std.ArrayList([]const u8) = .empty;
        for (x.unused) |p| try names.append(arena, e.inputs[p.port].name);
        try list.append(arena, .{ .kind = .note, .text = "These inputs are not connected to the board. They are always 0.", .signals = names.items });
    };
    var fleeting: std.ArrayList([]const u8) = .empty;
    for (n.cells) |*c| if (c.fleeting) {
        const q = c.pin("Q");
        if (q.len == 0 or q[0].isConst()) continue;
        const name = n.nameOf(q[0]);
        if (name.len != 0 and !isMade(name)) try fleeting.append(arena, name);
    };
    if (fleeting.items.len != 0) try list.append(arena, .{
        .kind = .note,
        .text = "These always get a new value before they are used, so they need no memory.",
        .signals = fleeting.items,
    });
    return list.items;
}

/// Names that synthesis made up: n123, or anything with a dot and such a name.
fn isMade(name: []const u8) bool {
    const last = if (std.mem.lastIndexOfScalar(u8, name, '.')) |i| name[i + 1 ..] else name;
    return last.len > 1 and last[0] == 'n' and std.mem.trimEnd(u8, last[1..], "0123456789").len == 0;
}

fn fromLog(arena: Allocator, log: []const u8, list: *std.ArrayList(Advice)) !void {
    var lines = std.mem.splitScalar(u8, log, '\n');
    var now: ?Warning = null;
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "Warning:")) {
            now = for (warnings) |w| {
                if (std.mem.indexOf(u8, line, w.has) != null) break w;
            } else .{ .has = "", .kind = .note, .text = std.mem.trimEnd(u8, std.mem.trim(u8, line["Warning:".len..], " "), ":") };
            continue;
        }
        const w = now orelse continue;
        if (!std.mem.startsWith(u8, line, "  ")) continue;
        // "  game.vhd:12: "name"", where the name may be missing
        var words = std.mem.splitScalar(u8, line[2..], ':');
        const file = words.next().?;
        const number = std.fmt.parseInt(u32, words.next() orelse continue, 10) catch continue;
        const name = std.mem.trim(u8, words.rest(), " \"");
        const last: ?*Advice = if (list.items.len == 0) null else &list.items[list.items.len - 1];
        if (last) |x| if (x.text.ptr == w.text.ptr and std.mem.eql(u8, x.file, file)) {
            if (name.len != 0) x.signals = try std.mem.concat(arena, []const u8, &.{ x.signals, &.{name} });
            continue;
        };
        try list.append(arena, .{ .kind = w.kind, .text = w.text, .file = file, .line = number, .stuck = w.stuck, .signals = if (name.len == 0) &.{} else try arena.dupe([]const u8, &.{name}) });
    }
}

test "advice from the build log" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    var list: std.ArrayList(Advice) = .empty;
    try fromLog(state.allocator(),
        \\Warning: a register feeds itself without waiting for a clock. On a real board it runs
        \\freely, like a random number. Here it makes one step per clock of the board:
        \\  spin.vhd:12
        \\Warning: these get a value, but nothing reads them:
        \\  game.vhd:12: "a"
        \\  game.vhd:14: "b"
        \\  other.vhd:3: "c"
    , &list);
    try std.testing.expectEqual(3, list.items.len);
    try std.testing.expectEqual(Kind.mistake, list.items[0].kind);
    try std.testing.expectEqual(12, list.items[1].line);
    try std.testing.expectEqual(2, list.items[1].signals.len);
    try std.testing.expectEqualStrings("c", list.items[2].signals[0]);
}
