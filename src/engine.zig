// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Runs a netlist on the CPU, one clock edge at a time.
//!
//! All values live in one array of 64-bit words, so saving and restoring the
//! whole design is one copy.  Bits are 0 or 1 only; an undefined bit is 0.
//!
//! A change on an input is carried out in rounds, until nothing changes:
//!   1. calculate the logic, in an order in which every step comes after
//!      everything it needs,
//!   2. find the clocks that moved,
//!   3. let every register and memory on those clocks read its inputs,
//!   4. only then write all their new values.
//! Steps 3 and 4 are apart so that n2 <= n1; n3 <= n2 works in any order.  A
//! clock made by a register moves in the next round, after that register.
const std = @import("std");
const Allocator = std.mem.Allocator;
const nl = @import("netlist.zig");
const analysis = @import("analysis.zig");
const cuts = @import("cuts.zig");
const Bit = nl.Bit;
const Cell = nl.Cell;

pub const Mode = enum {
    /// Calculate all logic every time.  Simple; the reference for the other.
    everything,
    /// Calculate only what has a changed input.
    changed,
    /// The same in groups of steps, as machine code.  Made by compile.zig.
    compiled,
    /// Like compiled, and many pieces of time at once on a GPU.  Made by gpu.zig.
    gpu,
};

/// One group of steps as machine code.  Gets the values and the active bits.
pub const Group = *const fn (noalias [*]u64, noalias [*]u64) callconv(.c) void;
/// clockEdges() as machine code.  Gets the values, the pending words and the
/// active bits.
pub const Edges = *const fn (noalias [*]u64, noalias [*]u64, noalias [*]u64) callconv(.c) bool;

/// Where a cell gets one input from: pieces of the value array, put together.
pub const Operand = struct {
    width: u32,
    /// The constant bits, with 0 where the pieces go.
    constant: []const u64,
    pieces: []const Piece,

    pub const Piece = struct { word: u32, shift: u6, to_shift: u6, to_word: u32, mask: u64 };
};

pub const Step = struct {
    kind: nl.Kind,
    signed: bool,
    /// For shift and shiftx: a negative amount shifts left.
    signed_amount: bool = false,
    /// Everything fits in 64 bits.
    narrow: bool,
    y: u32,
    y_width: u32,
    a: Operand,
    b: Operand,
    s: Operand,
    /// For mux and pmux: what each select bit chooses.
    choices: []const Operand,
    /// For a memory read.
    memory: u32 = no_memory,
};
pub const no_memory = std.math.maxInt(u32);

pub const Memory = struct {
    name: []const u8,
    writable: bool,
    base: u32,
    words: u32,
    width: u32,
    size: u32,
    offset: u32,
    readers: []u32,
};

pub const Level = struct { from: Operand, active_high: bool };

pub const Register = struct {
    d: Operand,
    q: u32,
    slot: u32,
    enable: ?Level,
    sync_reset: ?Level,
    /// The enable also holds back the synchronous reset.
    enable_first: bool,
    async_reset: ?Level,
    /// What the asynchronous reset gives, if it is not always the same.
    load: ?Operand = null,
    reset_value: []const u64,
    pending: u32,
    /// The old value never matters, see fleeting.zig.
    fleeting: bool = false,
};

const WritePort = struct { memory: u32, address: Operand, data: Operand, enable: Operand, pending: u32 };

pub const Clock = struct {
    from: Operand,
    previous: u32, // word in the value array
    rising: Users = .{},
    falling: Users = .{},

    pub const Users = struct { registers: []u32 = &.{}, writes: []u32 = &.{} };
};

pub const Frozen = struct { q: u32, width: u32 };

pub const Pin = struct { name: []const u8, value: Operand, word: u32, slot: u32, feeds_logic: bool };

pub fn wordsFor(width: usize) u32 {
    return @intCast((width + 63) / 64);
}
pub fn maskOf(width: u32) u64 {
    return if (width >= 64) ~@as(u64, 0) else (@as(u64, 1) << @intCast(width)) - 1;
}

