// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Predicts the state of a design many clocks ahead, without calculating all of
//! it.  This makes it possible to run many pieces of time at once.
//!
//! In most clocks of most designs only a few registers change: counters, the
//! position on the screen, a random generator.  We call those runners.  The
//! prediction is made in two steps:
//!
//!   1. the small copy: the same design, in which only the runners can change,
//!   2. the warm-up: the last few clocks with the whole design.  Registers that
//!      only feed outputs, such as the colour of the pixel, fill themselves.
//!
//! A prediction can be wrong, so it must always be compared with the real state,
//! see `compare`.  A register that is wrong several times becomes a runner, together
//! with the single bits that it listens to.  Those are often pulses of one clock.
//! Nobody would ever see them wrong, but without them the runner would stand still.
//! Which registers are runners changes the speed, never the result.
const std = @import("std");
const Allocator = std.mem.Allocator;
const engine = @import("engine.zig");
const compile = @import("compile.zig");
const nl = @import("netlist.zig");
const Formulas = @import("formulas.zig").Formulas;
const Engine = engine.Engine;
const Run = @import("run.zig").Run;

/// Clocks that the whole design runs before the predicted state is used.
pub const warm_up = 64;
/// So often may a register be wrong, within a short time, before it becomes a runner.
const patience = 3;

