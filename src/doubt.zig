// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! The values of fleeting registers, for people and agents who ask.
//!
//! When many pieces of time run at once, nobody checks how the fleeting registers begin
//! (see fleeting.zig).  Nothing else can be wrong because of that, but their own values
//! can.  So if somebody asks for one, the last part of the time runs again, twice: with
//! all their bits 0 at the start, and with all bits 1.
//!
//! In every clock, such a register either gets the same new value in both runs, or keeps
//! its old one in both.  That is proven.  So if both runs end with the same value, every
//! other start would end with it too, and it is the right one.  If not, the register had
//! no new value in all that time.  Then we say that we do not know.
const std = @import("std");
const Allocator = std.mem.Allocator;
const engine = @import("engine.zig");
const Engine = engine.Engine;
const Run = @import("run.zig").Run;

/// At least so many clocks run again, if there were so many: about two pictures.
const span = 1 << 20;

const Moment = struct { values: []u64, levels: []u64, random_value: u32, clock: u64, known: bool };

pub const Doubt = struct {
    arena: Allocator,
    /// The registers this is about.
    registers: []const engine.Register,
    /// Which of them may have a wrong value now.
    wrong: []bool,
    /// The older one first.  `count` of them are filled.
    past: [2]Moment = undefined,
    count: usize = 0,
    copy: ?Run = null,

    pub fn init(arena: Allocator, r: *const Run) !Doubt {
        var list: std.ArrayList(engine.Register) = .empty;
        for (r.engine.registers) |x| if (x.fleeting) try list.append(arena, x);
        const wrong = try arena.alloc(bool, list.items.len);
        @memset(wrong, false);
        var d: Doubt = .{ .arena = arena, .registers = list.items, .wrong = wrong };
        if (list.items.len != 0) for (&d.past) |*m| {
            m.* = .{ .values = try arena.alloc(u64, r.engine.values.len), .levels = try arena.alloc(u64, r.levels.len), .random_value = 0, .clock = 0, .known = false };
        };
        return d;
    }

    pub fn any(d: *const Doubt) bool {
        return std.mem.indexOfScalar(bool, d.wrong, true) != null;
    }

    /// Call it before `r` runs on.
    pub fn before(d: *Doubt, r: *const Run, clock: u64) void {
        if (d.registers.len == 0) return;
        if (d.count != 0 and clock - d.past[d.count - 1].clock < span) return;
        if (d.count == 2) std.mem.swap(Moment, &d.past[0], &d.past[1]) else d.count += 1;
        const m = &d.past[d.count - 1];
        r.engine.save(m.values);
        @memcpy(m.levels, r.levels);
        m.random_value = r.random_value;
        m.clock = clock;
        m.known = !d.any();
    }

    /// Call it after many pieces ran at once.
    pub fn spread(d: *Doubt) void {
        @memset(d.wrong, true);
    }

    /// Call it when an input changes, or after a jump to another state.
    pub fn forget(d: *Doubt) void {
        d.count = 0;
    }

    /// Finds out as many values as possible, and puts them into `r`.
    pub fn resolve(d: *Doubt, r: *Run, clock: u64) !void {
        if (!d.any() or d.count == 0) return;
        const from = if (d.count == 2 and !d.past[1].known) &d.past[0] else &d.past[d.count - 1];
        if (d.copy == null) d.copy = try r.clone(d.arena);
        const copy = &d.copy.?;
        const ends = try std.heap.smp_allocator.alloc(u64, r.engine.values.len);
        defer std.heap.smp_allocator.free(ends);
        for ([_]u64{ 0, std.math.maxInt(u64) }) |fill| {
            copy.engine.restore(from.values);
            if (!from.known) for (d.registers) |*x| {
                const words = engine.wordsFor(x.d.width);
                for (copy.engine.values[x.q..][0..words], 0..) |*v, i| v.* = fill & engine.maskOf(x.d.width - 64 * @as(u32, @intCast(i)));
            };
            @memcpy(copy.levels, from.levels);
            copy.random_value = from.random_value;
            for (from.clock..clock) |c| _ = try copy.clock(c, null, null);
            if (fill == 0) copy.engine.save(ends);
            if (from.known) break;
        }
        for (d.registers, d.wrong) |*x, *wrong| {
            const words = engine.wordsFor(x.d.width);
            const value = copy.engine.values[x.q..][0..words];
            if (!wrong.* or !std.mem.eql(u64, value, ends[x.q..][0..words])) continue;
            @memcpy(r.engine.values[x.q..][0..words], value);
            wrong.* = false;
        }
        r.engine.wakeAll();
        try r.engine.settle();
    }

    /// Whether this value may be wrong.
    pub fn concerns(d: *const Doubt, e: *const Engine, value: *const engine.Operand) !bool {
        if (!d.any()) return false;
        const gpa = std.heap.smp_allocator;
        const wrong = try gpa.alloc(bool, e.values.len);
        defer gpa.free(wrong);
        @memset(wrong, false);
        for (d.registers, d.wrong) |*x, w| if (w) @memset(wrong[x.q..][0..engine.wordsFor(x.d.width)], true);
        const reads = struct {
            fn f(of: []const bool, o: *const engine.Operand) bool {
                for (o.pieces) |p| if (of[p.word]) return true;
                return false;
            }
        }.f;
        // Steps come after everything they need.
        for (e.steps) |*s| {
            const on = for ([_]*const engine.Operand{ &s.a, &s.b, &s.s }) |o| {
                if (reads(wrong, o)) break true;
            } else for (s.choices) |*o| {
                if (reads(wrong, o)) break true;
            } else false;
            if (on) @memset(wrong[s.y..][0..engine.wordsFor(s.y_width)], true);
        }
        return reads(wrong, value);
    }
};