pub const Engine = struct {
    mode: Mode,
    values: []u64,
    inputs: []const Pin,
    outputs: []const Pin,
    /// Steps calculated so far, to see how much was skipped.
    steps_done: u64 = 0,

    steps: []const Step,
    memories: []const Memory,
    registers: []const Register,
    writes: []const WritePort,
    clocks: []const Clock,
    async_registers: []const u32,
    /// Registers that never change, see predict.zig.
    frozen: []const Frozen = &.{},
    /// Steps that use each slot (a slot is the output of one cell or port).
    users: []const []const u32,
    slot_of_step: []const u32,

    /// Set by compile.zig.  Then `users` and `active` are about groups.
    groups: []const Group = &.{},
    group_sizes: []const u32 = &.{},
    edges: ?Edges = null,
    /// Counts steps that ran inside `edges`.
    lazy_steps: *u64 = undefined,

    /// One bit per step that must be calculated again.
    active: []u64,
    any_active: bool = true,
    /// Where to note which steps run, see cuts.zig.  Only in mode `changed`.
    record: ?*cuts.Record = null,
    pending: []u64,
    /// Registers and writes to carry out at the end of this round.
    due_registers: []u32,
    due_writes: []u32,
    scratch: [3][]u64,
    /// Bit position of every net in `values`.
    place: []const u32,

    /// Everything lives in `arena`.
    pub fn init(arena: Allocator, n: *const nl.Netlist, a: *const analysis.Analysis, mode: Mode, problem: *nl.Problem) !Engine {
        var b: Builder = .{ .arena = arena, .n = n, .problem = problem };
        var e = try b.build(a);
        e.mode = mode;
        @memset(e.active, ~@as(u64, 0));
        e.calculate();
        for (e.clocks) |c| e.values[c.previous] = e.read1(&c.from);
        return e;
    }

    pub fn findInput(e: *const Engine, name: []const u8) ?u32 {
        return find(e.inputs, name);
    }
    pub fn findOutput(e: *const Engine, name: []const u8) ?u32 {
        return find(e.outputs, name);
    }
    fn find(pins: []const Pin, name: []const u8) ?u32 {
        for (pins, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) return @intCast(i);
        return null;
    }

    /// Takes effect at the next settle().  Bits above 64 are set to 0.
    pub fn set(e: *Engine, input: u32, value: u64) void {
        const p = &e.inputs[input];
        const v = value & maskOf(p.value.width);
        if (e.values[p.word] == v) return;
        e.values[p.word] = v;
        if (p.feeds_logic) e.touch(p.slot);
    }

    /// Carries out all changes, including every clock edge they cause.
    pub fn settle(e: *Engine) error{Unstable}!void {
        for (0..1000) |_| {
            if (e.any_active) e.calculate();
            if (!e.clockEdges()) return;
        }
        return error.Unstable;
    }

    /// The lowest 64 bits of an output.
    pub fn get(e: *const Engine, output: u32) u64 {
        const o = &e.outputs[output].value;
        if (o.width <= 64) return e.read1(o);
        var v: u64 = o.constant[0];
        for (o.pieces) |p| if (p.to_word == 0) {
            v |= ((e.values[p.word] >> p.shift) & p.mask) << p.to_shift;
        };
        return v;
    }

    /// All bits of an output, lowest word first.
    pub fn getWide(e: *const Engine, output: u32, buffer: []u64) []const u64 {
        const o = &e.outputs[output].value;
        const words = buffer[0..wordsFor(o.width)];
        e.read(o, words, false);
        return words;
    }

    /// Copies the complete state of the design.
    pub fn save(e: *const Engine, to: []u64) void {
        @memcpy(to, e.values);
    }
    pub fn restore(e: *Engine, from: []const u64) void {
        @memcpy(e.values, from);
        e.wakeAll();
    }
    /// Calculates everything again.  Needed after `values` was changed directly.
    pub fn wakeAll(e: *Engine) void {
        // An input may have been set but not settled when it was saved.
        @memset(e.active, ~@as(u64, 0));
        e.any_active = true;
    }

    /// Call it after changing registers directly, between two clocks.  Calculates
    /// the logic, and no clock seems to have moved.
    pub fn realign(e: *Engine) void {
        e.wakeAll();
        e.calculate();
        for (e.clocks) |*c| e.values[c.previous] = e.read1(&c.from);
    }

    /// A second engine for the same design, with the same state.  They share only
    /// what never changes, so each can run on its own thread.
    pub fn clone(e: *const Engine, arena: Allocator) !Engine {
        var c = e.*;
        c.values = try arena.dupe(u64, e.values);
        c.active = try arena.dupe(u64, e.active);
        c.pending = try arena.dupe(u64, e.pending);
        c.due_registers = try arena.dupe(u32, e.due_registers);
        c.due_writes = try arena.dupe(u32, e.due_writes);
        for (&c.scratch) |*s| s.* = try arena.dupe(u64, s.*);
        if (e.mode == .compiled) c.lazy_steps = &c.pending[(@intFromPtr(e.lazy_steps) - @intFromPtr(e.pending.ptr)) / @sizeOf(u64)];
        c.steps_done = 0;
        c.wakeAll();
        return c;
    }

    /// A way to read any net, also inside the design.
    pub const Probe = struct {
        value: Operand,
        /// Steps between the nearest registers and this net, in order.  Compiled
        /// code does not store every value, and leaves some old because nobody
        /// takes them, so these are calculated again.  Otherwise empty.
        steps: []const u32,
        /// What the steps overwrite.
        saved: []u64,
    };

    /// `bits` must have drivers.  Make probes after compile.apply().
    pub fn probe(e: *const Engine, arena: Allocator, bits: []const Bit) !Probe {
        var b: Builder = .{ .arena = arena, .n = undefined, .problem = undefined, .place = @constCast(e.place) };
        const value = try b.operand(bits);
        if (e.mode != .compiled) return .{ .value = value, .steps = &.{}, .saved = &.{} };
        const no_step = std.math.maxInt(u32);
        const step_of = try arena.alloc(u32, e.values.len);
        defer arena.free(step_of);
        @memset(step_of, no_step);
        for (e.steps, 0..) |*s, i| @memset(step_of[s.y..][0..wordsFor(s.y_width)], @intCast(i));
        const needed = try arena.alloc(bool, e.steps.len);
        defer arena.free(needed);
        @memset(needed, false);
        const mark = struct {
            fn f(o: *const Operand, of: []const u32, to: []bool) void {
                for (o.pieces) |p| if (of[p.word] != no_step) {
                    to[of[p.word]] = true;
                };
            }
        }.f;
        mark(&value, step_of, needed);
        // A step only needs earlier ones, so one pass from the end is enough.
        var steps: std.ArrayList(u32) = .empty;
        var words: usize = 0;
        var i = e.steps.len;
        while (i > 0) {
            i -= 1;
            if (!needed[i]) continue;
            const s = &e.steps[i];
            for ([_]*const Operand{ &s.a, &s.b, &s.s }) |o| mark(o, step_of, needed);
            for (s.choices) |*o| mark(o, step_of, needed);
            try steps.append(arena, @intCast(i));
            words += wordsFor(s.y_width);
        }
        std.mem.reverse(u32, steps.items);
        return .{ .value = value, .steps = steps.items, .saved = try arena.alloc(u64, words) };
    }

    /// Fills `out`, lowest word first.  The design does not notice: compiled code
    /// compares with its old values to see what changed, so those are put back.
    pub fn readProbe(e: *Engine, p: *const Probe, out: []u64) void {
        var at: usize = 0;
        for (p.steps) |i| {
            const s = &e.steps[i];
            const y = e.values[s.y..][0..wordsFor(s.y_width)];
            @memcpy(p.saved[at..][0..y.len], y);
            at += y.len;
            _ = e.run(s);
        }
        e.read(&p.value, out, false);
        at = 0;
        for (p.steps) |i| {
            const s = &e.steps[i];
            const y = e.values[s.y..][0..wordsFor(s.y_width)];
            @memcpy(y, p.saved[at..][0..y.len]);
            at += y.len;
        }
    }

    // Reading values

    pub fn read1(e: *const Engine, o: *const Operand) u64 {
        if (o.width == 0) return 0;
        var v = o.constant[0];
        for (o.pieces) |p| v |= ((e.values[p.word] >> p.shift) & p.mask) << p.to_shift;
        return v;
    }

    /// Fills all of `out`, extending or cutting the operand to fit.
    fn read(e: *const Engine, o: *const Operand, out: []u64, signed: bool) void {
        @memset(out, 0);
        const own = @min(out.len, o.constant.len);
        @memcpy(out[0..own], o.constant[0..own]);
        for (o.pieces) |p| if (p.to_word < out.len) {
            out[p.to_word] |= ((e.values[p.word] >> p.shift) & p.mask) << p.to_shift;
        };
        if (signed) extend(out, o.width);
    }

    pub fn isActive(e: *const Engine, l: *const Level) bool {
        return (e.read1(&l.from) & 1 != 0) == l.active_high;
    }

    // Logic

    fn touch(e: *Engine, slot: u32) void {
        e.any_active = true;
        if (e.mode == .everything) return;
        for (e.users[slot]) |i| e.active[i / 64] |= @as(u64, 1) << @intCast(i % 64);
    }

    fn calculate(e: *Engine) void {
        e.any_active = false;
        if (e.mode == .everything) {
            for (e.steps) |*s| _ = e.run(s);
            e.steps_done += e.steps.len;
            return;
        }
        if (e.mode == .compiled) {
            for (e.active[0..wordsFor(e.groups.len)], 0..) |*word, w| while (word.* != 0) {
                const i = w * 64 + @ctz(word.*);
                word.* &= word.* - 1;
                if (i >= e.groups.len) break;
                e.steps_done += e.group_sizes[i];
                e.groups[i](e.values.ptr, e.active.ptr);
            };
            return;
        }
        // A step only wakes later ones, so one pass is enough.  They can be in
        // the same word, which is why it is read again after every step.
        for (e.active, 0..) |*word, w| while (word.* != 0) {
            const i = w * 64 + @ctz(word.*);
            word.* &= word.* - 1;
            if (i >= e.steps.len) break;
            e.steps_done += 1;
            if (e.record) |r| r.mark(i);
            if (e.run(&e.steps[i])) {
                for (e.users[e.slot_of_step[i]]) |u| e.active[u / 64] |= @as(u64, 1) << @intCast(u % 64);
            }
        };
    }

    /// Calculates one step.  Returns whether its result changed.
    pub fn run(e: *Engine, s: *const Step) bool {
        if (s.memory != no_memory) {
            const m = &e.memories[s.memory];
            const address = e.read1(&s.a) -% m.offset;
            var changed = false;
            for (0..m.words) |i| {
                const v = if (address < m.size) e.values[m.base + @as(usize, @intCast(address)) * m.words + i] else 0;
                changed = e.store(s.y + @as(u32, @intCast(i)), v) or changed;
            }
            return changed;
        }
        if (s.kind == .mux or s.kind == .pmux) return e.choose(s);
        if (!s.narrow) return e.runWide(s);

        const wide_a = e.read1(&s.a);
        const wide_b = e.read1(&s.b);
        const a = if (s.signed) signExtend(wide_a, s.a.width) else wide_a;
        const b = if (s.signed) signExtend(wide_b, s.b.width) else wide_b;
        const sa: i64 = @bitCast(a);
        const sb: i64 = @bitCast(b);
        const y: u64 = switch (s.kind) {
            .not => ~a,
            .pos => a,
            .@"and" => a & b,
            .@"or" => a | b,
            .xor => a ^ b,
            .xnor => ~(a ^ b),
            .reduce_and => @intFromBool(wide_a == maskOf(s.a.width)),
            .reduce_or, .reduce_bool => @intFromBool(a != 0),
            .reduce_xor => @popCount(wide_a) & 1,
            .reduce_xnor => ~@popCount(wide_a) & 1,
            .logic_not => @intFromBool(a == 0),
            .logic_and => @intFromBool(a != 0 and b != 0),
            .logic_or => @intFromBool(a != 0 or b != 0),
            .eq, .eqx => @intFromBool(a == b),
            .ne, .nex => @intFromBool(a != b),
            .lt => @intFromBool(if (s.signed) sa < sb else a < b),
            .le => @intFromBool(if (s.signed) sa <= sb else a <= b),
            .gt => @intFromBool(if (s.signed) sa > sb else a > b),
            .ge => @intFromBool(if (s.signed) sa >= sb else a >= b),
            .neg => 0 -% a,
            .add => a +% b,
            .sub => a -% b,
            .mul => a *% b,
            .div, .mod, .divfloor, .modfloor => @truncate(divide(s.kind, s.signed, a, b)),
            .shl, .sshl => if (wide_b > 63) 0 else a << @intCast(wide_b),
            .shr => shiftRight1(a & maskOf(@max(s.a.width, s.y_width)), wide_b),
            .sshr => if (s.signed) @bitCast(sa >> @intCast(@min(wide_b, 63))) else shiftRight1(a, wide_b),
            // handled above or refused by the builder
            else => unreachable,
        };
        return e.store(s.y, y & maskOf(s.y_width));
    }

    fn store(e: *Engine, word: u32, v: u64) bool {
        const changed = e.values[word] != v;
        e.values[word] = v;
        return changed;
    }

    fn storeWide(e: *Engine, word: u32, width: u32, from: []u64) bool {
        from[from.len - 1] &= maskOf(width - 64 * @as(u32, @intCast(from.len - 1)));
        const to = e.values[word..][0..from.len];
        if (std.mem.eql(u64, to, from)) return false;
        @memcpy(to, from);
        return true;
    }

    /// mux and pmux: the lowest select bit that is 1 wins; without one, A.
    fn choose(e: *Engine, s: *const Step) bool {
        var from = &s.a;
        if (s.s.width <= 64) {
            const select = e.read1(&s.s);
            if (select != 0) from = &s.choices[@ctz(select)];
        } else {
            const select = e.scratch[0][0..wordsFor(s.s.width)];
            e.read(&s.s, select, false);
            for (select, 0..) |word, i| if (word != 0) {
                from = &s.choices[i * 64 + @ctz(word)];
                break;
            };
        }
        if (s.y_width <= 64) return e.store(s.y, e.read1(from));
        const y = e.scratch[1][0..wordsFor(s.y_width)];
        e.read(from, y, false);
        return e.storeWide(s.y, s.y_width, y);
    }

    /// Any width.  Also right for narrow steps, only slower.
    fn runWide(e: *Engine, s: *const Step) bool {
        const y_words = wordsFor(s.y_width);
        const y = e.scratch[2][0..y_words];
        @memset(y, 0);
        const both = wordsFor(@max(s.a.width, s.b.width));
        switch (s.kind) {
            .not, .pos, .@"and", .@"or", .xor, .xnor, .neg, .add, .sub, .mul => {
                const a = e.scratch[0][0..y_words];
                const b = e.scratch[1][0..y_words];
                e.read(&s.a, a, s.signed);
                e.read(&s.b, b, s.signed);
                switch (s.kind) {
                    .not => for (y, a) |*r, p| {
                        r.* = ~p;
                    },
                    .pos => @memcpy(y, a),
                    .@"and" => for (y, a, b) |*r, p, q| {
                        r.* = p & q;
                    },
                    .@"or" => for (y, a, b) |*r, p, q| {
                        r.* = p | q;
                    },
                    .xor => for (y, a, b) |*r, p, q| {
                        r.* = p ^ q;
                    },
                    .xnor => for (y, a, b) |*r, p, q| {
                        r.* = ~(p ^ q);
                    },
                    .neg => subtract(y, null, a),
                    .sub => subtract(y, a, b),
                    .add => {
                        var carry: u1 = 0;
                        for (y, a, b) |*r, p, q| {
                            const one = @addWithOverflow(p, q);
                            const two = @addWithOverflow(one[0], carry);
                            r.* = two[0];
                            carry = one[1] | two[1];
                        }
                    },
                    .mul => for (a, 0..) |p, i| {
                        var carry: u64 = 0;
                        for (b[0 .. y_words - i], y[i..]) |q, *r| {
                            const product = @as(u128, p) * q + r.* + carry;
                            r.* = @truncate(product);
                            carry = @intCast(product >> 64);
                        }
                    },
                    else => unreachable,
                }
            },
            .eq, .eqx, .ne, .nex, .lt, .le, .gt, .ge, .logic_and, .logic_or => {
                const a = e.scratch[0][0..both];
                const b = e.scratch[1][0..both];
                e.read(&s.a, a, s.signed);
                e.read(&s.b, b, s.signed);
                const order = compare(a, b, s.signed);
                y[0] = @intFromBool(switch (s.kind) {
                    .eq, .eqx => order == .eq,
                    .ne, .nex => order != .eq,
                    .lt => order == .lt,
                    .le => order != .gt,
                    .gt => order == .gt,
                    .ge => order != .lt,
                    .logic_and => !isZero(a) and !isZero(b),
                    .logic_or => !isZero(a) or !isZero(b),
                    else => unreachable,
                });
            },
            .reduce_and, .reduce_or, .reduce_bool, .reduce_xor, .reduce_xnor, .logic_not => {
                const a = e.scratch[0][0..wordsFor(s.a.width)];
                e.read(&s.a, a, false);
                var ones: u64 = 0;
                for (a) |p| ones += @popCount(p);
                y[0] = @intFromBool(switch (s.kind) {
                    .reduce_and => ones == s.a.width,
                    .reduce_or, .reduce_bool => ones != 0,
                    .reduce_xor => ones % 2 == 1,
                    .reduce_xnor => ones % 2 == 0,
                    .logic_not => ones == 0,
                    else => unreachable,
                });
            },
            .div, .mod, .divfloor, .modfloor => {
                // the builder made sure that a and b fit in 64 bits
                var a = e.read1(&s.a);
                var b = e.read1(&s.b);
                if (s.signed) {
                    a = signExtend(a, s.a.width);
                    b = signExtend(b, s.b.width);
                }
                const result = divide(s.kind, s.signed, a, b);
                y[0] = @truncate(result);
                if (y.len > 1) y[1] = @truncate(result >> 64);
                if (s.signed) extend(y, 128);
            },
            .shl, .sshl, .shr, .sshr, .shift, .shiftx => {
                const width = @max(s.a.width, s.y_width);
                const a = e.scratch[0][0..wordsFor(width)];
                e.read(&s.a, a, s.signed and s.kind != .shiftx);
                a[a.len - 1] &= maskOf(width - 64 * @as(u32, @intCast(a.len - 1)));
                const amount = e.scratch[1][0..wordsFor(s.b.width)];
                e.read(&s.b, amount, false);
                const either_way = s.kind == .shift or s.kind == .shiftx;
                const left = either_way and s.signed_amount and s.b.width != 0 and
                    amount[(s.b.width - 1) / 64] >> @intCast((s.b.width - 1) % 64) != 0;
                if (left) {
                    extend(amount, s.b.width);
                    subtract(amount, null, amount);
                }
                var distance: u64 = amount[0];
                for (amount[1..]) |p| if (p != 0) {
                    distance = std.math.maxInt(u64);
                };
                if (left or s.kind == .shl or s.kind == .sshl) {
                    for (y, 0..) |*r, i| r.* = wordAt(a, @as(i128, i) * 64 - distance, 0);
                } else {
                    const fill = s.kind == .sshr and s.signed and s.a.width != 0 and
                        a[(width - 1) / 64] >> @intCast((width - 1) % 64) != 0;
                    if (fill) extend(a, width);
                    for (y, 0..) |*r, i| r.* = wordAt(a, @as(i128, i) * 64 + distance, if (fill) ~@as(u64, 0) else 0);
                }
            },
            else => unreachable,
        }
        return e.storeWide(s.y, s.y_width, y);
    }

    // Clocks and registers

    /// Returns whether a register or memory changed.
    fn clockEdges(e: *Engine) bool {
        if (e.edges) |edges| {
            const changed = edges(e.values.ptr, e.pending.ptr, e.active.ptr);
            e.any_active = e.any_active or changed;
            e.steps_done += e.lazy_steps.*;
            e.lazy_steps.* = 0;
            return changed;
        }
        var registers: usize = 0;
        var writes: usize = 0;
        for (e.clocks) |*c| {
            const now = e.read1(&c.from);
            if (now == e.values[c.previous]) continue;
            e.values[c.previous] = now;
            const users = if (now != 0) &c.rising else &c.falling;
            for (users.registers) |i| {
                if (!e.prepareRegister(&e.registers[i])) continue;
                e.due_registers[registers] = i;
                registers += 1;
            }
            for (users.writes) |i| {
                if (!e.prepareWrite(&e.writes[i])) continue;
                e.due_writes[writes] = i;
                writes += 1;
            }
        }
        // Asynchronous resets need no clock.
        for (e.async_registers) |i| {
            const r = &e.registers[i];
            if (!e.isActive(&r.async_reset.?)) continue;
            if (r.load) |*o| {
                e.read(o, e.pending[r.pending..][0..wordsFor(r.d.width)], false);
                e.due_registers[registers] = i;
                registers += 1;
                continue;
            }
            if (std.mem.eql(u64, e.values[r.q..][0..r.reset_value.len], r.reset_value)) continue;
            @memcpy(e.pending[r.pending..][0..r.reset_value.len], r.reset_value);
            e.due_registers[registers] = i;
            registers += 1;
        }

        var changed = false;
        for (e.due_registers[0..registers]) |i| {
            const r = &e.registers[i];
            const words = wordsFor(r.d.width);
            const q = e.values[r.q..][0..words];
            const next = e.pending[r.pending..][0..words];
            if (std.mem.eql(u64, q, next)) continue;
            @memcpy(q, next);
            e.touch(r.slot);
            changed = true;
        }
        // In port order: a later port wins if two write the same address.
        for (e.due_writes[0..writes]) |i| changed = e.finishWrite(&e.writes[i]) or changed;
        return changed;
    }

    fn prepareRegister(e: *Engine, r: *const Register) bool {
        if (r.async_reset) |*l| if (e.isActive(l)) return false;
        const enabled = if (r.enable) |*l| e.isActive(l) else true;
        const reset = if (r.sync_reset) |*l| e.isActive(l) else false;
        if (!enabled and !(reset and !r.enable_first)) return false;
        const next = e.pending[r.pending..][0..wordsFor(r.d.width)];
        if (reset) @memcpy(next, r.reset_value) else e.read(&r.d, next, false);
        return true;
    }

    /// Layout of the pending words: address, data, enable bits.
    fn prepareWrite(e: *Engine, w: *const WritePort) bool {
        const words = wordsFor(w.data.width);
        const enable = e.pending[w.pending + 1 + words ..][0..words];
        e.read(&w.enable, enable, false);
        if (isZero(enable)) return false;
        e.pending[w.pending] = e.read1(&w.address);
        e.read(&w.data, e.pending[w.pending + 1 ..][0..words], false);
        return true;
    }

    fn finishWrite(e: *Engine, w: *const WritePort) bool {
        const m = &e.memories[w.memory];
        const address = e.pending[w.pending] -% m.offset;
        if (address >= m.size) return false;
        const base = m.base + @as(usize, @intCast(address)) * m.words;
        const data = e.pending[w.pending + 1 ..][0..m.words];
        const enable = e.pending[w.pending + 1 + m.words ..][0..m.words];
        var changed = false;
        for (e.values[base..][0..m.words], data, enable) |*v, d, on| {
            const next = (v.* & ~on) | (d & on);
            changed = changed or next != v.*;
            v.* = next;
        }
        if (changed) {
            e.any_active = true;
            for (m.readers) |i| e.active[i / 64] |= @as(u64, 1) << @intCast(i % 64);
        }
        return changed;
    }
};

