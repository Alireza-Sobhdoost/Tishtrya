// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Finds out what never has to be calculated because a simple condition is false.
//!
//!     if state = MAKE_MAZE then                   -- quiet, no logic behind it
//!         if maze(x + step(random))(y) = '0' then  -- busy: random changes in every clock
//!             maze(x)(y) <= '1';                   -- hundreds of registers
//!
//! A register takes its input when its condition is true: here state = MAKE_MAZE and the
//! other thing.  Without gates, the condition of each register is calculated whenever
//! something in it changes, for the whole game, although the maze was finished long ago.
//!
//! So a condition is taken apart: "a and b and c" are three parts, and all must hold.
//! Parts with nearly no logic behind them that many registers share are a gate.  Only
//! while it is open, the rest is calculated.  A closed gate already says that the whole
//! condition is false, so the result is always the same.
//!
//! Which part makes a good gate?  One that is false most of the time.  The record of the
//! first clocks (see cuts.zig) also says how often each simple part held.  Every register
//! follows the part that held least often, and if none was false for at least a third of the
//! time, there is no gate: one that is always open only costs time.
//!
//! compile.zig, shader.zig and cuda.zig use this.
const std = @import("std");
const Allocator = std.mem.Allocator;
const compile = @import("compile.zig");
const cuts = @import("cuts.zig");
const engine = @import("engine.zig");
const Compiler = compile.Compiler;
const Level = engine.Level;
const Operand = engine.Operand;

const none = std.math.maxInt(u32);
/// A part with more steps behind it than this is not simple.  In three games, simple parts
/// had up to 8 and all others 10 or more.
const simple = 8;
/// So many registers must share a part.  A gate may have fewer: to ask it costs no more than
/// one condition, and what is behind it may be a lot.
const shared = 8;
const most_parts = 64;

pub const Gate = struct {
    /// All must hold ...
    parts: []const Level,
    /// ... or this: a reset that does not wait for the condition.
    reset: ?Level,
    /// Pending word that remembers whether it is open.
    word: u32,
};

/// One bit of a value, and what it must be.
const Part = struct { word: u32, shift: u6, high: bool };

/// The simple parts that enough registers share.  Always the same for the same design.
const Candidates = struct {
    parts: std.AutoArrayHashMapUnmanaged(Part, void) = .empty,
    /// How many registers have each of them
    users: []const u32,
    /// Those of every bank, as numbers in `parts`
    of_bank: []const []const u32,
};

fn candidates(c: *Compiler) !Candidates {
    const arena = c.arena;
    const e = c.e;
    var f: Finder = .{ .c = c, .always = try arena.alloc(bool, e.steps.len), .seen = try arena.alloc(u32, e.steps.len) };
    @memset(f.always, false);
    @memset(f.seen, 0);
    // What is calculated in any case.
    for (e.clocks) |*k| try f.need(&k.from);
    for (e.registers) |*r| {
        for ([_]?Level{ r.async_reset, r.sync_reset }) |level| if (level) |*l| try f.need(&l.from);
        if (r.load) |*o| try f.need(o);
    }
    for (e.writes) |*w| try f.need(&w.enable);
    for (e.outputs) |*p| try f.need(&p.value);

    const lists = try arena.alloc([]const Part, c.banks.items.len);
    var users: std.AutoArrayHashMapUnmanaged(Part, u32) = .empty;
    for (c.banks.items, lists) |*b, *to| {
        to.* = &.{};
        if (b.write != null) continue;
        const enable = e.registers[b.registers.items[0]].enable orelse continue;
        const parts = (try f.partsOf(&enable)) orelse continue;
        var some: std.ArrayList(Part) = .empty;
        for (parts) |p| if (try f.isSimple(p)) {
            try some.append(arena, p);
            const n = try users.getOrPutValue(arena, p, 0);
            n.value_ptr.* += @intCast(b.registers.items.len);
        };
        to.* = some.items;
    }
    var found: Candidates = .{ .users = &.{}, .of_bank = &.{} };
    var many: std.ArrayList(u32) = .empty;
    for (users.keys(), users.values()) |p, n| if (n >= shared) {
        try found.parts.put(arena, p, {});
        try many.append(arena, n);
    };
    found.users = many.items;
    const of_bank = try arena.alloc([]const u32, lists.len);
    for (lists, of_bank) |list, *to| {
        var numbers: std.ArrayList(u32) = .empty;
        for (list) |p| if (found.parts.getIndex(p)) |i| try numbers.append(arena, @intCast(i));
        to.* = numbers.items;
    }
    found.of_bank = of_bank;
    return found;
}

/// The parts to watch while the first clocks are recorded.
pub fn watch(c: *Compiler) ![]const Level {
    const found = try candidates(c);
    const levels = try c.arena.alloc(Level, found.parts.count());
    for (levels, found.parts.keys()) |*to, p| to.* = try levelOf(c.arena, p);
    return levels;
}

