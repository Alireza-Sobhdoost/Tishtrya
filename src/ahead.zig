// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Runs a design on the GPU ahead of whoever watches it, as if no input ever changed.
//!
//!   GPU thread    batch after batch, until all buffers are full
//!   the caller    takes the results in order, as fast as it wants
//!
//!        the caller is here          calculated until here
//!   ─────────────●════════════════════════════●┄┄┄►  time of the design
//!
//! When an input does change, because somebody pressed a button, all that is ready is
//! thrown away and the GPU starts again at ●.  It gives up its batch within a few
//! milliseconds.  For a window a batch is as long as the reserve allows: short after
//! a press, then longer, because long ones are faster.
const std = @import("std");
const gpu = @import("gpu.zig");
const pieces = @import("pieces.zig");
const predict = @import("predict.zig");
const run = @import("run.zig");
const Run = run.Run;
const Goal = pieces.Goal;

/// Batches that wait to be taken.
const buffers = 4;
/// The clocks per piece to choose from for a window.  Long batches are faster, but a
/// wrong prediction or a pressed button costs more.
const window_lengths = [_]u32{ 64, 128, 256, 400 };
/// After so many batches, their speed is compared with the CPU.
const judged = 6;
/// Or earlier, when they took so long.
const judged_early = 3;
const judged_after = 500_000_000;
/// When a window got nothing for so long, the CPU goes on until something comes.
const most_waiting = 300_000_000;
const first_rest = 250_000_000;
/// The caller gets so many clocks at a time, or a little more.
const most_taken = 200_000;