// Arithmetic on numbers of any width, lowest word first

fn signExtend(v: u64, width: u32) u64 {
    if (width == 0 or width >= 64) return v;
    const shift: u6 = @intCast(64 - width);
    return @bitCast(@as(i64, @bitCast(v << shift)) >> shift);
}

/// Copies bit width-1 into every bit above it.
fn extend(v: []u64, width: u32) void {
    if (width == 0 or width >= v.len * 64) return;
    const word = (width - 1) / 64;
    const used = width - word * 64;
    v[word] = signExtend(v[word], used);
    @memset(v[word + 1 ..], if (v[word] >> 63 != 0) ~@as(u64, 0) else 0);
}

/// y = a - b, or -b without a.  y may be b.
fn subtract(y: []u64, a: ?[]const u64, b: []const u64) void {
    var borrow: u1 = 0;
    for (y, b, 0..) |*r, q, i| {
        const one = @subWithOverflow(if (a) |p| p[i] else 0, q);
        const two = @subWithOverflow(one[0], borrow);
        r.* = two[0];
        borrow = one[1] | two[1];
    }
}

fn compare(a: []const u64, b: []const u64, signed: bool) std.math.Order {
    if (a.len == 0) return .eq;
    var i = a.len - 1;
    if (signed) {
        const top = std.math.order(@as(i64, @bitCast(a[i])), @as(i64, @bitCast(b[i])));
        if (top != .eq or i == 0) return top;
        i -= 1;
    }
    while (true) : (i -= 1) {
        const o = std.math.order(a[i], b[i]);
        if (o != .eq or i == 0) return o;
    }
}

