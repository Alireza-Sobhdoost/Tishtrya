// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Finds formulas for the registers of the small copy (see predict.zig), so that it
//! can jump over any number of clocks instead of running them.
//!
//!   kind       example                   after n clocks
//!   periodic   position on the screen    look it up in one recorded period
//!   counter    waits for 833,333 clocks  x + n * d, up to the next number that it is
//!                                        compared with
//!   shuffle    random generator (LFSR)   every bit is an xor of bits: a matrix, which
//!                                        can be squared again and again
//!   rare       ball that moves once per  jump to the next clock where it may change,
//!              picture                   run a few clocks, jump again
//!   still      waits for one of the      the same as before
//!              above
//!
//! A register that waits for another one can still move by itself, like a random
//! generator that stops when the game is over.  So it is watched for a moment first.
//!
//! Registers that depend on each other form a group, if they have at most 64 bits
//! together.  Otherwise each one is watched by itself.  A group is looked at when all
//! groups that it depends on are known.  The formulas are learned by watching the
//! small copy run; nothing here proves that they stay right.  They need not be,
//! because every prediction is compared with the real state.
const std = @import("std");
const Allocator = std.mem.Allocator;
const engine = @import("engine.zig");
const Engine = engine.Engine;

/// More registers than this are not worth it.
const most_registers = 256;
/// Changes that are remembered to find a period.
const most_changes = 1 << 16;
/// After so many clocks without a period, look for another formula.
const patience = 1 << 22;
/// A register that changed and then stayed the same for so long does not come back.
const quiet_clocks = 1 << 16;
/// Learning may take so many clocks while somebody waits.
const short_learning = 1 << 17;
const longest_period = 1 << 24;
const most_ticks = 16;
/// Samples to learn a matrix from: 64 for the matrix, the others to check it.
const sample_count = 160;
const wrong_limit = 3;
/// A register that needs one that waits is first watched for so many clocks.
const watched_clocks = 1024;

const Matrix = [64]u64; // the image of every bit

const Kind = union(enum) {
    unknown,
    /// Must be run clock by clock.
    none,
    still,
    /// Changes in a way that is not known, but nobody can wait for that.
    held,
    periodic,
    counter: i64, // change in one period of the groups before it
    shuffle: []const Matrix, // for 1, 2, 4, 8, ... ticks
    rare, // only changes at its ticks
};

const Piece = engine.Operand.Piece;
const Tick = struct { phase: u64, change: u64 };
const Change = struct { offset: u64, state: u64 };
const Mask = struct { word: u32, mask: u64 };

/// A place where registers decide something, as found in the logic.
const Decision = struct {
    operand: *const engine.Operand,
    /// What it is compared with, if that is fixed.  Otherwise any change matters.
    other: ?*const engine.Operand = null,
    constant: ?u64 = null,
};

/// The same for the bits of one group.
const Use = struct {
    low: u6,
    width: u7,
    other: ?*const engine.Operand = null,
    constant: ?u64 = null,
    /// The number compared with, as it is now.
    value: u64 = 0,
    /// Decides about the group itself, not about another one.
    own: bool,
    /// While learning, these bits had every value again and again, and it made no
    /// difference.  Often they are only a part of a comparison.
    harmless: bool = false,
};

const Group = struct {
    registers: []const u32,
    /// Which bit of which word is which bit of the state.
    layout: []const Piece = &.{},
    /// All bits of its registers together; more than 64 are not supported.
    width: u32,
    /// Groups that it depends on.
    needs: []const u32,
    /// Fixed values that its logic reads.
    fixed: []const Mask,
    uses: []Use,
    kind: Kind = .unknown,
    key: u64 = 0,
    wrong: u32 = 0,

    /// The common period of the groups that it needs, and its own.
    step: u64 = 1,
    period: u64 = 1,
    origin: u64 = 0,
    /// One period, or what is known of it.
    changes: std.ArrayList(Change) = .empty,
    /// When the state changes within a `step`, and by how much.
    ticks: [most_ticks]Tick = undefined,
    tick_count: usize = 0,

    // Only while learning
    learning: bool = false,
    last: u64 = 0,
    new_ticks: [most_ticks]Tick = undefined,
    new_tick_count: usize = 0,
    until_sample: u64 = 0,
    samples: [sample_count]u64 = undefined,
    sampled: u64 = 0,
    /// When it changed for the last time, in clocks since `origin`.
    changed: u64 = 0,
    /// So many samples in a row changed by the same amount.
    same: u64 = 0,
    tries: u32 = 0,

    /// It needs a group that waits, but does not only wait for it: a random generator
    /// that stops when the game is over.  Its formula is right until the other group
    /// changes.
    moves: bool = false,
    /// Looks for a formula that needs no other group at all.
    alone: bool = false,
    /// There is none.
    not_alone: bool = false,
    /// Part of a group that was too wide.
    divided: bool = false,
};

