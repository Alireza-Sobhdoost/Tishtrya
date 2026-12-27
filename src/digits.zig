// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! What a person reads on the seven-segment digits.
//!
//! Many boards have one set of wires for the segments of all digits, and one more wire
//! per digit that says whose turn it is.  The design lights one digit after the other, so
//! quickly that all of them seem to be on:
//!
//!   select   ▔▔digit 0▔▔│▔▔digit 1▔▔│▔▔digit 2▔▔│▔▔digit 3▔▔│▔▔digit 0▔▔
//!   segments     "8"    │    "0"    │    "1"    │    "2"    │    "8"
//!                 ▲ the state we have    └── a copy runs ahead ──►┘ until here
//!
//! At one moment there is only one digit to see.  So a copy of the design runs ahead until
//! every digit had its turn.  This depends only on the state, so the answer is the same in
//! every mode.  The design itself does not move.
const std = @import("std");
const board = @import("board.zig");
const pieces = @import("pieces.zig");
const Run = @import("run.zig").Run;
const Allocator = std.mem.Allocator;

/// The segments that are on at this moment.  Bit 0 is segment a, bit 7 the point.
pub fn segments(r: *const Run, p: *const board.Part) u8 {
    if (p.separate.len != 0) {
        var lit: u8 = 0;
        for (p.separate, 0..) |pin, i| {
            const on = (r.engine.get(pin.port) & pin.mask() != 0) == (p.active == .high);
            lit |= @as(u8, @intFromBool(on)) << @intCast(i);
        }
        return lit;
    }
    const all = p.pin.mask() >> p.pin.shift;
    const levels = r.engine.get(p.pin.port) >> p.pin.shift & all;
    return @intCast(if (p.active == .high) levels else levels ^ all);
}

/// Whether some digits share their wires.
pub fn share(b: *const board.Board) bool {
    for (b.digits) |*p| if (p.select != null) return true;
    return false;
}

pub const Looker = struct {
    parts: []const board.Part,
    /// So many clocks at most.  What is on less than 50 times per second would flicker on
    /// the real board, too.
    most: u64,
    copy: Run,
    /// The outputs of the digits, and what they were.
    ports: []const u32,
    old: []u64,
    /// For each digit: whether it has its turn and what it shows then, for how many clocks
    /// it had its turn, and for how many each segment was on.
    has_turn: []bool,
    shows: []u8,
    selected: []u64,
    on: [][8]u64,

    pub fn init(arena: Allocator, r: *const Run) !Looker {
        const b = &r.board.?;
        const n = b.digits.len;
        var ports: std.ArrayList(u32) = .empty;
        for (b.digits) |*p| {
            try add(arena, &ports, p.pin.port);
            for (p.separate) |pin| try add(arena, &ports, pin.port);
            if (p.select) |x| try add(arena, &ports, x.pin.port);
        }
        return .{
            .parts = b.digits,
            .most = @max(1, b.hz / 50),
            .copy = try r.clone(arena),
            .ports = ports.items,
            .old = try arena.alloc(u64, ports.items.len),
            .has_turn = try arena.alloc(bool, n),
            .shows = try arena.alloc(u8, n),
            .selected = try arena.alloc(u64, n),
            .on = try arena.alloc([8]u64, n),
        };
    }

    fn add(arena: Allocator, list: *std.ArrayList(u32), port: u32) !void {
        if (std.mem.indexOfScalar(u32, list.items, port) == null) try list.append(arena, port);
    }

    /// `r` has run all clocks before `clock`.
    pub fn look(l: *Looker, r: *const Run, clock: u64, lit: []u8) void {
        pieces.copyState(&l.copy, r);
        l.lookAhead(clock, lit);
    }

    /// The same from the state that is already in `copy`.
    fn lookAhead(l: *Looker, clock: u64, lit: []u8) void {
        @memset(l.selected, 0);
        @memset(l.on, @splat(0));
        // A design that does not settle shows what it showed until then.
        l.copy.engine.settle() catch {};
        for (l.ports, l.old) |port, *old| old.* = l.copy.engine.get(port);
        // Which digits had their turn last, without the dark moments in between.
        var turn = l.see();
        var first: ?u64 = null;
        var since: u64 = 0;
        var i: u64 = 0;
        while (i < l.most) {
            _ = l.copy.clock(clock + i, null, null) catch break;
            i += 1;
            if (!l.changed()) continue;
            l.count(i - since);
            since = i;
            const next = l.see();
            if (next == 0 or next == turn) continue;
            if (first == null) first = next else if (first.? == next) break;
            turn = next;
        }
        l.count(@max(1, i - since));
        for (lit, l.selected, l.on) |*to, selected, *on| {
            to.* = 0;
            // Some designs change the segments a clock after the digit.  Nobody sees that.
            for (on, 0..) |n, k| if (n != 0 and n * 8 >= selected) {
                to.* |= @as(u8, 1) << @intCast(k);
            };
        }
    }

    fn changed(l: *Looker) bool {
        var any = false;
        for (l.ports, l.old) |port, *old| {
            const now = l.copy.engine.get(port);
            any = any or now != old.*;
            old.* = now;
        }
        return any;
    }

    /// Notes what there is to see now.  Returns one bit for every digit that shares its
    /// wires and has its turn.
    fn see(l: *Looker) u64 {
        var selection: u64 = 0;
        for (l.parts, l.has_turn, l.shows, 0..) |*p, *has_turn, *shows, i| {
            has_turn.* = if (p.select) |*x| l.copy.engine.get(x.pin.port) & x.pin.mask() == x.bits(true) else true;
            shows.* = segments(&l.copy, p);
            if (p.select != null and has_turn.*) selection |= @as(u64, 1) << @intCast(i % 64);
        }
        return selection;
    }

    /// What see() noted was there for so many clocks.
    fn count(l: *Looker, clocks: u64) void {
        for (l.has_turn, l.shows, l.selected, l.on) |has_turn, shows, *selected, *on| if (has_turn) {
            selected.* += clocks;
            for (on, 0..) |*n, k| if (shows >> @intCast(k) & 1 != 0) {
                n.* += clocks;
            };
        };
    }
};

