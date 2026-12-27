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
//! notices.  The copy may also run on, beyond now.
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

/// What a signal was, clock by clock.  Without a pointer into the engine, because the
/// window draws it while the engine goes on, or is gone.
pub const Signal = struct {
    /// Bits of one value, and words.
    width: u32,
    words: u32,
    /// `words` for every clock.
    values: []u64,
    known: []bool,

    pub fn at(s: *const Signal, i: usize) ?[]const u64 {
        return if (s.known[i]) s.values[i * s.words ..][0..s.words] else null;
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
        for (h.changes.items) |c| h.gpa.free(c.levels);
        h.changes.clearRetainingCapacity();
    }

    fn free(h: *History, m: *Moment) void {
        h.gpa.free(m.values);
        h.gpa.free(m.levels);
        h.gpa.free(m.wrong);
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
        var old: usize = 0;
        while (old < h.changes.items.len and h.changes.items[old].clock < start) : (old += 1) h.gpa.free(h.changes.items[old].levels);
        if (old != 0) h.changes.replaceRangeAssumeCapacity(0, old, &.{});
    }

    /// Call it after an input changed, before the design runs on.
    pub fn changed(h: *History, r: *const Run, clock: u64) !void {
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

    /// Puts the copy at this moment.  Registers with a wrong value get `fill`.
    fn begin(h: *History, r: *const Run, doubt: *const Doubt, m: *const Moment, fill: u64) !*Run {
        if (h.copy == null) h.copy = try r.clone(h.arena.allocator());
        const copy = &h.copy.?;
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

    const Look = struct {
        signals: []Signal,
        probes: []const engine.Engine.Probe,
        from: u64,
        clock: u64,
        /// The second copy compares instead.
        compare: bool,
        other: []u64,

        pub fn look(l: *Look, e: *engine.Engine) bool {
            const clock = l.clock;
            l.clock += 1;
            if (clock < l.from) return false;
            const i = clock - l.from;
            for (l.signals, l.probes) |*s, *probe| {
                const place = s.values[i * s.words ..][0..s.words];
                if (!l.compare) {
                    e.readProbe(probe, place);
                    s.known[i] = true;
                } else {
                    e.readProbe(probe, l.other[0..s.words]);
                    if (!std.mem.eql(u64, place, l.other[0..s.words])) s.known[i] = false;
                }
            }
            return false;
        }
    };

    /// Fills the signals with their values from clock `from` on.  What cannot be seen any
    /// more stays unknown.
    pub fn waves(h: *History, r: *const Run, doubt: *const Doubt, from: u64, signals: []Signal, probes: []const engine.Engine.Probe) !void {
        for (signals) |*s| @memset(s.known, false);
        if (signals.len == 0 or h.count == 0) return;
        const start = h.momentBefore(from) orelse h.at(0);
        const length = signals[0].known.len;
        if (start.clock >= from + length) return;
        var most: u32 = 1;
        for (signals) |s| most = @max(most, s.words);
        const other = try h.gpa.alloc(u64, most);
        defer h.gpa.free(other);
        const twice = std.mem.indexOfScalar(bool, start.wrong, true) != null;
        for ([_]u64{ 0, std.math.maxInt(u64) }) |fill| {
            var l: Look = .{ .signals = signals, .probes = probes, .from = from, .clock = start.clock, .compare = fill != 0, .other = other };
            const copy = try h.begin(r, doubt, start, fill);
            h.replay(copy, start.clock, from + length, Look, &l) catch |e| if (e != error.Unstable) return e;
            if (!twice) break;
        }
    }

    /// Puts the design back to an earlier clock.  Returns false if that is too long ago.
    pub fn back(h: *History, r: *Run, doubt: *Doubt, clock: u64, monitor: ?*screen.Monitor) !bool {
        const near = h.momentBefore(clock) orelse return false;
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
        while (h.count != 0 and h.at(h.count - 1).clock > clock) {
            h.count -= 1;
            h.free(h.at(h.count));
        }
        while (h.changes.items.len != 0 and h.changes.items[h.changes.items.len - 1].clock > clock) h.gpa.free(h.changes.pop().?.levels);
        return true;
    }
};