fn isZero(v: []const u64) bool {
    for (v) |p| if (p != 0) return false;
    return true;
}

fn shiftRight1(v: u64, distance: u64) u64 {
    return if (distance > 63) 0 else v >> @intCast(distance);
}

/// The 64 bits of `v` starting at bit `at`; `beyond` is what lies above it.
fn wordAt(v: []const u64, at: i128, beyond: u64) u64 {
    const word = @divFloor(at, 64);
    const shift: u6 = @intCast(@mod(at, 64));
    const low = wordOr(v, word, beyond);
    if (shift == 0) return low;
    return low >> shift | wordOr(v, word + 1, beyond) << @intCast(64 - @as(u7, shift));
}
fn wordOr(v: []const u64, i: i128, beyond: u64) u64 {
    if (i < 0) return 0;
    return if (i < v.len) v[@intCast(i)] else beyond;
}

/// Division by zero gives 0.
fn divide(kind: nl.Kind, signed: bool, a: u64, b: u64) u128 {
    if (b == 0) return 0;
    if (!signed) return switch (kind) {
        .div, .divfloor => a / b,
        else => a % b,
    };
    // 128 bits, because the lowest number divided by -1 does not fit in 64
    const sa: i128 = @as(i64, @bitCast(a));
    const sb: i128 = @as(i64, @bitCast(b));
    const r: i128 = switch (kind) {
        .div => @divTrunc(sa, sb),
        .mod => @rem(sa, sb),
        .divfloor => @divFloor(sa, sb),
        else => sa - @divFloor(sa, sb) * sb,
    };
    return @bitCast(r);
}