pub const Formulas = struct {
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    /// The small copy before it was compiled, to calculate what registers are
    /// compared with.
    logic: Engine,
    /// The steps needed for that.
    needed: []const u32 = &.{},
    groups: []Group,
    group_of: []const u32,
    /// Set when all groups are known, or one can never be.
    ready: bool = false,
    hopeless: bool = false,
    /// Groups without a formula are held, so that the others can have theirs.
    holds: bool = false,
    /// The same for groups that take long to learn.
    hurried: bool = false,
    /// Clocks that were watched, less those that were jumped over.
    watched: u64 = 0,
    /// Watching costs more than running the small copy.  So after so many it ends.
    most_watched: u64 = std.math.maxInt(u64),
    /// Step this many clocks before the next jump.
    walk: u64 = 0,
    jumps: u64 = 0,

    /// Returns null if formulas make no sense for this design.  `e` is the small
    /// copy, not compiled.
    pub fn init(gpa: Allocator, e: *const Engine) !?*Formulas {
        const count = e.registers.len;
        if (count == 0 or count > most_registers) return null;
        const f = try gpa.create(Formulas);
        errdefer gpa.destroy(f);
        f.* = .{ .gpa = gpa, .arena = .init(gpa), .logic = undefined, .groups = undefined, .group_of = undefined };
        errdefer f.arena.deinit();
        const arena = f.arena.allocator();
        f.logic = try e.clone(arena);
        try f.divide(arena);
        return f;
    }

    pub fn deinit(f: *Formulas) void {
        for (f.groups) |*g| {
            g.changes.deinit(f.gpa);
            f.freeKind(g);
        }
        f.arena.deinit();
        f.gpa.destroy(f);
    }

    fn freeKind(f: *Formulas, g: *Group) void {
        if (g.kind == .shuffle) f.gpa.free(g.kind.shuffle);
        g.kind = .unknown;
    }

    // Who depends on whom

    const nothing = std.math.maxInt(u32);

    const Cone = struct {
        f: *Formulas,
        /// What drives each word: a step, or a register, or something fixed.
        step_of: []const u32,
        register_of: []const u32,
        moving: []const bool,
        seen: []bool,
        needs: []bool,
        fixed: std.ArrayList(Mask) = .empty,
        decisions: std.ArrayList(Decision) = .empty,
        /// Of adders and subtracters: they show which register has the lowest bits.
        sums: std.ArrayList(*const engine.Operand) = .empty,
        arena: Allocator,

        const Role = enum { decides, carries };

        fn visit(c: *Cone, o: *const engine.Operand, role: Role) Allocator.Error!void {
            if (role == .decides) try c.decisions.append(c.arena, .{ .operand = o });
            for (o.pieces) |p| {
                const mask = p.mask << p.shift;
                const r = c.register_of[p.word];
                if (r != nothing) {
                    c.needs[r] = true;
                } else if (c.step_of[p.word] != nothing) {
                    try c.visitStep(c.step_of[p.word]);
                } else try c.fixed.append(c.arena, .{ .word = p.word, .mask = mask });
            }
        }

        fn moves(c: *const Cone, o: *const engine.Operand) bool {
            for (o.pieces) |p| if (c.moving[p.word]) return true;
            return false;
        }

        /// Whether the operand is made of registers only.
        fn isRegister(c: *const Cone, o: *const engine.Operand) bool {
            if (o.pieces.len == 0 or o.width > 64 or o.constant[0] != 0) return false;
            for (o.pieces) |p| if (c.register_of[p.word] == nothing) return false;
            return true;
        }

        fn visitStep(c: *Cone, i: u32) Allocator.Error!void {
            if (c.seen[i]) return;
            c.seen[i] = true;
            const s = &c.f.logic.steps[i];
            switch (s.kind) {
                .add, .sub, .neg, .pos, .not => {
                    if (s.kind == .add or s.kind == .sub) try c.sums.appendSlice(c.arena, &.{ &s.a, &s.b });
                    try c.visit(&s.a, .carries);
                    try c.visit(&s.b, .carries);
                },
                .mux, .pmux => {
                    try c.visit(&s.a, .carries);
                    for (s.choices) |*o| try c.visit(o, .carries);
                    try c.visit(&s.s, .decides);
                },
                .eq, .ne, .eqx, .nex, .lt, .le, .gt, .ge => {
                    var known = false;
                    for ([_][2]*const engine.Operand{ .{ &s.a, &s.b }, .{ &s.b, &s.a } }) |pair| {
                        if (!c.isRegister(pair[0]) or c.moves(pair[1]) or pair[1].width > 64) continue;
                        known = true;
                        try c.decisions.append(c.arena, .{ .operand = pair[0], .other = pair[1] });
                    }
                    try c.visit(&s.a, if (known) .carries else .decides);
                    try c.visit(&s.b, if (known) .carries else .decides);
                },
                .logic_not, .reduce_or, .reduce_bool, .reduce_and => {
                    const known = c.isRegister(&s.a);
                    if (known) try c.decisions.append(c.arena, .{
                        .operand = &s.a,
                        .constant = if (s.kind == .reduce_and) maskOf(s.a.width) else 0,
                    });
                    try c.visit(&s.a, if (known) .carries else .decides);
                },
                else => {
                    for ([_]*const engine.Operand{ &s.a, &s.b, &s.s }) |o| try c.visit(o, .decides);
                    for (s.choices) |*o| try c.visit(o, .decides);
                },
            }
        }
    };

    fn divide(f: *Formulas, arena: Allocator) !void {
        const e = &f.logic;
        const count = e.registers.len;
        const step_of = try arena.alloc(u32, e.values.len);
        const register_of = try arena.alloc(u32, e.values.len);
        const moving = try arena.alloc(bool, e.values.len);
        @memset(step_of, nothing);
        @memset(register_of, nothing);
        @memset(moving, false);
        for (e.registers, 0..) |*r, i| {
            @memset(register_of[r.q..][0..engine.wordsFor(r.d.width)], @intCast(i));
            @memset(moving[r.q..][0..engine.wordsFor(r.d.width)], true);
        }
        // Steps come after everything they need.
        for (e.steps, 0..) |*s, i| {
            var moves = false;
            for ([_]*const engine.Operand{ &s.a, &s.b, &s.s }) |o| for (o.pieces) |p| {
                moves = moves or moving[p.word];
            };
            for (s.choices) |*o| for (o.pieces) |p| {
                moves = moves or moving[p.word];
            };
            const words = engine.wordsFor(s.y_width);
            @memset(step_of[s.y..][0..words], @intCast(i));
            @memset(moving[s.y..][0..words], moves);
        }

        const cones = try arena.alloc(Cone, count);
        const reach = try arena.alloc([]bool, count);
        for (cones, reach, e.registers, 0..) |*c, *row, *r, i| {
            row.* = try arena.alloc(bool, count);
            @memset(row.*, false);
            const seen = try arena.alloc(bool, e.steps.len);
            defer arena.free(seen);
            @memset(seen, false);
            c.* = .{ .f = f, .step_of = step_of, .register_of = register_of, .moving = moving, .seen = seen, .needs = row.*, .arena = arena };
            try c.visit(&r.d, .carries);
            if (r.load) |*o| try c.visit(o, .carries);
            // These pointers are kept, so they must not lead to copies.
            for ([_]*const ?engine.Level{ &r.enable, &r.sync_reset, &r.async_reset }) |level| {
                if (level.*) |*l| try c.visit(&l.from, .decides);
            }
            for (e.clocks) |*clock| {
                const index: u32 = @intCast(i);
                if (std.mem.indexOfScalar(u32, clock.rising.registers, index) != null or
                    std.mem.indexOfScalar(u32, clock.falling.registers, index) != null) try c.visit(&clock.from, .decides);
            }
        }
        for (0..count) |via| for (reach) |row| if (row[via]) {
            for (row, reach[via]) |*to, x| to.* = to.* or x;
        };

        // All registers of a group that is too wide get a group of their own.
        const wide = try arena.alloc(bool, count);
        for (wide, reach, 0..) |*w, row, i| {
            var width: u64 = 0;
            for (row, reach, e.registers, 0..) |there, back, *r, j| if (j == i or (there and back[i])) {
                width += r.d.width;
            };
            w.* = width > 64;
        }

        const group_of = try arena.alloc(u32, count);
        @memset(group_of, nothing);
        const Entry = struct { first: usize, size: usize };
        var order: std.ArrayList(Entry) = .empty;
        for (reach, 0..) |row, i| {
            var first = i;
            if (!wide[i]) for (0..i) |j| if (row[j] and reach[j][i]) {
                first = j;
                break;
            };
            if (first == i) try order.append(arena, .{ .first = i, .size = std.mem.count(bool, row, &.{true}) + @intFromBool(!row[i]) });
        }
        // What a group needs always reaches less than the group itself.
        std.mem.sort(Entry, order.items, {}, struct {
            fn less(_: void, a: Entry, b: Entry) bool {
                return a.size < b.size;
            }
        }.less);
        f.groups = try arena.alloc(Group, order.items.len);
        for (f.groups, order.items, 0..) |*g, entry, number| {
            const i = entry.first;
            var registers: std.ArrayList(u32) = .empty;
            var fixed: std.ArrayList(Mask) = .empty;
            var width: u32 = 0;
            for (0..count) |j| if (j == i or (!wide[i] and reach[i][j] and reach[j][i])) {
                try registers.append(arena, @intCast(j));
                group_of[j] = @intCast(number);
                width += e.registers[j].d.width;
                try fixed.appendSlice(arena, cones[j].fixed.items);
            };
            var needs: std.ArrayList(u32) = .empty;
            for (reach[i], 0..) |needed, j| if (needed and group_of[j] != number and !(wide[i] and reach[j][i])) {
                if (std.mem.indexOfScalar(u32, needs.items, group_of[j]) == null) try needs.append(arena, group_of[j]);
            };
            g.* = .{ .registers = registers.items, .width = width, .needs = needs.items, .fixed = fixed.items, .uses = &.{}, .divided = wide[i] };
        }
        f.group_of = group_of;
        const uses = try arena.alloc(std.ArrayList(Use), f.groups.len);
        for (f.groups, uses) |*g, *list| {
            list.* = .empty;
            if (g.width > 64) continue;
            g.layout = for (g.registers) |i| {
                if (layoutOfSum(g, e, cones[i].sums.items)) |found| break found;
            } else plain: {
                var pieces: std.ArrayList(Piece) = .empty;
                var at: u32 = 0;
                for (g.registers) |i| {
                    const r = &e.registers[i];
                    try pieces.append(arena, .{ .word = r.q, .shift = 0, .to_shift = @intCast(at), .to_word = 0, .mask = maskOf(r.d.width) });
                    at += r.d.width;
                }
                break :plain pieces.items;
            };
        }
        for (cones, group_of) |*c, own| for (c.decisions.items) |*d| {
            if (d.other != null or d.constant != null) if (try f.addComparison(arena, uses, d, own, register_of)) continue;
            for (d.operand.pieces) |p| {
                const r = register_of[p.word];
                if (r == nothing) continue;
                const number = group_of[r];
                const g = &f.groups[number];
                if (g.width > 64) continue;
                for (0..@popCount(p.mask)) |i| {
                    const bit = placeOf(g, p.word, @intCast(p.shift + i));
                    try uses[number].append(arena, .{ .low = bit, .width = 1, .own = number == own });
                }
            }
        };
        for (f.groups, uses) |*g, list| g.uses = list.items;

        const needed = try arena.alloc(bool, e.steps.len);
        @memset(needed, false);
        const mark = struct {
            fn mark(o: *const engine.Operand, of: []const u32, to: []bool) void {
                for (o.pieces) |p| if (of[p.word] != nothing) {
                    to[of[p.word]] = true;
                };
            }
        }.mark;
        for (cones) |*c| for (c.decisions.items) |*d| if (d.other) |o| mark(o, step_of, needed);
        var i = e.steps.len;
        while (i > 0) {
            i -= 1;
            if (!needed[i]) continue;
            const s = &e.steps[i];
            for ([_]*const engine.Operand{ &s.a, &s.b, &s.s }) |o| mark(o, step_of, needed);
            for (s.choices) |*o| mark(o, step_of, needed);
        }
        var list: std.ArrayList(u32) = .empty;
        for (needed, 0..) |need, number| if (need) try list.append(arena, @intCast(number));
        f.needed = list.items;
    }

    /// Where a bit of a register is in the state of its group.
    fn placeOf(g: *const Group, word: u32, bit: u6) u6 {
        for (g.layout) |p| {
            if (p.word == word and bit >= p.shift and p.mask >> (bit - p.shift) & 1 != 0) return p.to_shift + (bit - p.shift);
        }
        unreachable;
    }

    /// Adds a comparison, if its bits stand next to each other in one group.
    fn addComparison(f: *Formulas, arena: Allocator, uses: []std.ArrayList(Use), d: *const Decision, own: u32, register_of: []const u32) !bool {
        const number = f.group_of[register_of[d.operand.pieces[0].word]];
        const g = &f.groups[number];
        if (g.width > 64) return false;
        var low: ?u6 = null;
        var bits: u64 = 0;
        for (d.operand.pieces) |p| {
            if (f.group_of[register_of[p.word]] != number) return false;
            for (0..@popCount(p.mask)) |i| {
                const at = placeOf(g, p.word, @intCast(p.shift + i));
                const to: u6 = @intCast(p.to_shift + i);
                if (at < to or at - to != low orelse at - to) return false;
                low = at - to;
            }
            bits |= p.mask << p.to_shift;
        }
        if (bits & (bits +% 1) != 0) return false; // with a gap
        try uses[number].append(arena, .{
            .low = low.?,
            .width = @popCount(bits),
            .other = d.other,
            .constant = if (d.constant) |c| c & bits else null,
            .own = number == own,
        });
        return true;
    }

    /// Synthesis can split one counter into several registers, even bit by bit.  A
    /// sum that uses all of them shows the right order.
    fn layoutOfSum(g: *const Group, e: *const Engine, sums: []const *const engine.Operand) ?[]const Piece {
        next: for (sums) |sum| {
            if (sum.pieces.len == 0) continue;
            var bits: u64 = 0;
            for (sum.pieces) |p| {
                if (p.to_word != 0) continue :next;
                const known = for (g.registers) |i| {
                    if (e.registers[i].q == p.word) break true;
                } else false;
                if (!known) continue :next;
                bits |= p.mask << p.to_shift;
            }
            // Every bit once
            if (bits != maskOf(g.width)) continue;
            for (g.registers) |i| {
                var seen: u64 = 0;
                for (sum.pieces) |p| if (p.word == e.registers[i].q) {
                    seen |= p.mask << p.shift;
                };
                if (seen != maskOf(e.registers[i].d.width)) continue :next;
            }
            return sum.pieces;
        }
        return null;
    }

    // States

    fn pack(g: *const Group, e: *const Engine) u64 {
        var v: u64 = 0;
        for (g.layout) |p| v |= ((e.values[p.word] >> p.shift) & p.mask) << p.to_shift;
        return v;
    }

    fn unpack(g: *const Group, e: *Engine, v: u64) void {
        for (g.layout) |p| {
            const word = &e.values[p.word];
            word.* = (word.* & ~(p.mask << p.shift)) | (((v >> p.to_shift) & p.mask) << p.shift);
        }
    }

    fn keyOf(g: *const Group, e: *const Engine) u64 {
        var h: std.hash.Wyhash = .init(0);
        for (g.fixed) |m| h.update(std.mem.asBytes(&(e.values[m.word] & m.mask)));
        return h.final();
    }

    fn forget(f: *Formulas, number: usize) void {
        for (f.groups, 0..) |*g, i| {
            if (i != number and std.mem.indexOfScalar(u32, g.needs, @intCast(number)) == null) continue;
            f.freeKind(g);
            g.learning = false;
            g.not_alone = false;
            g.tries = 0;
        }
        f.ready = false;
        f.hopeless = false;
    }

    /// Call it when the small copy has run one clock from a new state, or after its
    /// inputs changed.  `continues`: apart from that, it is where it was before.
    pub fn begin(f: *Formulas, e: *const Engine, clock: u64, continues: bool) void {
        for (f.groups, 0..) |*g, i| {
            const key = keyOf(g, e);
            if (key != g.key) {
                f.forget(i);
                g.key = key;
                g.wrong = 0;
            }
            if (!continues) g.learning = false;
            if ((g.kind == .periodic and stateAt(g, clock) != pack(g, e)) or hasMoved(g, e)) f.forget(i);
        }
        f.logic.restore(e.values);
        for (f.needed) |i| _ = f.logic.run(&f.logic.steps[i]);
        for (f.groups) |*g| for (g.uses) |*u| {
            u.value = if (u.other) |o| f.logic.read1(o) else u.constant orelse 0;
        };
        f.walk = 0;
    }

    /// A prediction was wrong in the register that is stored at `word`.
    pub fn wasWrong(f: *Formulas, word: u32) void {
        for (f.logic.registers, f.group_of) |*r, number| if (r.q == word) {
            const g = &f.groups[number];
            // The others only go wrong when the design itself did something new.
            // Then begin() sees it.
            if (g.kind != .counter and g.kind != .still and g.kind != .rare) return;
            if (g.kind == .still) g.moves = true;
            f.forget(number);
            g.wrong += 1;
        };
    }

    /// From now on somebody waits for every clock.  A group that takes long to learn is
    /// held instead: a jump leaves it as it is, like a register that is not predicted.
    pub fn hurry(f: *Formulas) void {
        f.hurried = true;
        f.hold();
    }

    /// From now on a group without a formula does not stop the others.
    pub fn hold(f: *Formulas) void {
        f.holds = true;
        for (f.groups) |*g| if (g.kind == .none) {
            g.kind = .held;
        };
        f.hopeless = false;
        f.ready = false;
    }

    /// This register changes too often to be held.  So every clock must be run.
    pub fn release(f: *Formulas, word: u32) void {
        f.holds = false;
        for (f.logic.registers, f.group_of) |*r, number| if (r.q == word) {
            f.groups[number].kind = .none;
            // forgive() lets it try again, but not soon.
            f.groups[number].wrong = 2 * wrong_limit;
        };
        f.hopeless = true;
    }

    /// Whether this register, by its place in the values, is held.
    pub fn isHeld(f: *const Formulas, word: u32) bool {
        for (f.logic.registers, f.group_of) |*r, number| if (r.q == word) return f.groups[number].kind == .held;
        return false;
    }

    /// Call it now and then: what went wrong long ago may work now.
    pub fn forgive(f: *Formulas) void {
        for (f.groups, 0..) |*g, i| {
            if (g.kind == .none and g.wrong != 0) f.forget(i);
            g.wrong /= 2;
        }
    }

    /// `names` and `runners` are about all registers of the design.
    pub fn report(f: *const Formulas, names: []const []const u8, runners: []const bool) void {
        std.debug.print("{d} jumps with formulas\n", .{f.jumps});
        var i: usize = 0;
        for (names, runners) |name, runs| if (runs) {
            const g = &f.groups[f.group_of[i]];
            i += 1;
            switch (g.kind) {
                .periodic => std.debug.print("  {s}: repeats after {d} clocks\n", .{ name, g.period }),
                .counter => |change| std.debug.print("  {s}: changes by {d} in {d} clocks\n", .{ name, change, g.step }),
                .shuffle => std.debug.print("  {s}: xor of bits, every {d} clocks\n", .{ name, g.step }),
                .rare => std.debug.print("  {s}: changes at most {d} times in {d} clocks\n", .{ name, g.tick_count, g.step }),
                .still => std.debug.print("  {s}: waits for another one\n", .{name}),
                .held => std.debug.print("  {s}: takes long to learn\n", .{name}),
                .none => std.debug.print("  {s}: no formula\n", .{name}),
                .unknown => std.debug.print("  {s}: not known yet\n", .{name}),
            }
        };
    }

    // Learning

    /// Call it after every clock of the small copy.  `clock` is the next one.
    pub fn look(f: *Formulas, e: *const Engine, clock: u64) !void {
        if (f.walk > 0) f.walk -= 1;
        if (f.ready or f.hopeless or f.gaveUp()) return;
        f.watched += 1;
        var all = true;
        next: for (f.groups) |*g| {
            // forget() may have been called for another group.
            if (g.kind == .none) f.hopeless = true;
            if (g.kind != .unknown) continue;
            all = false;
            if (!g.learning) {
                g.step = 1;
                var waits = false;
                for (g.needs) |i| switch (f.groups[i].kind) {
                    .unknown => continue :next,
                    .none => g.kind = .none,
                    .periodic => g.step = @min(longest_period + 1, g.step / std.math.gcd(g.step, f.groups[i].period) * f.groups[i].period),
                    .still, .held, .counter, .shuffle, .rare => waits = true,
                };
                g.alone = (waits or g.moves or g.divided) and !g.not_alone;
                if (g.alone) g.step = 1;
                if (g.width > 64 or g.step > longest_period or g.wrong >= wrong_limit) g.kind = .none;
                if (g.kind == .none) {
                    if (f.holds) g.kind = .held else f.hopeless = true;
                    continue;
                }
                if (f.hurried and g.step >= quiet_clocks) {
                    g.kind = .held;
                    continue;
                }
                try f.startLearning(g, pack(g, e), clock);
                continue;
            }
            try f.learn(g, pack(g, e), clock);
            if ((f.holds and g.kind == .none) or (f.hurried and g.kind == .unknown and clock - g.origin > short_learning)) {
                g.kind = .held;
                g.learning = false;
            }
            if (g.kind == .none) f.hopeless = true;
        }
        // Nobody looks from now on, so what was half learned is of no use.
        if (f.hopeless) for (f.groups) |*g| {
            g.learning = false;
        };
        f.ready = all;
    }

    /// Whether it was watched for so long that there is no hope for this design.
    pub fn gaveUp(f: *const Formulas) bool {
        return !f.ready and f.watched >= f.most_watched;
    }

    fn startLearning(f: *Formulas, g: *Group, state: u64, clock: u64) !void {
        g.learning = true;
        g.origin = clock;
        g.last = state;
        g.changes.clearRetainingCapacity();
        try g.changes.append(f.gpa, .{ .offset = 0, .state = state });
        g.tick_count = 0;
        g.new_tick_count = 0;
        g.until_sample = g.step;
        g.samples[0] = state;
        g.sampled = 1;
        g.same = 0;
        g.changed = 0;
    }

    fn learn(f: *Formulas, g: *Group, state: u64, clock: u64) !void {
        const offset = clock - g.origin;
        if (state != g.last) {
            if (g.changes.items.len < most_changes) try g.changes.append(f.gpa, .{ .offset = offset, .state = state });
            // It happened in the clock before this one.
            if (g.new_tick_count < most_ticks) g.new_ticks[g.new_tick_count] = .{
                .phase = g.step - g.until_sample,
                .change = state -% g.last,
            };
            g.new_tick_count += 1;
            g.last = state;
            g.changed = offset;
        }
        g.until_sample -= 1;
        if (g.until_sample != 0) return;
        g.until_sample = g.step;
        g.ticks = g.new_ticks;
        g.tick_count = g.new_tick_count;
        g.new_tick_count = 0;
        g.samples[@intCast(g.sampled % sample_count)] = state;
        g.sampled += 1;
        if (g.sampled > 2) {
            const equal = (sample(g, 0) -% sample(g, 1) -% sample(g, 1) +% sample(g, 2)) & maskOf(g.width) == 0;
            g.same = if (equal) g.same + 1 else 0;
        }
        if (g.alone) {
            if (offset < watched_clocks) return;
            if (try f.explain(g)) |kind| {
                g.kind = kind;
            } else {
                g.not_alone = true;
                g.learning = false;
            }
            return;
        }
        if (state == g.changes.items[0].state and g.changes.items.len < most_changes) {
            g.period = offset;
            // If it came back to the start just now, that belongs to the next period.
            // It can also have come back earlier, and waited.
            if (g.changes.getLast().offset == offset) _ = g.changes.pop();
            g.kind = .periodic;
            return;
        }
        if (g.changed != 0 and offset - g.changed > @max(quiet_clocks, 2 * g.step)) return f.startLearning(g, state, clock);
        if (g.changes.items.len < most_changes and offset < patience) return;
        if (g.sampled < 5) return;
        if (findTicks(g)) {
            g.kind = .rare;
            return;
        }
        if (g.sampled < 8) return;
        if (try f.guess(g)) |kind| {
            g.kind = kind;
            g.changes.clearAndFree(f.gpa);
            return;
        }
        g.tries += 1;
        if (g.tries == 4) g.kind = .none else try f.startLearning(g, state, clock);
    }

    /// Finds a formula for everything that the group did while it was watched.
    fn explain(f: *Formulas, g: *Group) !?Kind {
        if (g.changed == 0) return .still;
        g.moves = true;
        var states: [watched_clocks + 1]u64 = undefined;
        var next: usize = 0;
        for (&states, 0..) |*s, i| {
            if (next < g.changes.items.len and g.changes.items[next].offset == i) next += 1;
            s.* = g.changes.items[next - 1].state;
        }
        for (1..watched_clocks / 2) |period| {
            if (!std.mem.eql(u64, states[0 .. states.len - period], states[period..])) continue;
            g.period = period;
            while (g.changes.getLast().offset >= period) _ = g.changes.pop();
            return .periodic;
        }
        if (g.same + 2 < watched_clocks) g.same = 0;
        return f.guess(g);
    }

    fn sample(g: *const Group, back: u64) u64 {
        return g.samples[@intCast((g.sampled - 1 - back) % sample_count)];
    }

    /// Whether it changes only at a few phases, far apart.  Keeps those as ticks.
    fn findTicks(g: *Group) bool {
        if (g.changes.items.len == most_changes) return false;
        var ticks: [most_ticks]Tick = undefined;
        var count: usize = 0;
        next: for (g.changes.items[1..]) |c| {
            const phase = (c.offset - 1) % g.step;
            for (ticks[0..count]) |t| if (t.phase == phase) continue :next;
            if (count == most_ticks) return false;
            ticks[count] = .{ .phase = phase, .change = 0 };
            count += 1;
        }
        if (count * 1000 > g.step) return false;
        g.ticks = ticks;
        g.tick_count = count;
        return true;
    }

    /// The last samples decide.
    fn guess(f: *Formulas, g: *Group) !?Kind {
        if (g.tick_count == 0 or g.tick_count > most_ticks) return null;
        if (g.same >= 7) {
            const shift: u6 = @intCast(64 - g.width);
            const change = @as(i64, @bitCast((sample(g, 0) -% sample(g, 1)) << shift)) >> shift;
            for (g.uses) |*u| {
                const bits = @as(u32, u.low) + u.width;
                u.harmless = u.own and bits < 62 and (g.same *| @abs(change)) >> @intCast(bits + 1) != 0;
            }
            return .{ .counter = change };
        }
        if (g.width == 64 or g.tick_count != 1 or g.sampled < sample_count) return null;
        const first = findMatrix(g) orelse return null;
        const powers = try f.gpa.alloc(Matrix, 48);
        powers[0] = first;
        for (powers[1..], powers[0 .. powers.len - 1]) |*to, *from| {
            for (to, from) |*image, column| image.* = apply(from, column);
        }
        return .{ .shuffle = powers };
    }

    /// Finds the matrix that makes every sample from the one before it, if there is
    /// one.  An extra bit that is always 1 allows inverted bits too.
    fn findMatrix(g: *const Group) ?Matrix {
        const one = @as(u64, 1) << @intCast(g.width);
        var from: Matrix = @splat(0);
        var to: Matrix = @splat(0);
        var checked: u32 = 0;
        for (1..sample_count) |i| {
            var x = sample(g, sample_count - i) | one;
            var y = sample(g, sample_count - i - 1) | one;
            for (&from, &to, 0..) |a, b, bit| if (x >> @intCast(bit) & 1 != 0 and a != 0) {
                x ^= a;
                y ^= b;
            };
            if (x == 0) {
                if (y != 0) return null;
                checked += 1;
                continue;
            }
            const bit = @ctz(x);
            from[bit] = x;
            to[bit] = y;
        }
        if (checked < 32) return null;
        // Bits that were never seen apart from others stay as they are.
        for (&from, &to, 0..) |*a, *b, bit| if (a.* == 0) {
            a.* = @as(u64, 1) << @intCast(bit);
            b.* = a.*;
        };
        // Every row has its lowest bit at its own place.  Remove the others.
        var bit: usize = 64;
        while (bit > 0) {
            bit -= 1;
            for (bit + 1..64) |higher| if (from[bit] >> @intCast(higher) & 1 != 0) {
                from[bit] ^= from[higher];
                to[bit] ^= to[higher];
            };
        }
        return to;
    }

    // Jumping

    /// Whether advance() may be able to jump.
    pub fn canJump(f: *const Formulas) bool {
        return f.ready and !f.hopeless and f.walk == 0;
    }

    /// Jumps to `goal`, or as far as it is safe.  Returns the clocks that it jumped.
    /// With 0, run the next clocks one by one.
    pub fn jump(f: *Formulas, e: *Engine, clock: u64, goal: u64) u64 {
        var clocks = goal - clock;
        var walk: u64 = 16;
        // The group that it needs may have changed in the last clocks.
        for (f.groups, 0..) |*g, i| if (hasMoved(g, e) or (g.moves and g.kind == .periodic and stateAt(g, clock) != pack(g, e))) {
            f.forget(i);
            return 0;
        };
        for (f.groups) |*g| switch (g.kind) {
            .counter => |change| {
                const free = safe(g, e, change) *| g.step;
                if (free < 16) walk = @max(walk, 2 * g.step + 14);
                clocks = @min(clocks, free);
            },
            .rare => for (g.ticks[0..g.tick_count]) |t| {
                clocks = @min(clocks, phaseOf(g.origin + t.phase, clock, g.step));
            },
            else => {},
        };
        if (clocks < 16) {
            f.walk = walk;
            return 0;
        }
        const end = clock + clocks;
        for (f.groups) |*g| {
            const now = pack(g, e);
            const then = switch (g.kind) {
                .still, .held, .rare => continue,
                .periodic => stateAt(g, end),
                .counter => |change| count: {
                    const whole = clocks / g.step;
                    var v = now +% whole *% @as(u64, @bitCast(change));
                    for (g.ticks[0..g.tick_count]) |t| {
                        v +%= t.change *% (ticksIn(g, t.phase, clock, end) - whole);
                    }
                    break :count v & maskOf(g.width);
                },
                .shuffle => |powers| shuffled: {
                    const one = @as(u64, 1) << @intCast(g.width);
                    var v = now | one;
                    var left = ticksIn(g, g.ticks[0].phase, clock, end);
                    while (left != 0) : (left &= left - 1) v = apply(&powers[@ctz(left)], v);
                    break :shuffled v & ~one;
                },
                .unknown, .none => unreachable,
            };
            unpack(g, e, then);
        }
        e.realign();
        f.jumps += 1;
        return clocks;
    }

    /// Whether a group stood still, but not any more.
    fn hasMoved(g: *const Group, e: *const Engine) bool {
        return g.moves and g.kind == .still and pack(g, e) != g.last;
    }

    /// How many steps a counter can go before its value decides something.
    fn safe(g: *const Group, e: *const Engine, change: i64) u64 {
        const x = pack(g, e);
        const up = change > 0;
        const distance = @abs(change);
        // Never beyond the end of its range.
        var room = if (up) maskOf(g.width) - x else x;
        for (g.uses) |*u| {
            if (u.harmless) continue;
            // The bits up to the highest one that is used
            const below = maskOf(@as(u32, u.low) + u.width);
            const part = x & below;
            const size = @as(u64, 1) << u.low;
            if (u.other == null and u.constant == null) {
                const within = part & (size - 1);
                room = @min(room, if (up) size - 1 - within else within);
                continue;
            }
            if (u.value > below >> u.low) continue; // never equal
            const first = u.value << u.low;
            const last = first + (size - 1);
            if (part >= first and part <= last) return 0;
            if (up) {
                room = @min(room, if (part < first) first - 1 - part else below - part);
            } else {
                room = @min(room, if (part > last) part - last - 1 else part);
            }
        }
        return room / distance;
    }
};

