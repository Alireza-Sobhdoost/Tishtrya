// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Registers that feed themselves without waiting for a clock:
//!
//!     if start = '0' then r <= next(r); elsif rising_edge(clk) then ...
//!
//! Some designs do this to get a random number.  On a real board it runs freely, and
//! nobody can say where it stops.  In a simulator it never settles.  Here it makes one
//! step per clock of the board, so the same run always gives the same numbers.
//!
//! Each such register becomes two others, and `r` is one xor the other.  Whoever writes,
//! changes only its own one, so that the xor gives the new value:
//!
//!     by_clock  follows the clock of `r`, while start = '1'
//!     by_load   follows the clock of the board, while start = '0'
//!
//! A register that loads something else (`r <= other`) stays as it is, and a latch
//! becomes such a register.
const std = @import("std");
const Allocator = std.mem.Allocator;
const nl = @import("netlist.zig");
const Bit = nl.Bit;
const Cell = nl.Cell;
const Netlist = nl.Netlist;

const none = std.math.maxInt(u32);

/// Replaces every register that feeds itself.  Everything new lives in `arena`.
pub fn replace(arena: Allocator, n: *Netlist, problem: *nl.Problem) !void {
    const cells = try arena.dupe(Cell, n.cells);
    for (cells) |*c| if (c.kind == .dlatch) {
        c.* = try fromLatch(arena, c);
    };
    n.cells = cells;
    for (n.cells) |*c| {
        if (isLoad(c)) break;
    } else return;
    var b: Builder = .{ .arena = arena, .n = n, .driver = try arena.alloc(u32, n.names.len), .seen = try arena.alloc(u32, n.cells.len) };
    @memset(b.driver, none);
    @memset(b.seen, none);
    for (n.cells, 0..) |*c, i| for (c.pins) |p| if (p.output) for (p.bits) |x| {
        if (!x.isConst()) b.driver[@intFromEnum(x)] = @intCast(i);
    };
    try b.names.appendSlice(arena, n.names);
    try b.initial.appendSlice(arena, n.initial);
    for (n.cells, 0..) |*c, i| {
        if (!isLoad(c)) {
            try b.cells.append(arena, c.*);
            continue;
        }
        const number: u32 = @intCast(i);
        @memset(b.seen, none);
        if (!try b.reaches(c.pin("AD"), number) and !try b.reaches(c.pin("ALOAD"), number)) {
            try b.cells.append(arena, c.*);
            continue;
        }
        @memset(b.seen, none);
        const board = try b.boardClock(c.pin("CLK")[0], number) orelse {
            problem.text = try std.fmt.allocPrint(arena, "register {s} feeds itself without a clock, and its clock does not come from an input", .{c.name});
            return error.BadNetlist;
        };
        try b.split(c, board);
    }
    n.cells = b.cells.items;
    n.names = b.names.items;
    n.initial = b.initial.items;
}

/// A latch is a register that only loads: its clock never moves.
fn fromLatch(arena: Allocator, c: *const Cell) !Cell {
    const polarity: []const u8 = if (c.param("EN_POLARITY") == 1) "1" else "0";
    return .{
        .name = c.name,
        .kind = .aldff,
        .pins = try arena.dupe(nl.Pin, &.{
            .{ .name = "CLK", .output = false, .bits = try arena.dupe(Bit, &.{.zero}) },
            .{ .name = "ALOAD", .output = false, .bits = c.pin("EN") },
            .{ .name = "AD", .output = false, .bits = c.pin("D") },
            .{ .name = "D", .output = false, .bits = c.pin("Q") },
            .{ .name = "Q", .output = true, .bits = c.pin("Q") },
        }),
        .params = try arena.dupe(nl.Param, &.{
            .{ .name = "WIDTH", .value = try std.fmt.allocPrint(arena, "{b}", .{c.param("WIDTH")}) },
            .{ .name = "CLK_POLARITY", .value = "1" },
            .{ .name = "ALOAD_POLARITY", .value = polarity },
        }),
    };
}

fn isLoad(c: *const Cell) bool {
    return c.kind == .aldff or c.kind == .aldffe;
}