pub const Ahead = struct {
    io: std.Io,
    arena: std.heap.ArenaAllocator,
    batches: *gpu.Batches,
    slots: [buffers]gpu.Batch,
    /// Until the first runners are known.
    watch: ?predict.Watch,
    thread: std.Thread,

    lock: std.Io.Mutex = .init,
    for_thread: std.Io.Condition = .init,
    for_caller: std.Io.Condition = .init,
    // From here on: only with the lock.
    quit: bool = false,
    phase: enum { idle, running, stuck, failed } = .idle,
    /// Counts the starts, so that the thread notices a new one.
    start: u64 = 0,
    /// Where the thread has to start.
    base: Run,
    base_clock: u64 = 0,
    /// The caller shows the design at the speed of the board, and does not wait.
    steady: bool = false,
    head: usize = 0,
    ready: usize = 0,
    /// The small copy is being made, which can take seconds.
    building: bool = false,
    /// The GPU is slower than the CPU, so it does nothing until then.
    rest_until: i96 = 0,
    problem: anyerror = error.BadNetlist,

    /// Where the caller is.
    shown: std.atomic.Value(u64) = .init(0),
    /// Nanoseconds that the caller can wait there before somebody notices.
    reserve: std.atomic.Value(i64) = .init(0),
    /// Nanoseconds for a thousand clocks on the CPU, or 0 if not known.
    cpu: std.atomic.Value(u64) = .init(0),
    // Only for the thread: nanoseconds in which all pieces of a full batch run one clock.
    pace: f64 = 0,
    /// What the last batches gave, to see whether the GPU is any help.
    tried: u32 = 0,
    gained: u64 = 0,
    spent: i96 = 0,
    rest: i96 = first_rest,
    may_rest: bool,

    // Only for the caller: how it left the design.
    expected_clock: u64 = 0,
    expected_random: u32 = 0,
    expected_levels: []u64,
    taking: i96 = 0,
    /// Since when there was nothing to take, or 0.
    waiting: i96 = 0,

    /// `r` must stay where it is, and must have its `gpu`.
    pub fn create(io: std.Io, r: *const Run, count: u32, length: u32, record: gpu.Batches.Record) !*Ahead {
        const gpa = std.heap.smp_allocator;
        const a = try gpa.create(Ahead);
        errdefer gpa.destroy(a);
        const batches: *gpu.Batches = try .create(io, r.gpu.?, r, count, length, record);
        errdefer batches.destroy();
        a.* = .{
            .io = io,
            .arena = .init(gpa),
            .batches = batches,
            .may_rest = !r.always_pieces,
            .slots = undefined,
            .watch = undefined,
            .thread = undefined,
            .base = undefined,
            .expected_levels = undefined,
        };
        errdefer a.arena.deinit();
        const arena = a.arena.allocator();
        for (&a.slots) |*s| s.* = try batches.newBatch(arena);
        a.watch = try .init(arena, r, r.feedback);
        a.base = try r.clone(arena);
        a.expected_levels = try arena.dupe(u64, r.levels);
        a.thread = try std.Thread.spawn(.{}, work, .{a});
        return a;
    }

    pub fn destroy(a: *Ahead) void {
        a.lock.lockUncancelable(a.io);
        a.quit = true;
        a.batches.giveUp(true);
        a.lock.unlock(a.io);
        a.for_thread.signal(a.io);
        a.thread.join();
        a.batches.destroy();
        a.arena.deinit();
        std.heap.smp_allocator.destroy(a);
    }

    // The caller

    /// Runs some clocks of `r`, which has run all before `clock`.  Returns the next
    /// clock.  Afterwards `r` is in the same state as after running them one by one.
    pub fn next(a: *Ahead, r: *Run, clock: u64, goal: *const Goal) !u64 {
        if (clock >= goal.limit) return clock;
        if (a.watch != null) return a.oneByOne(r, clock, goal, predict.Watch.clocks);
        a.reserve.store(@intCast(goal.reserve), .monotonic);
        if (!a.stillValid(r, clock)) a.begin(r, clock, !goal.exact);
        const batch = switch (try a.wait(clock, goal.exact)) {
            .batch => |x| x,
            .nothing => return clock,
            .cpu => return a.oneByOne(r, clock, goal, 1000),
        };
        const start = a.time();
        defer a.taking += a.time() - start;
        const chunk = @as(u64, batch.step) * batch.length;
        const offset = clock - batch.first_clock;
        // The state is known only after every `chunk`.
        if (offset % chunk != 0) return a.oneByOne(r, clock, goal, @min(batch.end() - clock, chunk - offset % chunk));
        const most = @min(goal.limit, batch.end()) - clock;
        var clocks = @min(most, (most_taken + chunk - 1) / chunk * chunk);
        if (clock + clocks != batch.end()) clocks = clocks / chunk * chunk;
        if (clocks == 0) return if (goal.exact) a.oneByOne(r, clock, goal, most) else clock;

        if (goal.out) |w| try a.writeText(r, batch, offset, clocks, w);
        if (goal.monitor) |m| for (offset..offset + clocks) |i| {
            const n = i / batch.length;
            const sample: pieces.Sample = @bitCast(batch.samples[(n / 32 * batch.length + i % batch.length) * 32 + n % 32]);
            if (!m.tick(sample)) continue;
            if (!try goal.picture() or i + 1 == offset + clocks) continue;
            // Stop in the middle: `r` is still where it was.
            const done = i / chunk * chunk;
            if (done > offset) a.batches.apply(batch, @intCast(done / batch.length), r);
            for (@max(done, offset)..i + 1) |c| _ = try r.clock(batch.first_clock + c, null, null);
            return a.leave(r, batch.first_clock + i + 1);
        };
        a.batches.apply(batch, @intCast((offset + clocks) / batch.length), r);
        // The lights are read from it.
        try r.engine.settle();
        return a.leave(r, clock + clocks);
    }

    /// Stops the GPU.  After a jump to another state, its results are useless.
    pub fn forget(a: *Ahead) void {
        a.lock.lockUncancelable(a.io);
        defer a.lock.unlock(a.io);
        if (a.phase == .failed) return;
        a.phase = .idle;
        a.ready = 0;
        a.batches.giveUp(true);
    }

    fn leave(a: *Ahead, r: *const Run, clock: u64) u64 {
        a.expected_clock = clock;
        a.shown.store(clock, .monotonic);
        a.expected_random = r.random_value;
        @memcpy(a.expected_levels, r.levels);
        return clock;
    }

    fn stillValid(a: *Ahead, r: *const Run, clock: u64) bool {
        a.lock.lockUncancelable(a.io);
        defer a.lock.unlock(a.io);
        return a.phase != .idle and clock == a.expected_clock and r.random_value == a.expected_random and
            std.mem.eql(u64, r.levels, a.expected_levels);
    }

    fn begin(a: *Ahead, r: *const Run, clock: u64, steady: bool) void {
        _ = a.leave(r, clock);
        a.lock.lockUncancelable(a.io);
        defer a.lock.unlock(a.io);
        if (a.phase == .failed) return;
        pieces.copyState(&a.base, r);
        a.base_clock = clock;
        a.steady = steady;
        a.start += 1;
        a.head = 0;
        a.ready = 0;
        a.phase = .running;
        a.batches.giveUp(true); // until the thread has seen it
        a.for_thread.signal(a.io);
    }

    const Answer = union(enum) { batch: *const gpu.Batch, nothing, cpu };

    /// The batch with this clock, or what to do without one.
    fn wait(a: *Ahead, clock: u64, exact: bool) !Answer {
        a.lock.lockUncancelable(a.io);
        defer a.lock.unlock(a.io);
        while (true) {
            while (a.ready != 0) {
                const batch = &a.slots[a.head];
                if (clock < batch.end()) {
                    a.waiting = 0;
                    return .{ .batch = batch };
                }
                a.head = (a.head + 1) % buffers;
                a.ready -= 1;
                a.for_thread.signal(a.io);
            }
            if (a.phase == .running and a.rest_until != 0) {
                if (a.time() < a.rest_until) return .cpu;
                a.rest_until = 0;
                // The CPU has moved on.
                a.phase = .idle;
                return .cpu;
            }
            switch (a.phase) {
                .failed => return a.problem,
                .stuck => {
                    // The design does not settle.  Let that happen for real.
                    a.phase = .idle;
                    return .cpu;
                },
                // While the small copy is made, the design should not stand still.
                .idle, .running => if (!exact) {
                    if (a.building) return .cpu;
                    const now = a.time();
                    if (a.waiting == 0) a.waiting = now;
                    // What the GPU calculates stays right: it does the same from there on.
                    return if (now - a.waiting > most_waiting) .cpu else .nothing;
                },
            }
            a.for_caller.waitUncancelable(a.io, &a.lock);
        }
    }

    fn oneByOne(a: *Ahead, r: *Run, clock: u64, goal: *const Goal, most: u64) !u64 {
        const end = @min(goal.limit, clock + most);
        const begun = a.time();
        var c = clock;
        while (c < end) {
            const new_picture = try r.clock(c, goal.out, goal.monitor);
            c += 1;
            if (a.watch) |*w| w.look(&r.engine);
            if (new_picture and try goal.picture()) break;
        }
        // Shorter ones say little.
        if (c - clock >= 1000) a.cpu.store(@intCast(@divTrunc((a.time() - begun) * 1000, c - clock)), .monotonic);
        if (a.watch) |*w| if (c - clock == most) {
            w.finish(&a.batches.predictor);
            a.watch = null;
        };
        return a.leave(r, c);
    }

    /// The outputs in hex, like Run.clock().
    fn writeText(a: *const Ahead, r: *const Run, batch: *const gpu.Batch, offset: u64, clocks: u64, w: *std.Io.Writer) !void {
        const words = a.batches.gpu.design.text_words;
        for (offset..offset + clocks) |i| if (batch.first_clock + i >= r.skip) {
            const n = i / batch.length;
            var at = (n / 32 * batch.length + i % batch.length) * 32 * words + n % 32;
            for (r.outputs, 0..) |o, number| {
                if (number != 0) try w.writeByte(' ');
                const width = r.engine.outputs[o].value.width;
                var digit = (width + 3) / 4;
                while (digit > 0) {
                    digit -= 1;
                    try w.writeByte("0123456789ABCDEF"[batch.text[at + digit / 8 * 32] >> @intCast(digit % 8 * 4) & 15]);
                }
                at += (width + 31) / 32 * 32;
            }
            try w.writeByte('\n');
        };
    }

    fn time(a: *const Ahead) i96 {
        return std.Io.Clock.awake.now(a.io).toNanoseconds();
    }

    // The thread

    fn work(a: *Ahead) void {
        const b = a.batches;
        var started: u64 = 0;
        a.lock.lockUncancelable(a.io);
        defer a.lock.unlock(a.io);
        b.gpu.use() catch |e| return a.fail(e);
        while (!a.quit) {
            if (a.phase != .running or a.ready == buffers or a.rest_until != 0) {
                a.for_thread.waitUncancelable(a.io, &a.lock);
                continue;
            }
            if (started != a.start) {
                if (b.busy()) {
                    // The caller must not wait for this.
                    a.lock.unlock(a.io);
                    const done = b.abandon();
                    a.lock.lockUncancelable(a.io);
                    done catch |e| return a.fail(e);
                    continue;
                }
                started = a.start;
                pieces.copyState(&b.front, &a.base);
                b.clock = a.base_clock;
                b.giveUp(false);
            }
            const batch = &a.slots[(a.head + a.ready) % buffers];
            const steady = a.steady;
            a.building = b.predictor.copy == null;
            a.lock.unlock(a.io);
            const begun = a.time();
            const result = a.compute(batch, steady);
            a.lock.lockUncancelable(a.io);
            // That happens once and says nothing about the GPU.
            const built = a.building;
            a.building = false;
            result catch |e| return a.fail(e);
            // Meanwhile the caller may have gone somewhere else.
            if (started != a.start or a.phase != .running) continue;
            if (batch.good != 0 and !built) a.judge(@as(u64, batch.good) * batch.length, a.time() - begun);
            if (batch.good == 0) a.phase = .stuck else a.ready += 1;
            a.for_caller.signal(a.io);
        }
    }

    /// Brings the next batch, and leaves the GPU busy with the one after it.
    fn compute(a: *Ahead, batch: *gpu.Batch, steady: bool) !void {
        const b = a.batches;
        // One wave for a window: done soon, and the GPU is still full.
        const count = if (steady) @min(b.count, b.gpu.wave) else b.count;
        if (!b.busy()) try b.begin(count, if (steady) a.shortLength() else b.length);
        const clocks: f64 = @floatFromInt((b.end() - b.clock) / count + b.warm_up);
        try b.prepare(count, if (steady) a.windowLength(a.pace * clocks) else b.length);
        try b.finish(batch);
        if (batch.good != 0 and b.lap != 0) a.pace = @as(f64, @floatFromInt(b.lap)) / @as(f64, @floatFromInt(batch.length + b.warm_up));
    }

    /// Lets the GPU rest if it was slower than the CPU: for a design, or a moment, that
    /// cannot be predicted.
    fn judge(a: *Ahead, clocks: u64, nanoseconds: i96) void {
        a.tried += 1;
        a.gained += clocks;
        a.spent += nanoseconds;
        if (a.tried < judged and (a.tried < judged_early or a.spent < judged_after)) return;
        // A small copy that knows more is nearly ready, and then it can be much faster.
        if (a.batches.predictor.outdated and a.spent < judged_after) return;
        const cpu = a.cpu.load(.monotonic);
        const slow = cpu != 0 and @divTrunc(a.spent * 1000, a.gained) > cpu;
        a.tried = 0;
        a.gained = 0;
        a.spent = 0;
        if (!slow) {
            a.rest = first_rest;
        } else if (a.may_rest) {
            a.rest_until = a.time() + a.rest;
            a.rest = @min(2 * a.rest, 60_000_000_000);
        }
    }

    /// For a batch that starts afresh, after a press or a wrong prediction.  Its starts are
    /// wrong more often than others, and this way that is known soon.
    fn shortLength(a: *const Ahead) u32 {
        const b = a.batches;
        for (window_lengths) |x| if (x >= 4 * b.warm_up) return @min(x, b.length);
        return b.length;
    }

    /// The longest pieces that are done long before anybody waits for them.  There must
    /// be time for another batch, if a prediction is wrong.  The batch in question starts
    /// after the running one, in so many nanoseconds.
    fn windowLength(a: *const Ahead, later: f64) u32 {
        const b = a.batches;
        const hz: f64 = @floatFromInt(if (b.front.board) |x| x.hz else return b.length);
        const left = @as(f64, @floatFromInt(b.end() -| a.shown.load(.monotonic))) / hz * 1e9 - later +
            @as(f64, @floatFromInt(a.reserve.load(.monotonic)));
        // Much shorter than this, too much of the work would be the warm-up.
        const shortest = @min(10 * b.warm_up, window_lengths[window_lengths.len - 1]);
        var length: u32 = 0;
        for (window_lengths) |x| {
            if (length != 0 and a.pace * @as(f64, @floatFromInt(x + b.warm_up)) * 1.6 > left) break;
            if (x >= shortest) length = x;
        }
        return @min(length, b.length);
    }

    fn fail(a: *Ahead, e: anyerror) void {
        a.phase = .failed;
        a.problem = e;
        a.for_caller.signal(a.io);
    }
};
