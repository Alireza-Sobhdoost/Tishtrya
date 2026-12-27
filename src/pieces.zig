// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Runs many pieces of time at once, each on its own thread.
//!
//!   predictor thread   predicts where each piece starts
//!   worker threads     run one piece each, and record what came out
//!   the caller         takes the pieces in order.  A piece counts only if it
//!                      started exactly where the piece before it really ended
//!
//! After a wrong prediction all later pieces are thrown away, and everything starts
//! again from the last right state.  So the result is always that of running one
//! clock after the other.  When the pieces are not faster, they rest for a while.
const std = @import("std");
const Allocator = std.mem.Allocator;
const nl = @import("netlist.zig");
const predict = @import("predict.zig");
const learned = @import("learned.zig");
const run = @import("run.zig");
const screen = @import("screen.zig");
const Run = run.Run;

/// What the monitor sees in one clock.
pub const Sample = packed struct(u32) {
    red: u8,
    green: u8,
    blue: u8,
    hsync_pin: bool,
    vsync_pin: bool,
    unused: u6 = 0,

    pub fn hsync(s: Sample) bool {
        return s.hsync_pin;
    }
    pub fn vsync(s: Sample) bool {
        return s.vsync_pin;
    }
    pub fn colour(s: Sample) [3]u8 {
        return .{ s.red, s.green, s.blue };
    }
};

/// Takes the place of the monitor while a piece runs.
const Recorder = struct {
    samples: []Sample,
    used: usize = 0,

    pub fn tick(r: *Recorder, pins: anytype) bool {
        const c = pins.colour();
        r.samples[r.used] = .{ .red = c[0], .green = c[1], .blue = c[2], .hsync_pin = pins.hsync(), .vsync_pin = pins.vsync() };
        r.used += 1;
        return false;
    }
};

/// Where the outputs go, and when to stop.
pub const Goal = struct {
    /// Never run beyond this clock.
    limit: u64,
    /// Whether to run right up to the limit.  If not, a call may do nothing
    /// because a whole piece does not fit any more.
    exact: bool = true,
    /// Nanoseconds until somebody notices that the results are late.
    reserve: i96 = 0,
    /// Whether to use pieces at all.
    hurry: bool = true,
    out: ?*std.Io.Writer = null,
    monitor: ?*screen.Monitor = null,
    /// Stop right after the monitor has this many pictures.
    pictures: ?u64 = null,
    /// Called for every new picture.
    context: ?*anyopaque = null,
    on_picture: ?*const fn (?*anyopaque) anyerror!void = null,

    pub fn picture(g: *const Goal) !bool {
        if (g.on_picture) |f| try f(g.context);
        return if (g.pictures) |n| g.monitor.?.pictures >= n else false;
    }
};

const Slot = struct {
    run: Run,
    /// The predicted state, after the warm-up.
    start: []u64,
    clock: u64 = 0,
    done: bool = false,
    /// The design did not settle, so the prediction was wrong.
    broken: bool = false,
    recorder: Recorder,
    text: std.Io.Writer.Allocating,
};

pub fn copyState(to: *Run, from: *const Run) void {
    to.engine.restore(from.engine.values);
    @memcpy(to.levels, from.levels);
    to.random_value = from.random_value;
}