pub const Predictor = struct {
    io: std.Io,
    /// For the small copy; emptied when a new one is made.
    arena: std.heap.ArenaAllocator,
    /// The design as it was before it was compiled.
    plain: *const Engine,
    /// How to compile the small copy, or null not to.
    options: ?compile.Options,
    problem: *nl.Problem,

    runners: []bool,
    misses: []u32,
    recent: []u32,
    /// The small copy, or null if it must be made again.
    copy: ?Run = null,
    clock: u64 = 0,
    levels: []u64,
    /// Somebody else makes the next small copy, and this one is used until then.
    lasting: bool = false,
    /// The small copy has not all runners.
    outdated: bool = false,
    /// To jump instead of running the small copy, or null if that cannot work.
    formulas: ?*Formulas = null,
    /// How long the next small copy may be watched for formulas.
    patience: u64 = 1 << 23,
    /// Set until the inputs have reached the small copy.
    fresh: bool = true,
    /// The small copy did not jump back or forth since the last clock.
    continues: bool = false,

    /// Lives in `arena`.  `r` must have its `plain` engine.
    pub fn init(io: std.Io, arena: Allocator, r: *const Run, options: ?compile.Options, problem: *nl.Problem) !Predictor {
        // A copy, because the other one runs while build() reads this on its own thread.
        const plain = try arena.create(Engine);
        plain.* = try r.plain.?.clone(arena);
        const runners = try arena.alloc(bool, plain.registers.len);
        @memset(runners, false);
        const misses = try arena.alloc(u32, plain.registers.len);
        @memset(misses, 0);
        var o = options;
        if (o) |*x| x.quiet = true;
        return .{
            .io = io,
            .arena = .init(std.heap.smp_allocator),
            .plain = plain,
            .options = o,
            .problem = problem,
            .runners = runners,
            .misses = misses,
            .recent = try arena.dupe(u32, misses),
            .levels = try arena.alloc(u64, r.levels.len),
        };
    }

    pub fn deinit(p: *Predictor) void {
        if (p.formulas) |f| f.deinit();
        p.arena.deinit();
    }

    pub fn count(p: *const Predictor) usize {
        return std.mem.count(bool, p.runners, &.{true});
    }

    pub fn addRunner(p: *Predictor, register: usize) void {
        if (p.runners[register]) return;
        p.runners[register] = true;
        if (p.lasting and p.copy != null) p.outdated = true else p.copy = null;
    }

    /// Adds the registers of one bit that decide what this one does next.
    fn addPulses(p: *Predictor, register: usize) void {
        const gpa = std.heap.smp_allocator;
        const e = p.plain;
        // Without memory it only stays slower.
        const register_of = gpa.alloc(u32, e.values.len) catch return;
        defer gpa.free(register_of);
        @memset(register_of, nothing);
        for (e.registers, 0..) |*x, i| @memset(register_of[x.q..][0..engine.wordsFor(x.d.width)], @intCast(i));
        const wanted = gpa.alloc(bool, e.values.len) catch return;
        defer gpa.free(wanted);
        @memset(wanted, false);
        const r = &e.registers[register];
        want(wanted, &r.d);
        if (r.load) |*o| want(wanted, o);
        for ([_]*const ?engine.Level{ &r.enable, &r.sync_reset, &r.async_reset }) |level| if (level.*) |*l| want(wanted, &l.from);
        // Steps come after everything they need.
        var i = e.steps.len;
        while (i > 0) {
            i -= 1;
            const s = &e.steps[i];
            if (std.mem.indexOfScalar(bool, wanted[s.y..][0..engine.wordsFor(s.y_width)], true) == null) continue;
            for ([_]*const engine.Operand{ &s.a, &s.b, &s.s }) |o| want(wanted, o);
            for (s.choices) |*o| want(wanted, o);
        }
        var few: [most_pulses]u32 = undefined;
        var count_: usize = 0;
        for (wanted, register_of) |on, source| if (on and source != nothing and e.registers[source].d.width == 1 and !e.registers[source].fleeting and !p.runners[source]) {
            // So many bits are not pulses but data, such as the walls of a maze.
            if (count_ == few.len) return;
            few[count_] = source;
            count_ += 1;
        };
        for (few[0..count_]) |source| p.addRunner(source);
    }

    const most_pulses = 16;

    /// Adds the registers that become themselves plus a fixed number.  Such a counter can
    /// stand still for long, until a button is pressed.  To learn it only then would take
    /// time just when somebody watches, and one that stands still costs nearly nothing.
    pub fn addCounters(p: *Predictor) Allocator.Error!void {
        const e = p.plain;
        var scratch: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
        defer scratch.deinit();
        const arena = scratch.allocator();
        const register_of = try arena.alloc(u32, e.values.len);
        @memset(register_of, nothing);
        for (e.registers, 0..) |*x, i| @memset(register_of[x.q..][0..engine.wordsFor(x.d.width)], @intCast(i));
        const sum = try arena.alloc(bool, e.values.len);
        var found: std.ArrayList(u32) = .empty;
        for (e.steps, 0..) |*s, number| {
            if (s.kind != .add and s.kind != .sub) continue;
            const from = if (s.b.pieces.len == 0) &s.a else if (s.a.pieces.len == 0 and s.kind == .add) &s.b else continue;
            if (from.width < least_counter) continue;
            for (from.pieces) |x| {
                if (register_of[x.word] == nothing) break;
            } else {
                // Where the sum goes, if nothing changes it on the way
                @memset(sum, false);
                mark(sum, s);
                for (e.steps[number + 1 ..]) |*t| if (t.kind == .mux or t.kind == .pmux) {
                    const comes = any(sum, &t.a) or any(sum, &t.b) or for (t.choices) |*o| {
                        if (any(sum, o)) break true;
                    } else false;
                    if (comes) mark(sum, t);
                };
                for (from.pieces) |x| {
                    const r = &e.registers[register_of[x.word]];
                    if (!r.fleeting and any(sum, &r.d) and !p.runners[register_of[x.word]]) try found.append(arena, register_of[x.word]);
                }
            }
        }
        // So many are not counters of a game, but its data.
        if (found.items.len > most_counters) return;
        for (found.items) |i| p.addRunner(i);
    }

    const least_counter = 4;
    const most_counters = 64;

    fn any(marked: []const bool, o: *const engine.Operand) bool {
        for (o.pieces) |x| if (marked[x.word]) return true;
        return false;
    }

    fn mark(marked: []bool, s: *const engine.Step) void {
        @memset(marked[s.y..][0..engine.wordsFor(s.y_width)], true);
    }

    const nothing = std.math.maxInt(u32);

    fn want(wanted: []bool, o: *const engine.Operand) void {
        for (o.pieces) |x| wanted[x.word] = true;
    }

    /// Makes the small copy, unless there is one.  Of `r` it needs only what never
    /// changes.
    pub fn build(p: *Predictor, r: *const Run) !void {
        if (p.copy != null) return;
        if (p.formulas) |f| {
            // One more register rarely changes that.
            if (f.gaveUp()) p.patience /= 4;
            f.deinit();
        }
        p.formulas = null;
        _ = p.arena.reset(.free_all);
        const arena = p.arena.allocator();
        var copy = r.*;
        copy.engine = try only(arena, p.plain, p.runners);
        copy.levels = p.levels;
        // With random inputs, nothing can be known in advance.
        if (r.random.len == 0) p.formulas = try .init(std.heap.smp_allocator, &copy.engine);
        if (p.formulas) |f| f.most_watched = p.patience;
        if (p.options) |*o| {
            // It begins as the board does when it is switched on, so the code is the same
            // every time.
            var scratch: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
            defer scratch.deinit();
            const record = try @import("run.zig").recordStart(scratch.allocator(), &copy);
            try compile.apply(p.io, arena, &copy.engine, &record, o, p.problem);
        }
        p.copy = copy;
    }

    /// Learns the formulas now, by running from the state of `r`.  Otherwise the first
    /// predictions would be slow.
    pub fn practise(p: *Predictor, r: *const Run, clock: u64, clocks: u64) !void {
        p.start(r, clock);
        const f = p.formulas orelse return;
        f.hold();
        while (!f.ready and !f.hopeless and !f.gaveUp() and p.clock < clock + clocks) try p.advance(p.clock + 1000);
    }

    /// One register without a formula does not stop the others from jumping, unless it
    /// is wrong too often.
    pub fn hold(p: *Predictor) void {
        if (p.formulas) |f| f.hold();
    }

    /// Keeps the small copy from now on, and never waits long for a formula.
    pub fn last(p: *Predictor) void {
        p.lasting = true;
        if (p.formulas) |f| f.hurry();
    }

    /// Starts from the state of `r`, which has run all clocks before `clock`.
    pub fn start(p: *Predictor, r: *const Run, clock: u64) void {
        const copy = &p.copy.?;
        p.continues = p.arrive(r, clock);
        p.fresh = true;
        copy.engine.restore(r.engine.values);
        // Their values do not matter here.  But if they were different at every start, the
        // formulas would seem to be old each time.
        for (p.plain.registers) |*x| if (x.fleeting) @memset(copy.engine.values[x.q..][0..engine.wordsFor(x.d.width)], 0);
        @memcpy(p.levels, r.levels);
        copy.random_value = r.random_value;
        p.clock = clock;
    }

    /// Goes on to `goal`.  Can stop earlier, so that the caller can do something
    /// else; then call it again.
    pub fn advance(p: *Predictor, goal: u64) !void {
        const copy = &p.copy.?;
        const f = p.formulas orelse {
            for (0..@min(1000, goal - p.clock)) |_| try p.stepOne();
            return;
        };
        for (0..1000) |_| {
            if (p.clock == goal) return;
            // Inputs that change on a clock known in advance
            const change = p.nextChange();
            if (p.fresh or !f.canJump() or change == p.clock) {
                try p.stepOne();
                if (p.fresh or change +| 1 == p.clock) {
                    f.begin(&copy.engine, p.clock, p.continues);
                    p.fresh = false;
                }
                try f.look(&copy.engine, p.clock);
                p.continues = true;
                continue;
            }
            const jumped = f.jump(&copy.engine, p.clock, @min(goal, change));
            f.watched -|= jumped;
            p.clock += jumped;
        }
    }

    fn stepOne(p: *Predictor) !void {
        _ = try p.copy.?.clock(p.clock, null, null);
        p.clock += 1;
    }

    fn nextChange(p: *const Predictor) u64 {
        var next: u64 = std.math.maxInt(u64);
        for (p.copy.?.changes) |*c| for ([2]u64{ c.first, c.last +| 1 }) |at| {
            if (at >= p.clock) next = @min(next, at);
        };
        return next;
    }

    /// If the small copy is just before `clock`, runs it up to there.  Returns
    /// whether it is then in the state of `r`, so that learning can go on.
    fn arrive(p: *Predictor, r: *const Run, clock: u64) bool {
        const f = p.formulas orelse return false;
        if (p.fresh or p.clock > clock or clock - p.clock > 2 * warm_up) return false;
        const copy = &p.copy.?;
        while (p.clock < clock) {
            p.stepOne() catch return false;
            f.look(&copy.engine, p.clock) catch return false;
        }
        for (copy.engine.registers) |*x| if (!sameWords(copy.engine.values, r.engine.values, x.q, x.d.width)) return false;
        return true;
    }

    /// Puts the predicted state in `to`.  `base` is the state at `start`.  The
    /// inputs follow from the levels at the next clock.
    pub fn write(p: *const Predictor, base: []const u64, to: *Run) void {
        const copy = &p.copy.?;
        const from = copy.engine.values;
        const values = to.engine.values;
        @memcpy(values, base);
        for (copy.engine.registers) |*r| copyWords(values, from, r.q, r.d.width);
        // Without this, a clock made by a register would seem to have risen just now.
        for (copy.engine.clocks) |*c| values[c.previous] = from[c.previous];
        to.engine.wakeAll();
        @memcpy(to.levels, copy.levels);
        to.random_value = copy.random_value;
    }

    /// Compares a predicted state with the real one.  Returns whether they are
    /// equal, and learns from it if they are not.
    pub fn check(p: *Predictor, real: []const u64, predicted: []const u64) bool {
        var equal = true;
        for (p.plain.registers, p.misses, p.recent, 0..) |*r, *misses, *recent, i| {
            if (r.fleeting) continue;
            if (sameWords(real, predicted, r.q, r.d.width)) continue;
            equal = false;
            misses.* += 1;
            recent.* += 1;
            if (p.formulas) |f| {
                if (f.isHeld(r.q)) {
                    // A new small copy can learn it while this one is used.
                    if (recent.* < patience) continue;
                    recent.* = 0;
                    if (p.lasting) p.outdated = true else f.release(r.q);
                    continue;
                }
                f.wasWrong(r.q);
            }
            if (recent.* < patience) continue;
            p.addRunner(i);
            p.addPulses(i);
        }
        return equal and sameMemories(p.plain, real, predicted);
    }

    /// Call it now and then.  Otherwise rare changes would add up over time, and the
    /// small copy would not stay small.
    pub fn forgive(p: *Predictor) void {
        for (p.recent) |*n| n.* /= 2;
        if (p.formulas) |f| f.forgive();
    }
};