/// Gives `gate` to the banks that get one, and puts banks with the same gate together.
/// Before the steps are sorted.
pub fn find(c: *Compiler, record: ?*const cuts.Record) !void {
    const arena = c.arena;
    const e = c.e;
    const found = try candidates(c);
    const parts = found.parts.keys();

    // Without a record any of them may be good.
    const held = if (record) |r| r.held else &.{};
    // A part that holds in every other clock is still good: many boards have a 50 MHz
    // clock and a pixel in every second one.
    const limit = if (record) |r| r.moments() * 2 / 3 else 0;
    var groups: std.StringArrayHashMapUnmanaged(Group) = .empty;
    for (c.banks.items, found.of_bank, 0..) |*b, list, number| {
        var best: ?u32 = null;
        for (list) |i| {
            if (held.len != 0 and held[i] >= limit) continue;
            const old = best orelse {
                best = i;
                continue;
            };
            if (held.len == 0 or held[i] == held[old]) {
                if (found.users[i] > found.users[old]) best = i;
            } else if (held[i] < held[old]) best = i;
        }
        const first = best orelse continue;
        const r = &e.registers[b.registers.items[0]];
        var key: std.Io.Writer.Allocating = .init(arena);
        try key.writer.print("{d} {} {d}", .{ b.clock, b.rising, first });
        if (resetOf(r)) |*l| {
            try key.writer.print(" {}", .{l.active_high});
            try c.writeOperand(&key.writer, &l.from);
        }
        const group = try groups.getOrPutValue(arena, key.written(), .{});
        try group.value_ptr.banks.append(arena, @intCast(number));
        group.value_ptr.registers += b.registers.items.len;
    }

    var gates: std.ArrayList(Gate) = .empty;
    var all: std.ArrayList(Group) = .empty;
    try all.appendSlice(arena, groups.values());
    while (all.pop()) |whole| {
        // A few registers without a part that all others have must not take it from them.
        if (try mostHave(c, &found, &whole, held, if (record) |r| r.moments() else 0)) |part| {
            var with: Group = .{};
            var without: Group = .{};
            for (whole.banks.items) |number| {
                const to = if (std.mem.indexOfScalar(u32, found.of_bank[number], part) != null) &with else &without;
                try to.banks.append(arena, number);
                to.registers += c.banks.items[number].registers.items.len;
            }
            try all.append(arena, without);
            try all.append(arena, with);
            continue;
        }
        // Everything that all of them have in common, unless it was never false.  A part that
        // holds nearly always may be false just when the others hold.
        var levels: std.ArrayList(Level) = .empty;
        const banks = whole.banks.items;
        for (found.of_bank[banks[0]]) |i| {
            if (held.len != 0 and held[i] == record.?.moments()) continue;
            for (banks[1..]) |number| {
                if (std.mem.indexOfScalar(u32, found.of_bank[number], i) == null) break;
            } else try levels.append(arena, try levelOf(arena, parts[i]));
        }
        for (banks) |number| c.banks.items[number].gate = @intCast(gates.items.len);
        try gates.append(arena, .{
            .parts = levels.items,
            .reset = resetOf(&e.registers[c.banks.items[banks[0]].registers.items[0]]),
            .word = c.newPending(1),
        });
    }
    c.gates = gates.items;
    // Those without a gate first, each kind in its old order.
    std.mem.sort(Compiler.Bank, c.banks.items, {}, struct {
        fn less(_: void, x: Compiler.Bank, y: Compiler.Bank) bool {
            return x.gate +% 1 < y.gate +% 1;
        }
    }.less);
}

const Group = struct { banks: std.ArrayList(u32) = .empty, registers: usize = 0 };

/// A part that at least three of four registers here have, but not all.
fn mostHave(c: *Compiler, found: *const Candidates, group: *const Group, held: []const u32, moments: usize) !?u32 {
    const count = try c.arena.alloc(usize, found.parts.count());
    defer c.arena.free(count);
    @memset(count, 0);
    for (group.banks.items) |number| for (found.of_bank[number]) |i| {
        count[i] += c.banks.items[number].registers.items.len;
    };
    for (count, 0..) |n, i| {
        if (held.len != 0 and held[i] == moments) continue;
        if (n < group.registers and n * 4 >= group.registers * 3) return @intCast(i);
    }
    return null;
}

fn resetOf(r: *const engine.Register) ?Level {
    return if (r.enable_first) null else r.sync_reset;
}

fn levelOf(arena: Allocator, p: Part) !Level {
    const pieces = try arena.dupe(Operand.Piece, &.{.{ .word = p.word, .shift = p.shift, .to_shift = 0, .to_word = 0, .mask = 1 }});
    return .{ .from = .{ .width = 1, .constant = &.{0}, .pieces = pieces }, .active_high = p.high };
}