pub const Pieces = struct {
    io: std.Io,
    arena: std.heap.ArenaAllocator,
    length: u64,
    /// Use pieces even when they are slower, and wait until the small copy is ready.
    /// Then the same run always uses the same pieces.
    always: bool,
    slots: []Slot,
    threads: []std.Thread,
    predictor: predict.Predictor,
    /// Until the first runners are known.
    watch: ?predict.Watch,
    problem: nl.Problem = .{},
    /// The real state at which the pieces began.
    base: Run,
    /// What the pieces have to record.
    with_text: bool = false,
    with_samples: bool = false,

    lock: std.Io.Mutex = .init,
    for_predictor: std.Io.Condition = .init,
    for_workers: std.Io.Condition = .init,
    for_caller: std.Io.Condition = .init,
    // From here on: only with the lock.
    phase: enum { idle, build, built, running, failed } = .idle,
    quit: bool = false,
    /// Threads that work without the lock.
    busy: u32 = 0,
    // Pieces are numbered; piece n is in slot n modulo the number of slots.
    predicted: u64 = 0,
    taken: u64 = 0,
    head: u64 = 0,
    first_clock: u64 = 0,
    horizon: u64 = 0,
    /// Tells the threads to give up what they are doing.
    cancel: std.atomic.Value(bool) = .init(false),

    // Only for the caller.
    expected_clock: u64 = 0,
    /// Nanoseconds per clock, without and with pieces.
    alone: f64 = 0,
    together: Meter = .{},
    rest_until: i96 = 0,
    rest: i96 = 1_000_000_000,
    statistics: Statistics = .{},

    pub const Statistics = struct { pieces: u64 = 0, wrong: u64 = 0, clocks: u64 = 0 };
    const Meter = struct { nanoseconds: i96 = 0, clocks: u64 = 0 };

    /// `r` is only copied.
    pub fn create(io: std.Io, r: *const Run, threads: u32, length: u64) !*Pieces {
        const gpa = std.heap.smp_allocator;
        const p = try gpa.create(Pieces);
        errdefer gpa.destroy(p);
        p.* = .{
            .io = io,
            .arena = .init(gpa),
            .length = @max(length, 2 * predict.warm_up),
            .always = r.always_pieces,
            .slots = undefined,
            .threads = undefined,
            .predictor = undefined,
            .watch = undefined,
            .base = undefined,
        };
        errdefer p.arena.deinit();
        const arena = p.arena.allocator();
        // `p.base` stays where it is, and the caller may move `r`.
        p.base = try r.clone(arena);
        p.predictor = try .init(io, arena, &p.base, r.compiled, &p.problem);
        if (r.learned) |path| learned.load(io, path, &p.predictor);
        p.watch = try .init(arena, r, r.feedback);
        // Some are waiting to be taken over while the others run.
        p.slots = try arena.alloc(Slot, threads + threads / 2 + 1);
        for (p.slots) |*s| s.* = .{
            .run = try r.clone(arena),
            .start = try arena.alloc(u64, r.engine.values.len),
            .recorder = .{ .samples = if (r.board != null and r.board.?.screen != null) try arena.alloc(Sample, p.length) else &.{} },
            .text = .init(gpa),
        };
        p.threads = try arena.alloc(std.Thread, threads + 1);
        var started: usize = 0;
        errdefer p.join(started);
        p.threads[0] = try std.Thread.spawn(.{}, predictorThread, .{p});
        started = 1;
        for (p.threads[1..]) |*t| {
            t.* = try std.Thread.spawn(.{}, workerThread, .{p});
            started += 1;
        }
        return p;
    }

    pub fn destroy(p: *Pieces) void {
        p.join(p.threads.len);
        for (p.slots) |*s| s.text.deinit();
        if (p.base.learned) |path| learned.save(p.io, path, &p.predictor);
        p.predictor.deinit();
        p.arena.deinit();
        std.heap.smp_allocator.destroy(p);
    }

    fn join(p: *Pieces, count: usize) void {
        p.cancel.store(true, .monotonic);
        p.lock.lockUncancelable(p.io);
        p.quit = true;
        p.lock.unlock(p.io);
        p.for_predictor.broadcast(p.io);
        p.for_workers.broadcast(p.io);
        for (p.threads[0..count]) |t| t.join();
    }

    // The caller

    /// Runs some clocks of `r`, which has run all before `clock`.  Returns the next
    /// clock.  Afterwards `r` is in the same state as after running them one by one.
    pub fn next(p: *Pieces, r: *Run, clock: u64, goal: *const Goal) !u64 {
        const start = p.time();
        if (p.watch != null) return p.oneByOne(r, clock, goal, predict.Watch.clocks);
        if (p.isRunning() and !p.stillValid(r, clock, goal)) p.stop();
        if (!p.isRunning()) {
            if (!goal.hurry or goal.limit - clock < 3 * p.length or start < p.rest_until or !try p.begin(r, clock, goal))
                return p.oneByOne(r, clock, goal, p.length);
        }
        if (goal.limit - clock < p.length) {
            if (!goal.exact) return clock;
            p.stop();
            return p.oneByOne(r, clock, goal, p.length);
        }
        const after = try p.take(r, clock, goal);
        p.expected_clock = after;
        p.together.clocks += after - clock;
        p.together.nanoseconds += p.time() - start;
        if (p.together.nanoseconds > 200_000_000) {
            const cost = @as(f64, @floatFromInt(p.together.nanoseconds)) / @as(f64, @floatFromInt(@max(1, p.together.clocks)));
            p.together = .{};
            if (cost > p.alone and !p.always) {
                p.stop();
                p.rest_until = p.time() + p.rest;
                p.rest = @min(2 * p.rest, 60_000_000_000);
            } else p.rest = 1_000_000_000;
        }
        return after;
    }

    /// Stops the pieces.  After a jump to another state they are useless.  next()
    /// would notice that too, but this way they stop at once.
    pub fn forget(p: *Pieces) void {
        if (p.isRunning()) p.stop();
    }

    fn oneByOne(p: *Pieces, r: *Run, clock: u64, goal: *const Goal, most: u64) !u64 {
        const start = p.time();
        const end = @min(goal.limit, clock + most);
        var c = clock;
        while (c < end) {
            const new_picture = try r.clock(c, goal.out, goal.monitor);
            c += 1;
            if (p.watch) |*w| w.look(&r.engine);
            if (new_picture and try goal.picture()) break;
        }
        if (p.watch) |*w| if (c - clock == most) {
            w.finish(&p.predictor);
            p.watch = null;
        };
        if (c - clock >= 1000) {
            const cost = @as(f64, @floatFromInt(p.time() - start)) / @as(f64, @floatFromInt(c - clock));
            p.alone = if (p.alone == 0) cost else 0.8 * p.alone + 0.2 * cost;
        }
        return c;
    }

    fn isRunning(p: *Pieces) bool {
        p.lock.lockUncancelable(p.io);
        defer p.lock.unlock(p.io);
        return p.phase == .running;
    }

    fn stillValid(p: *Pieces, r: *const Run, clock: u64, goal: *const Goal) bool {
        return goal.hurry and clock == p.expected_clock and r.random_value == p.base.random_value and
            std.mem.eql(u64, r.levels, p.base.levels) and
            (goal.out == null or p.with_text) and (goal.monitor == null or p.with_samples);
    }

    /// Returns false while the small copy is not ready.
    fn begin(p: *Pieces, r: *const Run, clock: u64, goal: *const Goal) !bool {
        p.lock.lockUncancelable(p.io);
        defer p.lock.unlock(p.io);
        switch (p.phase) {
            .failed, .build => return false,
            .idle => if (p.predictor.copy == null) {
                p.phase = .build;
                p.for_predictor.signal(p.io);
                if (!p.always) return false;
                while (p.phase == .build) p.for_caller.waitUncancelable(p.io, &p.lock);
                if (p.phase == .failed) return false;
            },
            .built => {},
            .running => unreachable,
        }
        copyState(&p.base, r);
        p.with_text = goal.out != null;
        p.with_samples = goal.monitor != null;
        p.first_clock = clock;
        p.expected_clock = clock;
        p.horizon = if (goal.exact) goal.limit else std.math.maxInt(u64);
        p.predicted = 0;
        p.taken = 0;
        p.head = 0;
        p.phase = .running;
        p.for_predictor.signal(p.io);
        return true;
    }

    fn stop(p: *Pieces) void {
        p.cancel.store(true, .monotonic);
        p.lock.lockUncancelable(p.io);
        defer p.lock.unlock(p.io);
        while (p.busy != 0) p.for_caller.waitUncancelable(p.io, &p.lock);
        p.phase = .idle;
        p.cancel.store(false, .monotonic);
    }

    /// Takes over the next piece, if it began in the right state.
    fn take(p: *Pieces, r: *Run, clock: u64, goal: *const Goal) !u64 {
        const s = &p.slots[@intCast(p.head % p.slots.len)];
        {
            p.lock.lockUncancelable(p.io);
            defer p.lock.unlock(p.io);
            if (goal.exact and goal.limit > p.horizon) {
                p.horizon = goal.limit;
                p.for_predictor.signal(p.io);
            }
            while (p.predicted <= p.head or !s.done) p.for_caller.waitUncancelable(p.io, &p.lock);
        }
        // The first piece began in the real state.
        if (s.broken or (p.head != 0 and !predict.same(&r.engine, r.engine.values, s.start))) {
            const first = p.head == 0;
            p.stop();
            // Then the design itself does not settle.  Let that happen for real.
            if (first) return p.oneByOne(r, clock, goal, p.length);
            p.statistics.wrong += 1;
            if (!s.broken) _ = p.predictor.check(r.engine.values, s.start);
            return clock;
        }
        std.debug.assert(s.clock == clock);
        if (goal.out) |w| try w.writeAll(s.text.written());
        if (goal.monitor) |m| for (s.recorder.samples[0..s.recorder.used], 1..) |sample, clocks| {
            if (!m.tick(sample)) continue;
            if (!try goal.picture() or clocks == p.length) continue;
            // Stop in the middle: `r` is still at the start of the piece.
            p.stop();
            for (0..clocks) |i| _ = try r.clock(clock + i, null, null);
            return clock + clocks;
        };
        copyState(r, &s.run);
        // Only to see that nobody else changed them.
        p.base.random_value = r.random_value;
        @memcpy(p.base.levels, r.levels);
        r.engine.steps_done += s.run.engine.steps_done;
        p.statistics.pieces += 1;
        p.statistics.clocks += p.length;
        if (p.statistics.pieces % 256 == 0) p.predictor.forgive();
        p.lock.lockUncancelable(p.io);
        p.head += 1;
        p.lock.unlock(p.io);
        p.for_predictor.signal(p.io);
        return clock + p.length;
    }

    fn time(p: *const Pieces) i96 {
        return std.Io.Clock.awake.now(p.io).toNanoseconds();
    }

    // The threads

    fn predictorThread(p: *Pieces) void {
        p.lock.lockUncancelable(p.io);
        defer p.lock.unlock(p.io);
        while (!p.quit) {
            if (p.phase == .build) {
                p.busy += 1;
                p.lock.unlock(p.io);
                const result = p.predictor.build(&p.base);
                p.predictor.hold();
                p.lock.lockUncancelable(p.io);
                p.busy -= 1;
                p.phase = if (result) |_| .built else |_| .failed;
                p.for_caller.signal(p.io);
                continue;
            }
            const start = p.first_clock +| p.predicted *| p.length;
            const wanted = p.phase == .running and p.predicted < p.head + p.slots.len and
                start +| p.length <= p.horizon and !p.cancel.load(.monotonic);
            if (!wanted) {
                p.for_predictor.waitUncancelable(p.io, &p.lock);
                continue;
            }
            const number = p.predicted;
            p.busy += 1;
            p.lock.unlock(p.io);
            const s = &p.slots[@intCast(number % p.slots.len)];
            s.done = false;
            s.broken = false;
            s.clock = start;
            const finished = p.predictOne(s, number) catch |e| broken: {
                std.debug.assert(e == error.Unstable);
                s.broken = true;
                break :broken true;
            };
            p.lock.lockUncancelable(p.io);
            p.busy -= 1;
            if (finished) p.predicted += 1;
            if (p.cancel.load(.monotonic)) p.for_caller.signal(p.io) else p.for_workers.signal(p.io);
        }
    }

    /// Returns false if it was told to give up.
    fn predictOne(p: *Pieces, s: *Slot, number: u64) !bool {
        if (number == 0) {
            p.predictor.start(&p.base, s.clock);
            copyState(&s.run, &p.base);
            return true;
        }
        const goal = s.clock - predict.warm_up;
        while (p.predictor.clock < goal) {
            if (p.cancel.load(.monotonic)) return false;
            try p.predictor.advance(goal);
        }
        p.predictor.write(p.base.engine.values, &s.run);
        return true;
    }

    fn workerThread(p: *Pieces) void {
        p.lock.lockUncancelable(p.io);
        defer p.lock.unlock(p.io);
        while (!p.quit) {
            if (p.phase != .running or p.taken >= p.predicted or p.cancel.load(.monotonic)) {
                p.for_workers.waitUncancelable(p.io, &p.lock);
                continue;
            }
            const number = p.taken;
            const s = &p.slots[@intCast(number % p.slots.len)];
            p.taken += 1;
            p.busy += 1;
            p.lock.unlock(p.io);
            if (!s.broken) p.work(s, number == 0) catch {
                s.broken = true;
            };
            p.lock.lockUncancelable(p.io);
            s.done = true;
            p.busy -= 1;
            p.for_caller.signal(p.io);
        }
    }

    fn work(p: *Pieces, s: *Slot, exact: bool) !void {
        s.recorder.used = 0;
        s.text.clearRetainingCapacity();
        const e = &s.run.engine;
        if (!exact) for (s.clock - predict.warm_up..s.clock) |c| {
            _ = try s.run.clock(c, null, null);
        };
        @memcpy(s.start, e.values);
        e.steps_done = 0;
        const out = if (p.with_text) &s.text.writer else null;
        const recorder = if (p.with_samples) &s.recorder else null;
        for (0..p.length) |i| {
            if (i % 1000 == 0 and p.cancel.load(.monotonic)) return;
            _ = try s.run.clockWith(Recorder, s.clock + i, out, recorder);
        }
    }
};