const Builder = struct {
    arena: Allocator,
    n: *const Netlist,
    /// The cell that drives each net, or none for the inputs.
    driver: []u32,
    seen: []u32,
    cells: std.ArrayList(Cell) = .empty,
    names: std.ArrayList([]const u8) = .empty,
    initial: std.ArrayList(Bit) = .empty,

    /// The input that the clock at `bit` is made from.
    fn boardClock(b: *Builder, bit: Bit, mark: u32) Allocator.Error!?Bit {
        if (bit.isConst()) return null;
        const i = b.driver[@intFromEnum(bit)];
        if (i == none) return bit;
        if (b.seen[i] == mark) return null;
        b.seen[i] = mark;
        const c = &b.n.cells[i];
        if (c.kind.isRegister()) return b.boardClock(c.pin("CLK")[0], mark);
        for (c.pins) |p| if (!p.output) for (p.bits) |x| if (try b.boardClock(x, mark)) |found| return found;
        return null;
    }

    /// Whether `bits` depend on the register `target` without a clock in between.
    fn reaches(b: *Builder, bits: []const Bit, target: u32) Allocator.Error!bool {
        var list: std.ArrayList(u32) = .empty;
        defer list.deinit(b.arena);
        try b.follow(bits, target, &list);
        while (list.pop()) |i| {
            if (i == target) return true;
            const c = &b.n.cells[i];
            if (isLoad(c)) {
                for ([_][]const u8{ "AD", "ALOAD" }) |name| try b.follow(c.pin(name), target, &list);
            } else if (c.kind == .mem_v2) {
                try b.follow(c.pin("RD_ADDR"), target, &list);
            } else if (!c.kind.isRegister()) for (c.pins) |p| {
                if (!p.output) try b.follow(p.bits, target, &list);
            };
        }
        return false;
    }

    fn follow(b: *Builder, bits: []const Bit, mark: u32, list: *std.ArrayList(u32)) !void {
        for (bits) |x| if (!x.isConst()) {
            const i = b.driver[@intFromEnum(x)];
            if (i == none or b.seen[i] == mark) continue;
            b.seen[i] = mark;
            try list.append(b.arena, i);
        };
    }

    fn split(b: *Builder, c: *const Cell, board: Bit) !void {
        const q = c.pin("Q");
        const width = q.len;
        const loads = if (c.param("ALOAD_POLARITY") == 1) c.pin("ALOAD") else try b.logic(.not, c, &.{c.pin("ALOAD")}, null);
        var clocked = try b.logic(.not, c, &.{loads}, null);
        if (c.kind == .aldffe) {
            const enable = if (c.param("EN_POLARITY") == 1) c.pin("EN") else try b.logic(.not, c, &.{c.pin("EN")}, null);
            clocked = try b.logic(.@"and", c, &.{ clocked, enable }, null);
        }
        const by_clock = try b.nets(width);
        const by_load = try b.nets(width);
        for (q, by_clock, by_load) |from, one, other| {
            b.initial.items[@intFromEnum(one)] = b.initial.items[@intFromEnum(from)];
            b.initial.items[@intFromEnum(other)] = .zero;
            b.initial.items[@intFromEnum(from)] = .undefined_value;
        }
        try b.register(c, "clock", c.pin("CLK"), c.param("CLK_POLARITY"), clocked, try b.logic(.xor, c, &.{ c.pin("D"), by_load }, null), by_clock);
        try b.register(c, "load", try b.arena.dupe(Bit, &.{board}), 1, loads, try b.logic(.xor, c, &.{ c.pin("AD"), by_clock }, null), by_load);
        _ = try b.logic(.xor, c, &.{ by_clock, by_load }, q);
    }

    fn nets(b: *Builder, count: usize) ![]Bit {
        const new = try b.arena.alloc(Bit, count);
        for (new) |*x| {
            x.* = @enumFromInt(b.names.items.len);
            try b.names.append(b.arena, "");
            try b.initial.append(b.arena, .undefined_value);
        }
        return new;
    }

    /// One or two inputs of the same width.  Without `to`, the result gets new nets.
    fn logic(b: *Builder, kind: nl.Kind, c: *const Cell, from: []const []const Bit, to: ?[]const Bit) ![]const Bit {
        const y = to orelse try b.nets(from[0].len);
        const width = try b.number(y.len);
        const pins = [_]nl.Pin{
            .{ .name = "Y", .output = true, .bits = y },
            .{ .name = "A", .output = false, .bits = from[0] },
            .{ .name = "B", .output = false, .bits = from[from.len - 1] },
        };
        const params = [_]nl.Param{
            .{ .name = "Y_WIDTH", .value = width },
            .{ .name = "A_WIDTH", .value = width },
            .{ .name = "B_WIDTH", .value = width },
        };
        try b.add(c, @tagName(kind), kind, pins[0 .. from.len + 1], params[0 .. from.len + 1]);
        return y;
    }

    fn register(b: *Builder, c: *const Cell, what: []const u8, clock: []const Bit, polarity: u32, enable: []const Bit, d: []const Bit, q: []const Bit) !void {
        try b.add(c, what, .dffe, &.{
            .{ .name = "CLK", .output = false, .bits = clock },
            .{ .name = "EN", .output = false, .bits = enable },
            .{ .name = "D", .output = false, .bits = d },
            .{ .name = "Q", .output = true, .bits = q },
        }, &.{
            .{ .name = "WIDTH", .value = try b.number(q.len) },
            .{ .name = "CLK_POLARITY", .value = try b.number(polarity) },
            .{ .name = "EN_POLARITY", .value = "1" },
        });
    }

    fn add(b: *Builder, c: *const Cell, what: []const u8, kind: nl.Kind, pins: []const nl.Pin, params: []const nl.Param) !void {
        try b.cells.append(b.arena, .{
            .name = try std.fmt.allocPrint(b.arena, "{s}.{s}", .{ c.name, what }),
            .kind = kind,
            .pins = try b.arena.dupe(nl.Pin, pins),
            .params = try b.arena.dupe(nl.Param, params),
        });
    }

    /// Parameters are binary text.
    fn number(b: *Builder, x: usize) ![]const u8 {
        return std.fmt.allocPrint(b.arena, "{b}", .{x});
    }
};
