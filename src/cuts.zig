// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Decides where compile.zig cuts the row of steps into groups.
//!
//! A group runs completely when one thing that it reads has changed.  So steps
//! that change at the same moments belong together, and a cut should not go
//! through many values, because those must be stored and loaded again.
//!
//! The row itself stays as it is.  It follows the chains of steps, and putting
//! steps elsewhere because of when they change was slower: it broke the chains.
//!
//! When steps change is recorded once, during the first clocks of the design.
//! A bad recording makes the design slower, never wrong: every cut is safe.
const std = @import("std");
const Allocator = std.mem.Allocator;

/// At which moments each step ran.  A moment is one clock.
pub const Record = struct {
    /// A row of `words` words for every step, one bit per moment.
    ran: []u64,
    words: usize,
    moment: usize = 0,
    /// For gates.zig: at how many of the moments each simple part of a condition held.
    held: []const u32 = &.{},

    pub const most_moments = 1 << 12;
    /// Large designs record fewer moments.
    const most_words = 1 << 22;

    pub fn init(arena: Allocator, steps: usize) !Record {
        const words = std.math.clamp(most_words / @max(1, steps), 1, most_moments / 64);
        const ran = try arena.alloc(u64, steps * words);
        @memset(ran, 0);
        return .{ .ran = ran, .words = words };
    }

    pub fn moments(r: *const Record) usize {
        return r.words * 64;
    }

    pub fn mark(r: *Record, step: usize) void {
        r.ran[step * r.words + r.moment / 64] |= @as(u64, 1) << @intCast(r.moment % 64);
    }

    pub fn of(r: *const Record, step: usize) []const u64 {
        return r.ran[step * r.words ..][0..r.words];
    }
};

/// What running a group costs, compared to one step.  Measured with Pac-Man and
/// Butterfly-Escape.
const group_cost = 40;
const load_cost = 8;
const store_cost = 16;
/// Added to how often a group runs, so that steps that never ran are not free.
const at_least = 0.0005;

pub const Row = struct {
    /// The steps in the order in which they are calculated.
    steps: []const u32,
    /// What each place in the row reads: an earlier place, or a number from
    /// `steps.len` on for a value that no step in the row makes.
    reads: []const []const u32,
    /// All numbers in `reads` are lower than this.
    keys: usize,
    /// The last place that reads each result, or `outside` when something else
    /// needs it too.
    last_use: []const u32,
    /// Places where a cut must be.
    must: []const bool,

    pub const outside = std.math.maxInt(u32);
};

/// Returns for every place whether a new group begins there.  No group gets more
/// than `most` steps.  Tries every possible group and keeps the cheapest way to
/// get to each place, so the result is the best there is for these costs.
pub fn choose(gpa: Allocator, row: *const Row, record: *const Record, most: u32) ![]bool {
    const n = row.steps.len;
    const begins = try gpa.alloc(bool, n);
    errdefer gpa.free(begins);
    @memset(begins, false);
    const best = try gpa.alloc(f64, n + 1);
    defer gpa.free(best);
    const from = try gpa.alloc(usize, n + 1);
    defer gpa.free(from);
    const counted = try gpa.alloc(usize, row.keys);
    defer gpa.free(counted);
    @memset(counted, 0);
    const together = try gpa.alloc(u64, record.words);
    defer gpa.free(together);

    best[0] = 0;
    for (1..n + 1) |end| {
        // Groups that end here, starting with only the last step.
        best[end] = std.math.inf(f64);
        @memset(together, 0);
        var loads: f64 = 0;
        var stores: f64 = 0;
        var first = end;
        while (first > 0 and end - first < most) {
            first -= 1;
            // a result of the group itself is not loaded
            if (counted[first] == end) loads -= 1;
            counted[first] = end;
            for (row.reads[first]) |key| if (counted[key] != end) {
                counted[key] = end;
                loads += 1;
            };
            if (row.last_use[first] >= end) stores += 1;
            var ran: u64 = 0;
            for (together, record.of(row.steps[first])) |*all, one| {
                all.* |= one;
                ran += @popCount(all.*);
            }
            const often = @as(f64, @floatFromInt(ran)) / @as(f64, @floatFromInt(record.moments())) + at_least;
            const size: f64 = @floatFromInt(end - first);
            const cost = best[first] + often * (group_cost + size + load_cost * loads + store_cost * stores);
            if (cost < best[end]) {
                best[end] = cost;
                from[end] = first;
            }
            if (row.must[first]) break;
        }
    }
    var end = n;
    while (end > 0) {
        end = from[end];
        begins[end] = true;
    }
    return begins;
}

fn testRow(steps: []const u32, reads: []const []const u32, last_use: []const u32, must: []const bool) Row {
    return .{ .steps = steps, .reads = reads, .keys = steps.len + 1, .last_use = last_use, .must = must };
}

test "steps that run at other moments get their own group" {
    const gpa = std.testing.allocator;
    var ran: [100]u64 = undefined;
    // the first 50 run always, the rest only once
    for (&ran, 0..) |*r, i| r.* = if (i < 50) ~@as(u64, 0) else 1;
    const record: Record = .{ .ran = &ran, .words = 1 };
    var steps: [100]u32 = undefined;
    var last: [100]u32 = undefined;
    var reads: [100][]const u32 = undefined;
    for (&steps, &last, &reads, 0..) |*s, *l, *r, i| {
        s.* = @intCast(i);
        l.* = @intCast(i + 1);
        r.* = if (i == 0) &.{100} else steps[i - 1 .. i];
    }
    const no: [100]bool = @splat(false);
    const row = testRow(&steps, &reads, &last, &no);
    const begins = try choose(gpa, &row, &record, 80);
    defer gpa.free(begins);
    for (begins, 0..) |b, i| try std.testing.expectEqual(i == 0 or i == 50, b);
}

test "cuts go where few values cross, not too far apart, and where they must" {
    const gpa = std.testing.allocator;
    var ran: [8]u64 = @splat(~@as(u64, 0));
    const record: Record = .{ .ran = &ran, .words = 1 };
    // 0, 1 and 2 go into 3.  Before 4, only the result of 3 crosses.
    const row = testRow(
        &.{ 0, 1, 2, 3, 4, 5, 6, 7 },
        &.{ &.{8}, &.{8}, &.{8}, &.{ 0, 1, 2 }, &.{3}, &.{4}, &.{5}, &.{ 3, 4, 5, 6 } },
        &.{ 3, 3, 3, 7, 7, 7, 7, Row.outside },
        &@as([8]bool, @splat(false)),
    );
    const begins = try choose(gpa, &row, &record, 5);
    defer gpa.free(begins);
    try std.testing.expectEqualSlices(bool, &.{ true, false, false, false, true, false, false, false }, begins);

    var forced = row;
    forced.must = &.{ false, false, false, false, false, false, true, false };
    const other = try choose(gpa, &forced, &record, 8);
    defer gpa.free(other);
    try std.testing.expect(other[0] and other[6]);

    const small = try choose(gpa, &row, &record, 1);
    defer gpa.free(small);
    for (small) |b| try std.testing.expect(b);
}

test "a large design records fewer moments" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var r: Record = try .init(arena.allocator(), 100_000);
    try std.testing.expect(r.words < Record.most_moments / 64 and r.words > 0);
    r.moment = r.moments() - 1;
    r.mark(99_999);
    try std.testing.expectEqual(@as(u64, 1) << 63, r.of(99_999)[r.words - 1]);
}