/// Whether two states of a design are the same, apart from fleeting registers.
/// Everything else in the values follows from the registers, memories and inputs.
pub fn same(e: *const Engine, a: []const u64, b: []const u64) bool {
    for (e.registers) |*r| if (!r.fleeting and !sameWords(a, b, r.q, r.d.width)) return false;
    return sameMemories(e, a, b);
}

fn sameMemories(e: *const Engine, a: []const u64, b: []const u64) bool {
    for (e.memories) |*m| {
        const words = @as(usize, m.words) * m.size;
        if (!std.mem.eql(u64, a[m.base..][0..words], b[m.base..][0..words])) return false;
    }
    return true;
}

fn sameWords(a: []const u64, b: []const u64, first: u32, width: u32) bool {
    const words = engine.wordsFor(width);
    return std.mem.eql(u64, a[first..][0..words], b[first..][0..words]);
}

fn copyWords(to: []u64, from: []const u64, first: u32, width: u32) void {
    const words = engine.wordsFor(width);
    @memcpy(to[first..][0..words], from[first..][0..words]);
}

/// Finds the first runners: registers that others wait for and that change more
/// than once while the real design runs.
pub const Watch = struct {
    old: []u64,
    changes: []u32,
    feedback: []const bool,

    pub const clocks = 4096;

    pub fn init(arena: Allocator, r: *const Run, feedback: []const bool) !Watch {
        const changes = try arena.alloc(u32, feedback.len);
        @memset(changes, 0);
        return .{ .old = try arena.dupe(u64, r.engine.values), .changes = changes, .feedback = feedback };
    }

    /// Call it after every clock.
    pub fn look(w: *Watch, e: *const Engine) void {
        for (e.registers, w.changes) |*r, *n| {
            if (sameWords(w.old, e.values, r.q, r.d.width)) continue;
            copyWords(w.old, e.values, r.q, r.d.width);
            n.* += 1;
        }
    }

    pub fn finish(w: *const Watch, p: *Predictor) void {
        for (w.changes, w.feedback, 0..) |n, feedback, i| if (feedback and n > 1 and !p.plain.registers[i].fleeting) p.addRunner(i);
        // Without memory it only learns them later.
        p.addCounters() catch {};
    }
};