/// Looks at the digits on a thread of its own, for a window that must not wait.
pub const Eyes = struct {
    io: std.Io,
    looker: Looker,
    thread: std.Thread = undefined,
    lock: std.Io.Mutex = .init,
    wake: std.Io.Condition = .init,
    // From here on: only with the lock.
    clock: u64 = 0,
    phase: enum { idle, looking, quit } = .idle,
    /// The state came from before a jump.
    useless: bool = false,
    lit: []u8,

    /// Lives in `arena`.
    pub fn create(io: std.Io, arena: Allocator, r: *const Run) !*Eyes {
        const x = try arena.create(Eyes);
        x.* = .{ .io = io, .looker = try .init(arena, r), .lit = try arena.alloc(u8, r.board.?.digits.len) };
        @memset(x.lit, 0);
        x.thread = try std.Thread.spawn(.{}, work, .{x});
        return x;
    }

    pub fn destroy(x: *Eyes) void {
        x.lock.lockUncancelable(x.io);
        x.phase = .quit;
        x.lock.unlock(x.io);
        x.wake.signal(x.io);
        x.thread.join();
    }

    /// Gives what was seen last, and looks at `r` now if there is time.
    pub fn glance(x: *Eyes, r: *const Run, clock: u64, lit: []u8) void {
        x.lock.lockUncancelable(x.io);
        defer x.lock.unlock(x.io);
        @memcpy(lit, x.lit);
        if (x.phase != .idle) return;
        pieces.copyState(&x.looker.copy, r);
        x.clock = clock;
        x.phase = .looking;
        x.wake.signal(x.io);
    }

    /// Somebody looked at the digits after a jump.
    pub fn replace(x: *Eyes, lit: []const u8) void {
        x.lock.lockUncancelable(x.io);
        defer x.lock.unlock(x.io);
        @memcpy(x.lit, lit);
        x.useless = x.phase == .looking;
    }

    fn work(x: *Eyes) void {
        var buffer: [64]u8 = undefined;
        x.lock.lockUncancelable(x.io);
        defer x.lock.unlock(x.io);
        while (true) {
            switch (x.phase) {
                .quit => return,
                .idle => {
                    x.wake.waitUncancelable(x.io, &x.lock);
                    continue;
                },
                .looking => {},
            }
            const clock = x.clock;
            const lit = buffer[0..x.lit.len];
            x.lock.unlock(x.io);
            x.looker.lookAhead(clock, lit);
            x.lock.lockUncancelable(x.io);
            if (!x.useless) @memcpy(x.lit, lit);
            x.useless = false;
            if (x.phase == .looking) x.phase = .idle;
        }
    }
};