fn maskOf(width: u32) u64 {
    return if (width >= 64) ~@as(u64, 0) else (@as(u64, 1) << @intCast(width)) - 1;
}

fn apply(m: *const Matrix, v: u64) u64 {
    var left = v;
    var y: u64 = 0;
    while (left != 0) : (left &= left - 1) y ^= m[@ctz(left)];
    return y;
}

fn phaseOf(clock: u64, origin: u64, period: u64) u64 {
    return if (clock >= origin) (clock - origin) % period else (period - (origin - clock) % period) % period;
}

fn stateAt(g: *const Group, clock: u64) u64 {
    const offset = phaseOf(clock, g.origin, g.period);
    const items = g.changes.items;
    var low: usize = 0; // items[low] is not later than `offset`
    var high = items.len;
    while (high - low > 1) {
        const middle = (low + high) / 2;
        if (items[middle].offset <= offset) low = middle else high = middle;
    }
    return items[low].state;
}

/// How often a clock with this phase is among the clocks from `first` to before `end`.
fn ticksIn(g: *const Group, phase: u64, first: u64, end: u64) u64 {
    const until = phaseOf(g.origin + phase, first, g.step);
    const clocks = end - first;
    return if (clocks <= until) 0 else (clocks - until - 1) / g.step + 1;
}