/// The same design, in which only some registers can change.  Everything else
/// keeps the value it has.  `e` must not be compiled.
fn only(arena: Allocator, e: *const Engine, runners: []const bool) !Engine {
    const none = std.math.maxInt(u32);
    const new_index = try arena.alloc(u32, e.registers.len);
    @memset(new_index, none);
    var registers: std.ArrayList(engine.Register) = .empty;
    var frozen: std.ArrayList(engine.Frozen) = .empty;
    for (e.registers, runners, new_index) |*register, runs, *index| if (runs) {
        index.* = @intCast(registers.items.len);
        try registers.append(arena, register.*);
    } else try frozen.append(arena, .{ .q = register.q, .width = register.d.width });
    const clocks = try arena.dupe(engine.Clock, e.clocks);
    for (clocks) |*c| {
        c.rising = .{ .registers = try rename(arena, c.rising.registers, new_index) };
        c.falling = .{ .registers = try rename(arena, c.falling.registers, new_index) };
    }
    var small = e.*;
    small.registers = registers.items;
    small.frozen = frozen.items;
    small.clocks = clocks;
    small.async_registers = try rename(arena, e.async_registers, new_index);
    small.writes = &.{};
    small.outputs = &.{};
    return small.clone(arena);
}

fn rename(arena: Allocator, from: []const u32, new_index: []const u32) ![]u32 {
    var to: std.ArrayList(u32) = .empty;
    for (from) |i| if (new_index[i] != std.math.maxInt(u32)) try to.append(arena, new_index[i]);
    return to.items;
}

