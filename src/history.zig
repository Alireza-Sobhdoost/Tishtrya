// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Remembers how a run went, so that people and agents can look back: the waves of
//! signals around a clock, and one clock back.
//!
//!   moments:    ●─────────●─────────●─────────●────┤ now
//!   inputs:          ↓         ↓↑
//!   waves:                  ├──runs again──▶ ▁▂▁▂ ┊ ▂▁
//!
//! Recording every signal in every clock would be far too slow.  So only the complete
//! state is kept now and then, and every change of an input.  Whoever wants to see
//! waves gets them by running that part again in a copy.  The design itself never
//! notices.  The copy may also run on, beyond now.  The state where the last waves began
//! is kept too, so that the next ones near them are quick.
//!
//! Some registers may have a wrong value in such a moment (see doubt.zig).  Then two
//! copies run, with all their bits 0 and with all bits 1.  Where these differ, the
//! value is unknown.
const std = @import("std");
const Allocator = std.mem.Allocator;
const engine = @import("engine.zig");
const screen = @import("screen.zig");
const Run = @import("run.zig").Run;
const Doubt = @import("doubt.zig").Doubt;

/// Clocks between two moments: 20 milliseconds of a 50 MHz board.
const span = 1 << 20;
/// Bytes for all moments together.
const budget = 96 << 20;
const most_moments = 1000;
/// Clocks that have to run again at most, to go back.
const longest = 1 << 24;

const Moment = struct {
    clock: u64,
    values: []u64,
    levels: []u64,
    wrong: []bool,
    random_value: u32,
    /// Without the pixels.
    monitor: ?screen.Monitor,
};

const Change = struct { clock: u64, levels: []u64 };

/// What a signal was, as a list of its changes, so that also a million clocks are small and
/// quick to draw.  Without a pointer into the engine, because the window draws it while the
/// engine goes on, or is gone.
pub const Signal = struct {
    /// Bits of one value, and words.
    width: u32,
    words: u32,
    /// Clocks.
    length: u32 = 0,
    /// The clock where each value begins, counted from the first one.  That is always 0.
    starts: []const u32 = &.{},
    /// `words` for every start.
    values: []const u64 = &.{},
    known: []const bool = &.{},

    /// The number of the value that clock `i` has.
    pub fn run(s: *const Signal, i: usize) usize {
        var low: usize = 0;
        var high = s.starts.len;
        while (high - low > 1) {
            const mid = (low + high) / 2;
            if (s.starts[mid] <= i) low = mid else high = mid;
        }
        return low;
    }

    pub fn value(s: *const Signal, k: usize) ?[]const u64 {
        return if (s.known[k]) s.values[k * s.words ..][0..s.words] else null;
    }

    pub fn at(s: *const Signal, i: usize) ?[]const u64 {
        return s.value(s.run(i));
    }
};

/// Collects the changes.
const Writer = struct {
    starts: std.ArrayList(u32) = .empty,
    values: std.ArrayList(u64) = .empty,
    known: std.ArrayList(bool) = .empty,

    fn deinit(w: *Writer, gpa: Allocator) void {
        w.starts.deinit(gpa);
        w.values.deinit(gpa);
        w.known.deinit(gpa);
    }

    fn add(w: *Writer, gpa: Allocator, clock: u32, value: []const u64, known: bool) !void {
        if (w.known.items.len != 0 and w.known.items[w.known.items.len - 1] == known)
            if (!known or std.mem.eql(u64, w.values.items[w.values.items.len - value.len ..], value)) return;
        try w.starts.append(gpa, clock);
        try w.values.appendSlice(gpa, value);
        try w.known.append(gpa, known);
    }
};