/// Turns a netlist into the tables the engine runs from.
const Builder = struct {
    arena: Allocator,
    n: *const nl.Netlist,
    problem: *nl.Problem,
    /// Bit position of every net in the value array.
    place: []u32 = &.{},
    /// Slot that drives every net.
    slot_of: []u32 = &.{},
    word_count: u32 = 0,
    slot_count: u32 = 0,
    pending_count: u32 = 0,
    widest: u32 = 64,

    fn fail(b: *Builder, c: *const Cell, comptime what: []const u8) error{ OutOfMemory, BadNetlist } {
        b.problem.text = try std.fmt.allocPrint(b.arena, "cell {s} ({s}): " ++ what, .{ c.name, @tagName(c.kind) });
        return error.BadNetlist;
    }

    /// Gives an output of a cell its own words.
    fn allocate(b: *Builder, bits: []const Bit) struct { word: u32, slot: u32 } {
        const word = b.word_count;
        const slot = b.slot_count;
        b.word_count += @max(1, wordsFor(bits.len));
        b.slot_count += 1;
        b.widest = @max(b.widest, @as(u32, @intCast(bits.len)));
        for (bits, 0..) |bit, i| {
            b.place[@intFromEnum(bit)] = word * 64 + @as(u32, @intCast(i));
            b.slot_of[@intFromEnum(bit)] = slot;
        }
        return .{ .word = word, .slot = slot };
    }

    fn operand(b: *Builder, bits: []const Bit) !Operand {
        b.widest = @max(b.widest, @as(u32, @intCast(bits.len)));
        const constant = try b.arena.alloc(u64, wordsFor(bits.len));
        @memset(constant, 0);
        var pieces: std.ArrayList(Operand.Piece) = .empty;
        var i: u32 = 0;
        while (i < bits.len) {
            if (bits[i].isConst()) {
                if (bits[i] == .one) constant[i / 64] |= @as(u64, 1) << @intCast(i % 64);
                i += 1;
                continue;
            }
            const from = b.place[@intFromEnum(bits[i])];
            var length: u32 = 1;
            while (i + length < bits.len and (i + length) % 64 != 0 and (from + length) % 64 != 0 and
                !bits[i + length].isConst() and b.place[@intFromEnum(bits[i + length])] == from + length) length += 1;
            try pieces.append(b.arena, .{
                .word = from / 64,
                .shift = @intCast(from % 64),
                .to_word = i / 64,
                .to_shift = @intCast(i % 64),
                .mask = maskOf(length),
            });
            i += length;
        }
        return .{ .width = @intCast(bits.len), .constant = constant, .pieces = pieces.items };
    }

    fn level(b: *Builder, c: *const Cell, pin: []const u8, polarity: []const u8) !Level {
        return .{ .from = try b.operand(c.pin(pin)), .active_high = c.param(polarity) != 0 };
    }

    /// A parameter that holds bits, highest first.
    fn bitsOf(b: *Builder, c: *const Cell, param: []const u8, width: u32) ![]u64 {
        const v = try b.arena.alloc(u64, wordsFor(width));
        @memset(v, 0);
        for (c.params) |p| if (std.mem.eql(u8, p.name, param)) {
            for (0..@min(width, p.value.len)) |i| if (p.value[p.value.len - 1 - i] == '1') {
                v[i / 64] |= @as(u64, 1) << @intCast(i % 64);
            };
        };
        return v;
    }

    fn build(b: *Builder, a: *const analysis.Analysis) !Engine {
        const arena = b.arena;
        const n = b.n;
        b.place = try arena.alloc(u32, n.names.len);
        b.slot_of = try arena.alloc(u32, n.names.len);

        // 1. a place for every value
        var inputs: std.ArrayList(Pin) = .empty;
        for (n.ports) |p| if (p.input) {
            const at = b.allocate(p.bits);
            try inputs.append(arena, .{ .name = p.name, .value = try b.operand(p.bits), .word = at.word, .slot = at.slot, .feeds_logic = false });
        };
        const Place = struct { word: u32, slot: u32 };
        const places = try arena.alloc(Place, a.nodes.len);
        for (a.nodes, places) |node, *place| {
            const c = &n.cells[node.cell];
            const w = c.param("WIDTH");
            const bits = switch (node.role) {
                .logic => c.pin("Y"),
                .register => c.pin("Q"),
                .memory_read => c.pin("RD_DATA")[node.port * w ..][0..w],
                .memory_write => continue,
            };
            const at = b.allocate(bits);
            place.* = .{ .word = at.word, .slot = at.slot };
        }

        // 2. memories
        var memories: std.ArrayList(Memory) = .empty;
        const memory_of = try arena.alloc(u32, n.cells.len);
        for (n.cells, memory_of) |*c, *m| if (c.kind == .mem_v2) {
            for ([_][]const u8{ "RD_WIDE_CONTINUATION", "WR_WIDE_CONTINUATION" }) |name|
                if (!isZero(try b.bitsOf(c, name, 1024))) return b.fail(c, "ports of different widths are not supported");
            if (c.param("ABITS") > 64) return b.fail(c, "address wider than 64 bits");
            const words = wordsFor(c.param("WIDTH"));
            m.* = @intCast(memories.items.len);
            try memories.append(arena, .{
                .name = c.name,
                .writable = c.param("WR_PORTS") != 0,
                .base = b.word_count,
                .words = words,
                .width = c.param("WIDTH"),
                .size = c.param("SIZE"),
                .offset = c.param("OFFSET"),
                .readers = &.{},
            });
            b.word_count += words * c.param("SIZE");
        };

        // 3. logic
        const steps = try arena.alloc(Step, a.order.len);
        const slot_of_step = try arena.alloc(u32, a.order.len);
        const users = try arena.alloc(std.ArrayList(u32), b.slot_count);
        @memset(users, .empty);
        for (steps, slot_of_step, a.order, 0..) |*s, *slot, node_index, i| {
            const node = a.nodes[node_index];
            const c = &n.cells[node.cell];
            slot.* = places[node_index].slot;
            const step: u32 = @intCast(i);
            if (node.role == .memory_read) {
                const w = c.param("ABITS");
                const address = c.pin("RD_ADDR")[node.port * w ..][0..w];
                const m = &memories.items[memory_of[node.cell]];
                s.* = .{
                    .kind = c.kind,
                    .signed = false,
                    .narrow = true,
                    .y = places[node_index].word,
                    .y_width = m.width,
                    .a = try b.operand(address),
                    .b = try b.operand(&.{}),
                    .s = try b.operand(&.{}),
                    .choices = &.{},
                    .memory = memory_of[node.cell],
                };
                try b.addUser(users, address, step);
                var readers: std.ArrayList(u32) = .fromOwnedSlice(m.readers);
                try readers.append(arena, step);
                m.readers = readers.items;
                continue;
            }
            s.* = try b.logicStep(c, places[node_index].word);
            for (c.pins) |p| if (!p.output) try b.addUser(users, p.bits, step);
        }

        // 4. clocks, registers, write ports
        var clocks: std.AutoArrayHashMapUnmanaged(Bit, ClockLists) = .empty;
        var registers: std.ArrayList(Register) = .empty;
        var async_registers: std.ArrayList(u32) = .empty;
        var writes: std.ArrayList(WritePort) = .empty;
        const values = try arena.alloc(u64, b.word_count + a.nodes.len);
        @memset(values, 0);
        for (a.nodes, places) |node, place| {
            const c = &n.cells[node.cell];
            if (node.role == .register) {
                const index: u32 = @intCast(registers.items.len);
                try registers.append(arena, try b.register(c, place.word, place.slot));
                if (registers.items[index].async_reset != null) try async_registers.append(arena, index);
                const list = (try clocks.getOrPutValue(arena, c.pin("CLK")[0], .{})).value_ptr;
                try (if (c.param("CLK_POLARITY") != 0) &list.rising_registers else &list.falling_registers).append(arena, index);
                for (c.pin("Q"), 0..) |bit, i| if (n.initial[@intFromEnum(bit)] == .one) {
                    values[place.word + i / 64] |= @as(u64, 1) << @intCast(i % 64);
                };
            } else if (node.role == .memory_write) {
                const ports = c.param("WR_PORTS");
                const clocked = try b.bitsOf(c, "WR_CLK_ENABLE", ports);
                const rising = try b.bitsOf(c, "WR_CLK_POLARITY", ports);
                const w = c.param("WIDTH");
                const abits = c.param("ABITS");
                for (0..ports) |port| {
                    const bit = @as(u64, 1) << @intCast(port % 64);
                    if (clocked[port / 64] & bit == 0) return b.fail(c, "write port without a clock");
                    const index: u32 = @intCast(writes.items.len);
                    try writes.append(arena, .{
                        .memory = memory_of[node.cell],
                        .address = try b.operand(c.pin("WR_ADDR")[port * abits ..][0..abits]),
                        .data = try b.operand(c.pin("WR_DATA")[port * w ..][0..w]),
                        .enable = try b.operand(c.pin("WR_EN")[port * w ..][0..w]),
                        .pending = b.pending_count,
                    });
                    b.pending_count += 1 + 2 * wordsFor(w);
                    const list = (try clocks.getOrPutValue(arena, c.pin("WR_CLK")[port], .{})).value_ptr;
                    try (if (rising[port / 64] & bit != 0) &list.rising_writes else &list.falling_writes).append(arena, index);
                }
            }
        }
        for (n.cells, memory_of) |*c, index| if (c.kind == .mem_v2) {
            const m = memories.items[index];
            const contents = try b.bitsOf(c, "INIT", m.size * m.width);
            for (0..m.size) |row| for (0..m.width) |i| {
                const from = row * m.width + i;
                if (contents[from / 64] >> @intCast(from % 64) & 1 != 0)
                    values[m.base + row * m.words + i / 64] |= @as(u64, 1) << @intCast(i % 64);
            };
        };
        const clock_list = try arena.alloc(Clock, clocks.count());
        for (clock_list, clocks.keys(), clocks.values(), b.word_count..) |*c, bit, *l, previous| c.* = .{
            .from = try b.operand(&.{bit}),
            .previous = @intCast(previous),
            .rising = .{ .registers = l.rising_registers.items, .writes = l.rising_writes.items },
            .falling = .{ .registers = l.falling_registers.items, .writes = l.falling_writes.items },
        };

        // 5. ports
        var outputs: std.ArrayList(Pin) = .empty;
        for (n.ports) |p| if (!p.input)
            try outputs.append(arena, .{ .name = p.name, .value = try b.operand(p.bits), .word = 0, .slot = 0, .feeds_logic = false });
        for (inputs.items) |*p| p.feeds_logic = users[p.slot].items.len != 0;

        const user_lists = try arena.alloc([]const u32, users.len);
        for (user_lists, users) |*to, from| to.* = from.items;
        const scratch_words = wordsFor(b.widest) + 1;
        return .{
            .mode = .everything,
            .values = values[0 .. b.word_count + clock_list.len],
            .inputs = inputs.items,
            .outputs = outputs.items,
            .steps = steps,
            .memories = memories.items,
            .registers = registers.items,
            .writes = writes.items,
            .clocks = clock_list,
            .async_registers = async_registers.items,
            .users = user_lists,
            .slot_of_step = slot_of_step,
            .place = b.place,
            .active = try arena.alloc(u64, wordsFor(steps.len)),
            .pending = try arena.alloc(u64, b.pending_count),
            // a register can be due twice: on two clocks, or clock and reset
            .due_registers = try arena.alloc(u32, 2 * registers.items.len),
            .due_writes = try arena.alloc(u32, writes.items.len),
            .scratch = .{
                try arena.alloc(u64, scratch_words),
                try arena.alloc(u64, scratch_words),
                try arena.alloc(u64, scratch_words),
            },
        };
    }

    const ClockLists = struct {
        rising_registers: std.ArrayList(u32) = .empty,
        falling_registers: std.ArrayList(u32) = .empty,
        rising_writes: std.ArrayList(u32) = .empty,
        falling_writes: std.ArrayList(u32) = .empty,
    };

    fn addUser(b: *Builder, users: []std.ArrayList(u32), bits: []const Bit, step: u32) !void {
        for (bits) |bit| if (!bit.isConst()) {
            const list = &users[b.slot_of[@intFromEnum(bit)]];
            if (list.items.len == 0 or list.items[list.items.len - 1] != step) try list.append(b.arena, step);
        };
    }

    fn logicStep(b: *Builder, c: *const Cell, y: u32) !Step {
        const a_bits = c.pin("A");
        const b_bits = c.pin("B");
        const y_width: u32 = @intCast(c.pin("Y").len);
        if (y_width == 0) return b.fail(c, "output without bits");
        var choices: []Operand = &.{};
        if (c.kind == .mux or c.kind == .pmux) {
            choices = try b.arena.alloc(Operand, c.pin("S").len);
            for (choices, 0..) |*choice, i| choice.* = try b.operand(b_bits[i * y_width ..][0..y_width]);
        }
        switch (c.kind) {
            .div, .mod, .divfloor, .modfloor => if (@max(a_bits.len, b_bits.len) > 64)
                return b.fail(c, "division of more than 64 bits is not supported"),
            else => {},
        }
        const one_input = b_bits.len == 0;
        const signed = c.param("A_SIGNED") != 0 and (one_input or c.param("B_SIGNED") != 0 or isShift(c.kind));
        return .{
            .kind = c.kind,
            .signed = signed,
            .signed_amount = c.param("B_SIGNED") != 0,
            .narrow = @max(a_bits.len, b_bits.len, y_width) <= 64 and a_bits.len != 0 and
                c.kind != .shift and c.kind != .shiftx,
            .y = y,
            .y_width = y_width,
            .a = try b.operand(a_bits),
            .b = try b.operand(if (choices.len != 0) &.{} else b_bits),
            .s = try b.operand(c.pin("S")),
            .choices = choices,
        };
    }

    fn isShift(kind: nl.Kind) bool {
        return switch (kind) {
            .shl, .shr, .sshl, .sshr, .shift, .shiftx => true,
            else => false,
        };
    }

    fn register(b: *Builder, c: *const Cell, q: u32, slot: u32) !Register {
        const width = c.param("WIDTH");
        const pending = b.pending_count;
        b.pending_count += wordsFor(width);
        const has_enable = switch (c.kind) {
            .dffe, .adffe, .sdffe, .sdffce, .aldffe => true,
            .dff, .adff, .sdff, .aldff => false,
            else => return b.fail(c, "this kind of register is not supported"),
        };
        const sync = c.kind == .sdff or c.kind == .sdffe or c.kind == .sdffce;
        const asynchronous = c.kind == .adff or c.kind == .adffe;
        const loads = c.kind == .aldff or c.kind == .aldffe;
        return .{
            .d = try b.operand(c.pin("D")),
            .q = q,
            .slot = slot,
            .enable = if (has_enable) try b.level(c, "EN", "EN_POLARITY") else null,
            .sync_reset = if (sync) try b.level(c, "SRST", "SRST_POLARITY") else null,
            .enable_first = c.kind == .sdffce,
            .async_reset = if (asynchronous) try b.level(c, "ARST", "ARST_POLARITY") else if (loads) try b.level(c, "ALOAD", "ALOAD_POLARITY") else null,
            .load = if (loads) try b.operand(c.pin("AD")) else null,
            .reset_value = try b.bitsOf(c, if (asynchronous) "ARST_VALUE" else "SRST_VALUE", width),
            .pending = pending,
            .fleeting = c.fleeting,
        };
    }
};