test "a wrong prediction is noticed, and the register becomes a runner" {
    const analysis = @import("analysis.zig");
    const run = @import("run.zig");
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var problem: nl.Problem = .{};
    var environ: std.process.Environ.Map = .init(arena);
    const n = try nl.load(arena, @import("serve.zig").test_design, &problem);
    const a = try analysis.analyse(arena, &n, &problem);
    var o: run.Options = .{ .clocks = 0 };
    try o.clock_names.append(arena, "clk");
    try o.changes.append(arena, "en=1");
    var r = try run.load(std.testing.io, arena, &environ, &n, &a, &o, &problem);
    var piece = try r.clone(arena);
    var p: Predictor = try .init(std.testing.io, arena, &r, null, &problem);
    defer p.deinit();

    // It counts to 3, so after 5 clocks a frozen counter is always wrong.
    var clock: u64 = 0;
    for (0..6) |i| {
        try p.build(&r);
        p.start(&r, clock);
        while (p.clock < clock + 5) try p.advance(clock + 5);
        p.write(r.engine.values, &piece);
        for (0..5) |_| {
            _ = try r.clock(clock, null, null);
            clock += 1;
        }
        try std.testing.expectEqual(i >= patience, p.check(r.engine.values, piece.engine.values));
        try std.testing.expectEqual(i >= patience, same(&r.engine, r.engine.values, piece.engine.values));
        // Also right after that: the piece can go on from the predicted state.
        if (i >= patience) {
            _ = try piece.clock(clock, null, null);
            try std.testing.expectEqual((r.engine.get(0) + 1) % 4, piece.engine.get(0));
        }
    }
    try std.testing.expectEqual(1, p.count());
}