pub const History = struct {
    gpa: Allocator,
    /// A ring.
    moments: []Moment = &.{},
    first: usize = 0,
    count: usize = 0,
    changes: std.ArrayList(Change) = .empty,
    copy: ?Run = null,
    /// With the other value of all doubtful bits.
    second: ?Run = null,
    /// One more moment, just before the waves that were shown last.  So the next look, or a
    /// clock back, does not have to run up to `span` clocks again.
    close: ?Moment = null,
    /// What the copy draws on when it goes back.
    paper: ?screen.Monitor = null,
    /// For the copies.
    arena: std.heap.ArenaAllocator,

    pub fn init(gpa: Allocator) History {
        return .{ .gpa = gpa, .arena = .init(gpa) };
    }

    pub fn deinit(h: *History) void {
        h.forget();
        h.gpa.free(h.moments);
        h.changes.deinit(h.gpa);
        h.arena.deinit();
    }

    /// After a jump to another state.
    pub fn forget(h: *History) void {
        for (0..h.count) |i| h.free(h.at(i));
        h.count = 0;
        h.leave();
        for (h.changes.items) |c| h.gpa.free(c.levels);
        h.changes.clearRetainingCapacity();
    }

    fn free(h: *History, m: *Moment) void {
        h.gpa.free(m.values);
        h.gpa.free(m.levels);
        h.gpa.free(m.wrong);
    }

    fn leave(h: *History) void {
        if (h.close) |*m| h.free(m);
        h.close = null;
    }

    fn at(h: *const History, i: usize) *Moment {
        return &h.moments[(h.first + i) % h.moments.len];
    }

    /// Call it before the design runs on.
    pub fn before(h: *History, r: *const Run, clock: u64, doubt: *const Doubt, monitor: ?*const screen.Monitor) !void {
        if (h.count != 0 and clock < h.at(h.count - 1).clock + span) return;
        if (h.moments.len == 0) {
            const size = r.engine.values.len * 8 + r.levels.len * 8 + doubt.wrong.len + @sizeOf(Moment);
            h.moments = try h.gpa.alloc(Moment, std.math.clamp(budget / size, 4, most_moments));
        }
        var m: *Moment = undefined;
        if (h.count == h.moments.len) {
            m = h.at(0);
            h.first = (h.first + 1) % h.moments.len;
        } else {
            m = h.at(h.count);
            m.values = try h.gpa.alloc(u64, r.engine.values.len);
            errdefer h.gpa.free(m.values);
            m.levels = try h.gpa.alloc(u64, r.levels.len);
            errdefer h.gpa.free(m.levels);
            m.wrong = try h.gpa.alloc(bool, doubt.wrong.len);
            h.count += 1;
        }
        m.clock = clock;
        r.engine.save(m.values);
        @memcpy(m.levels, r.levels);
        @memcpy(m.wrong, doubt.wrong);
        m.random_value = r.random_value;
        m.monitor = if (monitor) |x| x.* else null;
        // Changes before the first moment are of no use any more.
        const start = h.at(0).clock;
        if (h.close) |x| if (x.clock < start) h.leave();
        var old: usize = 0;
        while (old < h.changes.items.len and h.changes.items[old].clock < start) : (old += 1) h.gpa.free(h.changes.items[old].levels);
        if (old != 0) h.changes.replaceRangeAssumeCapacity(0, old, &.{});
    }

    /// Call it after an input changed, before the design runs on.
    pub fn changed(h: *History, r: *const Run, clock: u64) !void {
        // It was calculated without this change.
        if (h.close) |x| if (x.clock > clock) h.leave();
        const list = h.changes.items;
        if (list.len != 0 and list[list.len - 1].clock == clock) return @memcpy(list[list.len - 1].levels, r.levels);
        const levels = try h.gpa.dupe(u64, r.levels);
        errdefer h.gpa.free(levels);
        try h.changes.append(h.gpa, .{ .clock = clock, .levels = levels });
    }

    /// The first clock that can still be seen.
    pub fn oldest(h: *const History) ?u64 {
        return if (h.count == 0) null else h.at(0).clock;
    }

    fn momentBefore(h: *const History, clock: u64) ?*const Moment {
        var i = h.count;
        while (i > 0) {
            i -= 1;
            if (h.at(i).clock <= clock) return h.at(i);
        }
        return null;
    }

    /// The same, or the one before the last waves.
    fn nearest(h: *const History, clock: u64) ?*const Moment {
        const m = h.momentBefore(clock);
        if (h.close) |*x| if (x.clock <= clock and (m == null or m.?.clock < x.clock)) return x;
        return m;
    }

    /// Puts the copy at this moment.  Registers with a wrong value get `fill`.
    fn begin(h: *History, r: *const Run, doubt: *const Doubt, m: *const Moment, fill: u64) !*Run {
        return h.beginWith(&h.copy, r, doubt, m, fill);
    }

    fn beginWith(h: *History, which: *?Run, r: *const Run, doubt: *const Doubt, m: *const Moment, fill: u64) !*Run {
        if (which.* == null) which.* = try r.clone(h.arena.allocator());
        const copy = &which.*.?;
        copy.engine.restore(m.values);
        for (doubt.registers, m.wrong) |*x, wrong| if (wrong) {
            for (copy.engine.values[x.q..][0..engine.wordsFor(x.d.width)], 0..) |*v, i|
                v.* = fill & engine.maskOf(x.d.width - 64 * @as(u32, @intCast(i)));
        };
        @memcpy(copy.levels, m.levels);
        copy.random_value = m.random_value;
        return copy;
    }

    /// Runs the copy from one clock to another, with the inputs as they were.
    fn replay(h: *History, copy: *Run, from: u64, to: u64, comptime Watcher: type, watcher: ?*Watcher) !void {
        var next: usize = 0;
        const list = h.changes.items;
        while (next < list.len and list[next].clock < from) next += 1;
        for (from..to) |clock| {
            if (next < list.len and list[next].clock == clock) {
                @memcpy(copy.levels, list[next].levels);
                next += 1;
            }
            _ = try copy.clockWith(Watcher, clock, null, watcher);
        }
    }

    /// Clocks that are looked at before their changes are taken.
    const part = 1024;

    /// The values of some signals in one part.
    const Look = struct {
        signals: []const Signal,
        probes: []const engine.Engine.Probe,
        /// For each signal, `words` for every clock.
        values: []const []u64,
        clock: usize = 0,

        pub fn look(l: *Look, e: *engine.Engine) bool {
            for (l.signals, l.probes, l.values) |*s, *probe, to| e.readProbe(probe, to[l.clock * s.words ..][0..s.words]);
            l.clock += 1;
            return false;
        }
    };

    /// Fills the signals with their values in the `length` clocks from `from` on.  They live in
    /// `arena`.  What cannot be seen any more is unknown.
    pub fn waves(h: *History, arena: Allocator, r: *const Run, doubt: *const Doubt, from: u64, length: u32, signals: []Signal, probes: []const engine.Engine.Probe) !void {
        if (signals.len == 0 or length == 0) return;
        const gpa = h.gpa;
        const lists = try gpa.alloc(Writer, signals.len);
        @memset(lists, .{});
        defer {
            for (lists) |*l| l.deinit(gpa);
            gpa.free(lists);
        }
        h.collect(r, doubt, from, length, signals, probes, lists) catch |e| if (e != error.Unstable) return e;
        for (signals, lists) |*s, *l| {
            s.length = length;
            s.starts = try arena.dupe(u32, l.starts.items);
            s.values = try arena.dupe(u64, l.values.items);
            s.known = try arena.dupe(bool, l.known.items);
        }
    }

    fn collect(h: *History, r: *const Run, doubt: *const Doubt, from: u64, length: u32, signals: []const Signal, probes: []const engine.Engine.Probe, lists: []Writer) !void {
        const gpa = h.gpa;
        var most: u32 = 1;
        for (signals) |s| most = @max(most, s.words);
        const nothing = try gpa.alloc(u64, most);
        defer gpa.free(nothing);
        @memset(nothing, 0);
        const end = from + length;
        const start = h.nearest(from) orelse if (h.count != 0) h.at(0) else null;
        if (start == null or start.?.clock > from) for (signals, lists) |s, *l| try l.add(gpa, 0, nothing[0..s.words], false);
        const m = start orelse return;
        if (m.clock >= end) return;
        // Whatever goes wrong, what comes after the last value is unknown.
        var done: u64 = @max(from, m.clock);
        errdefer for (signals, lists) |s, *l| l.add(gpa, @intCast(done - from), nothing[0..s.words], false) catch {};

        const twice = std.mem.indexOfScalar(bool, m.wrong, true) != null;
        const one = try h.begin(r, doubt, m, 0);
        const two = if (twice) try h.beginWith(&h.second, r, doubt, m, std.math.maxInt(u64)) else null;
        if (m.clock < done) {
            const paper = if (m.monitor) |*x| paper: {
                if (h.paper == null) h.paper = try .init(h.arena.allocator());
                h.paper.?.place(x);
                break :paper &h.paper.?;
            } else null;
            // `m` can be the close one, which keep() replaces.
            const begun = m.clock;
            try h.replay(one, begun, done, screen.Monitor, paper);
            if (two) |x| try h.replay(x, begun, done, screen.Monitor, null);
            try h.keep(doubt, one, two, done, paper);
        }

        const values = try gpa.alloc([]u64, signals.len * 2);
        defer gpa.free(values);
        @memset(values, &.{});
        defer for (values) |x| gpa.free(x);
        for (values, 0..) |*x, i| if (i < signals.len or twice) {
            x.* = try gpa.alloc(u64, signals[i % signals.len].words * part);
        };
        while (done < end) {
            const to = @min(end, done + part);
            var l: Look = .{ .signals = signals, .probes = probes, .values = values[0..signals.len] };
            var other: Look = .{ .signals = signals, .probes = probes, .values = values[signals.len..] };
            // If it stops in the middle, the clocks until there are right.
            const first: anyerror!void = h.replay(one, done, to, Look, &l);
            const second: anyerror!void = if (two) |x| h.replay(x, done, to, Look, &other) else {};
            const n = if (twice) @min(l.clock, other.clock) else l.clock;
            for (signals, lists, 0..) |s, *list, k| for (0..n) |i| {
                const value = values[k][i * s.words ..][0..s.words];
                const known = !twice or std.mem.eql(u64, value, values[signals.len + k][i * s.words ..][0..s.words]);
                try list.add(gpa, @intCast(done - from + i), value, known);
            };
            done += n;
            try first;
            try second;
        }
    }

    /// Makes the state of the copies the moment that is close.
    fn keep(h: *History, doubt: *const Doubt, one: *const Run, two: ?*const Run, clock: u64, paper: ?*const screen.Monitor) !void {
        const gpa = h.gpa;
        h.leave();
        const values = try gpa.alloc(u64, one.engine.values.len);
        errdefer gpa.free(values);
        const levels = try gpa.dupe(u64, one.levels);
        errdefer gpa.free(levels);
        const wrong = try gpa.alloc(bool, doubt.registers.len);
        one.engine.save(values);
        for (doubt.registers, wrong) |*x, *w| {
            const words = engine.wordsFor(x.d.width);
            w.* = if (two) |t| !std.mem.eql(u64, one.engine.values[x.q..][0..words], t.engine.values[x.q..][0..words]) else false;
        }
        h.close = .{ .clock = clock, .values = values, .levels = levels, .wrong = wrong, .random_value = one.random_value, .monitor = if (paper) |x| x.* else null };
    }

    /// Puts the design back to an earlier clock.  Returns false if that is too long ago.
    pub fn back(h: *History, r: *Run, doubt: *Doubt, clock: u64, monitor: ?*screen.Monitor) !bool {
        const near = h.nearest(clock) orelse return false;
        if (clock - near.clock > longest) return false;
        const twice = std.mem.indexOfScalar(bool, near.wrong, true) != null;
        const ends = try h.gpa.alloc(u64, r.engine.values.len);
        defer h.gpa.free(ends);
        if (twice) {
            const copy = try h.begin(r, doubt, near, std.math.maxInt(u64));
            try h.replay(copy, near.clock, clock, screen.Monitor, null);
            copy.engine.save(ends);
        }
        if (monitor) |m| {
            if (h.paper == null) h.paper = try .init(h.arena.allocator());
            const paper = &h.paper.?;
            // In the same picture, the lines above are still there.  If not, it must be
            // drawn again, and the one before too.
            var start = near;
            for (0..2) |_| {
                const copy = try h.begin(r, doubt, start, 0);
                paper.place(&start.monitor.?);
                try h.replay(copy, start.clock, clock, screen.Monitor, paper);
                if (start != near) {
                    m.copy(paper);
                    break;
                }
                if (paper.pictures == m.pictures) {
                    m.place(paper);
                    break;
                }
                // Long enough for two pictures, and the one that is just being drawn.
                start = h.momentBefore(clock -| 3 * m.frame_clocks) orelse h.at(0);
                if (start == near) {
                    m.copy(paper);
                    break;
                }
            }
        } else {
            const copy = try h.begin(r, doubt, near, 0);
            try h.replay(copy, near.clock, clock, screen.Monitor, null);
        }
        const copy = &h.copy.?;
        for (doubt.registers, doubt.wrong) |*x, *wrong| {
            const words = engine.wordsFor(x.d.width);
            wrong.* = twice and !std.mem.eql(u64, copy.engine.values[x.q..][0..words], ends[x.q..][0..words]);
        }
        r.engine.restore(copy.engine.values);
        @memcpy(r.levels, copy.levels);
        r.random_value = copy.random_value;
        doubt.forget();
        // What came later did not happen.
        if (h.close) |x| if (x.clock > clock) h.leave();
        while (h.count != 0 and h.at(h.count - 1).clock > clock) {
            h.count -= 1;
            h.free(h.at(h.count));
        }
        while (h.changes.items.len != 0 and h.changes.items[h.changes.items.len - 1].clock > clock) h.gpa.free(h.changes.pop().?.levels);
        return true;
    }
};