const Finder = struct {
    c: *Compiler,
    /// Steps that run in any case
    always: []bool,
    /// The last search that came to each step
    seen: []u32,
    search: u32 = 0,
    known: std.AutoHashMapUnmanaged(Part, bool) = .empty,
    parts: std.AutoArrayHashMapUnmanaged(Part, void) = .empty,

    fn need(f: *Finder, o: *const Operand) !void {
        var stack: std.ArrayList(u32) = .empty;
        try f.c.pushSteps(&stack, o);
        while (stack.pop()) |step| {
            if (f.always[step]) continue;
            f.always[step] = true;
            var operands: Compiler.Operands = .{ .step = &f.c.e.steps[step] };
            while (operands.next()) |x| try f.c.pushSteps(&stack, x);
        }
    }

    /// Whether it takes only a few steps more than those that run in any case.
    fn isSimple(f: *Finder, p: Part) !bool {
        const known = try f.known.getOrPut(f.c.arena, p);
        if (known.found_existing) return known.value_ptr.*;
        f.search += 1;
        var stack: std.ArrayList(u32) = .empty;
        const first = f.c.values[p.word].step;
        if (first != none) try stack.append(f.c.arena, first);
        var count: usize = 0;
        while (stack.pop()) |step| {
            if (f.always[step] or f.seen[step] == f.search) continue;
            f.seen[step] = f.search;
            count += 1;
            if (count > simple) break;
            var operands: Compiler.Operands = .{ .step = &f.c.e.steps[step] };
            while (operands.next()) |x| try f.c.pushSteps(&stack, x);
        }
        known.value_ptr.* = count <= simple;
        return count <= simple;
    }

    /// Everything that must hold, or null if it cannot be taken apart.
    fn partsOf(f: *Finder, l: *const Level) !?[]const Part {
        f.parts.clearRetainingCapacity();
        if (l.from.width != 1 or !try f.split(&l.from, 0, l.active_high, 0)) return null;
        return if (f.parts.count() < 2) null else try f.c.arena.dupe(Part, f.parts.keys());
    }

    /// Bit `i` of an operand must be `high`.  Returns false if that can never be, or if
    /// there are too many parts.
    fn split(f: *Finder, o: *const Operand, i: u32, high: bool, depth: u32) error{OutOfMemory}!bool {
        const p = for (o.pieces) |*p| {
            const at = p.to_word * 64 + p.to_shift;
            if (i >= at and i < at + @popCount(p.mask)) break Part{ .word = p.word, .shift = @intCast(p.shift + (i - at)), .high = high };
        } else return (o.constant[i / 64] >> @intCast(i % 64) & 1 != 0) == high;
        if (depth < most_parts) if (try f.splitStep(p, depth + 1)) |answer| return answer;
        try f.parts.put(f.c.arena, p, {});
        return f.parts.count() <= most_parts;
    }

    /// Returns null if this bit is a part of its own.
    fn splitStep(f: *Finder, p: Part, depth: u32) !?bool {
        const v = &f.c.values[p.word];
        if (v.step == none) return null;
        const s = &f.c.e.steps[v.step];
        if (s.memory != engine.no_memory) return null;
        const i = (p.word - v.first) * 64 + p.shift;
        const high = p.high;
        const narrow = i < s.a.width; // no bits that were added in front
        switch (s.kind) {
            .not => if (narrow) return try f.split(&s.a, i, !high, depth),
            .pos => if (narrow) return try f.split(&s.a, i, high, depth),
            .@"and", .@"or" => if (narrow and i < s.b.width and high == (s.kind == .@"and"))
                return try f.split(&s.a, i, high, depth) and try f.split(&s.b, i, high, depth),
            else => {},
        }
        if (s.kind == .mux and s.choices.len == 1 and i < s.a.width and i < s.choices[0].width) {
            // "s and x" is often written as a choice between x and 0.
            const chosen = &s.choices[0];
            if (isNumber(chosen, i, !high)) return try f.split(&s.s, 0, false, depth) and try f.split(&s.a, i, high, depth);
            if (isNumber(&s.a, i, !high)) return try f.split(&s.s, 0, true, depth) and try f.split(chosen, i, high, depth);
            return null;
        }
        // The rest gives one bit.
        if (i != 0) return null;
        switch (s.kind) {
            .reduce_and => if (high or s.a.width == 1) return try f.all(&s.a, high, depth),
            .reduce_or, .reduce_bool => if (!high or s.a.width == 1) return try f.all(&s.a, high, depth),
            .logic_not => if (high or s.a.width == 1) return try f.all(&s.a, !high, depth),
            .logic_and => if (high and s.a.width == 1 and s.b.width == 1) return try f.all(&s.a, true, depth) and try f.all(&s.b, true, depth),
            .logic_or => if (!high) return try f.all(&s.a, false, depth) and try f.all(&s.b, false, depth),
            else => {},
        }
        return null;
    }

    fn all(f: *Finder, o: *const Operand, high: bool, depth: u32) !bool {
        for (0..o.width) |i| if (!try f.split(o, @intCast(i), high, depth)) return false;
        return true;
    }

    fn isNumber(o: *const Operand, i: u32, high: bool) bool {
        for (o.pieces) |*p| {
            const at = p.to_word * 64 + p.to_shift;
            if (i >= at and i < at + @popCount(p.mask)) return false;
        }
        return (o.constant[i / 64] >> @intCast(i % 64) & 1 != 0) == high;
    }
};