/// `half` changes on every clock and is itself the clock of the counter `slow`.
const divided_clock_design =
    \\{"modules":{"top":{"ports":{
    \\"clk":{"direction":"input","bits":[2]},"q":{"direction":"output","bits":[5,6,7]}},
    \\"cells":{
    \\"not":{"type":"$not","parameters":{"A_WIDTH":"1","Y_WIDTH":"1"},
    \\"port_directions":{"A":"input","Y":"output"},"connections":{"A":[3],"Y":[4]}},
    \\"half":{"type":"$dff","parameters":{"WIDTH":"1","CLK_POLARITY":"1"},
    \\"port_directions":{"CLK":"input","D":"input","Q":"output"},"connections":{"CLK":[2],"D":[4],"Q":[3]}},
    \\"add":{"type":"$add","parameters":{"A_WIDTH":"11","B_WIDTH":"01","Y_WIDTH":"11"},
    \\"port_directions":{"A":"input","B":"input","Y":"output"},"connections":{"A":[5,6,7],"B":["1"],"Y":[8,9,10]}},
    \\"slow":{"type":"$dff","parameters":{"WIDTH":"11","CLK_POLARITY":"1"},
    \\"port_directions":{"CLK":"input","D":"input","Q":"output"},"connections":{"CLK":[3],"D":[8,9,10],"Q":[5,6,7]}}},
    \\"netnames":{"half":{"bits":[3]},"slow":{"bits":[5,6,7]}}}}}
;

test "a counter on a clock made by a register" {
    const analysis = @import("analysis.zig");
    const run = @import("run.zig");
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var problem: nl.Problem = .{};
    var environ: std.process.Environ.Map = .init(arena);
    const n = try nl.load(arena, divided_clock_design, &problem);
    const a = try analysis.analyse(arena, &n, &problem);
    var o: run.Options = .{ .clocks = 0 };
    try o.clock_names.append(arena, "clk");
    var r = try run.load(std.testing.io, arena, &environ, &n, &a, &o, &problem);
    var piece = try r.clone(arena);
    var p: Predictor = try .init(std.testing.io, arena, &r, null, &problem);
    defer p.deinit();
    for (0..p.runners.len) |i| p.addRunner(i);

    // An odd number of clocks, so that `half` is 1 in every second prediction.
    var clock: u64 = 0;
    for (0..8) |_| {
        try p.build(&r);
        p.start(&r, clock);
        while (p.clock < clock + 5) try p.advance(clock + 5);
        p.write(r.engine.values, &piece);
        for (0..5) |_| {
            _ = try r.clock(clock, null, null);
            clock += 1;
        }
        try std.testing.expect(same(&r.engine, r.engine.values, piece.engine.values));
        _ = try r.clock(clock, null, null);
        _ = try piece.clock(clock, null, null);
        clock += 1;
        try std.testing.expect(same(&r.engine, r.engine.values, piece.engine.values));
    }

    // One group has no formula, and another one is forgotten: it must not jump.
    const f = p.formulas.?;
    const slow = f.group_of[1];
    f.groups[f.group_of[0]].kind = .none;
    f.groups[slow].kind = .still;
    f.wasWrong(f.logic.registers[1].q);
    const jumps = f.jumps;
    const goal = p.clock + 1000;
    while (p.clock < goal) try p.advance(goal);
    try std.testing.expectEqual(jumps, f.jumps);
}
