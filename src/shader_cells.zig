// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! What every kind of cell calculates, in SPIR-V: the same as operations.zig and
//! gpu/operations.cu.
//!
//! A number is a list of 32-bit words, lowest first, one id for each.  The bits above its
//! width are always 0.  No GPU needs 64-bit arithmetic for that.  The width is known while
//! the code is written, so all loops over words happen here, not on the GPU.
const std = @import("std");
const nl = @import("netlist.zig");
const spirv = @import("spirv.zig");
const Module = spirv.Module;
const Id = spirv.Id;

pub const Number = []const Id;

/// 32-bit words for so many bits
pub fn words(width: u32) u32 {
    return @max(1, (width + 31) / 32);
}

pub const Cells = struct {
    m: *Module,
    /// The function that divides 64-bit numbers, and its input and output, if used.
    divider: Id = 0,
    divide_in: [4]Id = undefined,
    divide_out: [4]Id = undefined,

    fn list(c: *Cells, n: u32) ![]Id {
        const x = try c.m.arena.alloc(Id, n);
        @memset(x, try c.m.number(0));
        return x;
    }

    pub fn constant(c: *Cells, value: []const u64, width: u32) !Number {
        const y = try c.list(words(width));
        for (y, 0..) |*to, i| if (i / 2 < value.len) {
            to.* = try c.m.number(@truncate(value[i / 2] >> @intCast(i % 2 * 32)));
        };
        return y;
    }

    /// 32 bits of x from bit `from`.  Only the lowest `needed` have to be right.
    pub fn bits(c: *Cells, x: Number, from: u32, needed: u32) !Id {
        const i = from / 32;
        const s = from % 32;
        if (i >= x.len) return c.m.number(0);
        const a = try c.m.with(.ShiftRightLogical, x[i], s);
        if (s == 0 or needed <= 32 - s or i + 1 >= x.len) return a;
        return c.m.u(.BitwiseOr, a, try c.m.with(.ShiftLeftLogical, x[i + 1], 32 - s));
    }
    pub fn bit(c: *Cells, x: Number, i: u32) !Id {
        return c.m.isSet(try c.m.with(.BitwiseAnd, try c.bits(x, i, 1), 1));
    }

    /// Clears the bits above the width.
    fn trim(c: *Cells, x: []Id, width: u32) !Number {
        const n = words(width);
        if (width % 32 != 0 and x.len >= n) x[n - 1] = try c.m.with(.BitwiseAnd, x[n - 1], mask(width % 32));
        return x[0..n];
    }
    fn mask(width: u32) u32 {
        return if (width >= 32) 0xffff_ffff else (@as(u32, 1) << @intCast(width)) - 1;
    }

    /// The same number with `n` words.
    pub fn extend(c: *Cells, x: Number, width: u32, signed: bool, n: u32) ![]Id {
        const y = try c.list(n);
        @memcpy(y[0..@min(n, x.len)], x[0..@min(n, x.len)]);
        if (!signed or width == 0) return y;
        const top = words(width) - 1;
        const high = if (width % 32 == 0) x[top] else try c.m.get(.BitFieldSExtract, c.m.u32, &.{ x[top], try c.m.number(0), try c.m.number(width % 32) });
        if (top < n) y[top] = high;
        if (top + 1 < n) {
            const fill = try c.m.with(.ShiftRightArithmetic, high, 31);
            for (y[top + 1 ..]) |*to| to.* = fill;
        }
        return y;
    }

    pub fn isZero(c: *Cells, x: Number) !Id {
        return c.m.opposite(try c.notZero(x));
    }
    pub fn notZero(c: *Cells, x: Number) !Id {
        var all = x[0];
        for (x[1..]) |w| all = try c.m.u(.BitwiseOr, all, w);
        return c.m.isSet(all);
    }
    pub fn choose(c: *Cells, condition: Id, yes: Number, no: Number) !Number {
        const y = try c.list(@intCast(yes.len));
        for (y, yes, no) |*to, a, b| to.* = try c.m.choose(condition, a, b);
        return y;
    }

    pub fn add(c: *Cells, a: Number, b: Number) ![]Id {
        const m = c.m;
        const y = try c.list(@intCast(a.len));
        var carry = try m.number(0);
        for (y, a, b, 0..) |*to, p, q, i| {
            if (i + 1 == a.len) {
                to.* = try m.u(.IAdd, try m.u(.IAdd, p, q), carry);
                break;
            }
            const x = try m.wide(.IAddCarry, p, q);
            if (i == 0) {
                to.* = x[0];
                carry = x[1];
                continue;
            }
            const z = try m.wide(.IAddCarry, x[0], carry);
            to.* = z[0];
            carry = try m.u(.BitwiseOr, x[1], z[1]);
        }
        return y;
    }
    pub fn subtract(c: *Cells, a: Number, b: Number) ![]Id {
        const m = c.m;
        const y = try c.list(@intCast(a.len));
        var borrow = try m.number(0);
        for (y, a, b, 0..) |*to, p, q, i| {
            if (i + 1 == a.len) {
                to.* = try m.u(.ISub, try m.u(.ISub, p, q), borrow);
                break;
            }
            const x = try m.wide(.ISubBorrow, p, q);
            if (i == 0) {
                to.* = x[0];
                borrow = x[1];
                continue;
            }
            const z = try m.wide(.ISubBorrow, x[0], borrow);
            to.* = z[0];
            borrow = try m.u(.BitwiseOr, x[1], z[1]);
        }
        return y;
    }
    fn multiply(c: *Cells, a: Number, b: Number) ![]Id {
        const m = c.m;
        const n = a.len;
        const y = try c.list(@intCast(n));
        if (n == 1) {
            y[0] = try m.u(.IMul, a[0], b[0]);
            return y;
        }
        for (a, 0..) |p, i| {
            if (m.isNumber(p) == 0) continue;
            var carry = try m.number(0);
            for (b[0 .. n - i], i..) |q, k| {
                if (k + 1 == n) {
                    // Nothing goes on above it.
                    y[k] = try m.u(.IAdd, try m.u(.IAdd, y[k], try m.u(.IMul, p, q)), carry);
                    break;
                }
                const x = try m.wide(.UMulExtended, p, q);
                const s = try m.wide(.IAddCarry, x[0], y[k]);
                const t = try m.wide(.IAddCarry, s[0], carry);
                y[k] = t[0];
                carry = try m.u(.IAdd, try m.u(.IAdd, x[1], s[1]), t[1]);
            }
        }
        return y;
    }
    /// a < b
    pub fn less(c: *Cells, a: Number, b: Number, signed: bool) !Id {
        const m = c.m;
        var y = m.false;
        for (a, b, 0..) |p, q, i| {
            const here = try m.compare(if (signed and i + 1 == a.len) .SLessThan else .ULessThan, p, q);
            y = if (i == 0) here else try m.either(here, try m.both(try m.compare(.IEqual, p, q), y));
        }
        return y;
    }

    /// By a number of bits that is only known on the GPU.  What comes in is `fill`.
    fn shift(c: *Cells, x: Number, n: Id, left: bool, fill: Id) ![]Id {
        const m = c.m;
        const count: u32 = @intCast(x.len);
        const y = try c.list(count);
        if (m.isNumber(n)) |k| {
            const step = k / 32;
            const s = k % 32;
            for (y, 0..) |*to, i| {
                // The word itself, and the one from which bits come in
                const near = if (left) if (i >= step) x[i - step] else fill else if (i + step < count) x[i + step] else fill;
                const far = if (left) if (i >= step + 1) x[i - step - 1] else fill else if (i + step + 1 < count) x[i + step + 1] else fill;
                to.* = if (s == 0) near else try m.u(.BitwiseOr, try m.with(if (left) .ShiftLeftLogical else .ShiftRightLogical, near, s), try m.with(if (left) .ShiftRightLogical else .ShiftLeftLogical, far, 32 - s));
            }
            return y;
        }
        @memcpy(y, x);
        const step = try m.with(.ShiftRightLogical, n, 5);
        var size: u32 = 1;
        while (size < count) : (size *= 2) {
            const now = try m.isSet(try m.with(.BitwiseAnd, step, size));
            const old = try m.arena.dupe(Id, y);
            for (y, 0..) |*to, i| {
                const from = if (left) if (i >= size) old[i - size] else fill else if (i + size < count) old[i + size] else fill;
                to.* = try m.choose(now, from, old[i]);
            }
        }
        const s = try m.with(.BitwiseAnd, n, 31);
        const back = try m.u(.ISub, try m.number(31), s);
        const old = try m.arena.dupe(Id, y);
        const beyond = try m.opposite(try m.compare(.ULessThan, n, try m.number(size * 32)));
        for (y, 0..) |*to, i| {
            const far = if (left) if (i >= 1) old[i - 1] else fill else if (i + 1 < count) old[i + 1] else fill;
            // In two steps, because a shift by 32 is not allowed.
            const in = try m.u(if (left) .ShiftRightLogical else .ShiftLeftLogical, try m.with(if (left) .ShiftRightLogical else .ShiftLeftLogical, far, 1), back);
            const z = try m.u(.BitwiseOr, try m.u(if (left) .ShiftLeftLogical else .ShiftRightLogical, old[i], s), in);
            to.* = try m.choose(beyond, fill, z);
        }
        return y;
    }
    /// How far to shift; anything above 2^20 is as good as that.
    fn distance(c: *Cells, b: Number, width: u32) !Id {
        if (width <= 20) return b[0];
        const m = c.m;
        var high = try m.with(.ShiftRightLogical, b[0], 20);
        for (b[1..]) |w| high = try m.u(.BitwiseOr, high, w);
        if (m.isNumber(high) == 0) return b[0];
        return m.choose(try m.isSet(high), try m.number(1 << 20), b[0]);
    }

    /// Writes the function that divides two 64-bit numbers, bit by bit.  Before any other
    /// function begins.
    pub fn prepare(c: *Cells) !void {
        const m = c.m;
        for (&c.divide_in) |*x| x.* = try m.variable(.private, m.u32);
        for (&c.divide_out) |*x| x.* = try m.variable(.private, m.u32);
        c.divider = m.new();
        m.begin();
        const zero = try m.number(0);
        var in: [4]Id = undefined;
        for (&in, c.divide_in) |*to, from| to.* = try m.load(from);
        const q = c.divide_out[0..2];
        const rest = c.divide_out[2..4];
        for (c.divide_out) |x| try m.store(x, zero);
        const l = try m.each(zero, try m.number(64));
        const i = try m.u(.ISub, try m.number(63), try m.load(l.counter));
        const high = try m.isSet(try m.with(.BitwiseAnd, i, 32));
        const s = try m.with(.BitwiseAnd, i, 31);
        const next = try m.with(.BitwiseAnd, try m.u(.ShiftRightLogical, try m.choose(high, in[1], in[0]), s), 1);
        const r = [2]Id{ try m.load(rest[0]), try m.load(rest[1]) };
        const over = try m.isSet(try m.with(.ShiftRightLogical, r[1], 31));
        const twice = [2]Id{ try m.u(.BitwiseOr, try m.with(.ShiftLeftLogical, r[0], 1), next), try m.u(.BitwiseOr, try m.with(.ShiftLeftLogical, r[1], 1), try m.with(.ShiftRightLogical, r[0], 31)) };
        const fits = try m.either(over, try m.opposite(try c.less(&twice, in[2..4], false)));
        const smaller = try c.subtract(&twice, in[2..4]);
        for (rest, twice, smaller) |to, no, yes| try m.store(to, try m.choose(fits, yes, no));
        const one = try m.u(.ShiftLeftLogical, try m.toNumber(fits), s);
        try m.store(q[0], try m.u(.BitwiseOr, try m.load(q[0]), try m.choose(high, zero, one)));
        try m.store(q[1], try m.u(.BitwiseOr, try m.load(q[1]), try m.choose(high, one, zero)));
        try m.endLoop(l);
        try m.end(c.divider);
    }

    /// Division by zero gives 0.  a and b have at most 64 bits.
    fn divide(c: *Cells, kind: nl.Kind, y_width: u32, signed: bool, a: Number, a_width: u32, b: Number, b_width: u32) !Number {
        const m = c.m;
        const want_rest = kind == .mod or kind == .modfloor;
        const none = try c.isZero(b);
        const small = a.len == 1 and b.len == 1;
        const n: u32 = if (small) 1 else 2;
        var p = try c.extend(a, a_width, signed, n);
        var q = try c.extend(b, b_width, signed, n);
        var p_below = m.false;
        var q_below = m.false;
        if (signed) {
            const zero = try c.list(n);
            p_below = try c.bit(p, n * 32 - 1);
            q_below = try c.bit(q, n * 32 - 1);
            p = @constCast(try c.choose(p_below, try c.subtract(zero, p), p));
            q = @constCast(try c.choose(q_below, try c.subtract(zero, q), q));
        }
        var quotient: Number = undefined;
        var rest: Number = undefined;
        if (small) {
            const safe = try m.choose(none, try m.number(1), q[0]);
            quotient = try m.arena.dupe(Id, &.{try m.get(.UDiv, m.u32, &.{ p[0], safe })});
            rest = try m.arena.dupe(Id, &.{try m.get(.UMod, m.u32, &.{ p[0], safe })});
        } else {
            for (c.divide_in, [_]Id{ p[0], p[1], q[0], q[1] }) |to, x| try m.store(to, x);
            try m.call(c.divider);
            const out = try m.arena.alloc(Id, 4);
            for (out, c.divide_out) |*to, from| to.* = try m.load(from);
            quotient = out[0..2];
            rest = out[2..4];
        }
        // The sizes are right now.  One word more than they need has room for the sign.
        const wide = @max(words(y_width), n + 1);
        var y: []Id = try c.extend(if (want_rest) rest else quotient, 0, false, wide);
        if (signed) {
            const zero = try c.list(wide);
            const differ = try m.get(.INotEqual, m.bool, &.{ try m.toNumber(p_below), try m.toNumber(q_below) });
            const below = if (want_rest) p_below else differ;
            y = @constCast(try c.choose(below, try c.subtract(zero, y), y));
            if (kind == .divfloor or kind == .modfloor) {
                // Rounded down instead of towards 0
                const adjust = try m.both(differ, try c.notZero(rest));
                const by = try c.list(wide);
                if (kind == .divfloor) {
                    for (by) |*x| x.* = try m.number(0xffff_ffff);
                } else {
                    // b, with its sign
                    const size = try c.extend(q, 0, false, wide);
                    @memcpy(by, try c.choose(q_below, try c.subtract(zero, size), size));
                }
                y = @constCast(try c.choose(adjust, try c.add(y, by), y));
            }
        }
        return c.trim(@constCast(try c.choose(none, try c.list(wide), y)), y_width);
    }

    fn question(c: *Cells, answer: Id, y_width: u32) !Number {
        const y = try c.list(words(y_width));
        y[0] = try c.m.toNumber(answer);
        return y;
    }

    /// Calculates one cell.  mux, pmux and memories are in shader.zig.
    pub fn run(c: *Cells, kind: nl.Kind, y_width: u32, signed: bool, signed_amount: bool, a: Number, a_width: u32, b: Number, b_width: u32) !Number {
        const m = c.m;
        switch (kind) {
            .div, .mod, .divfloor, .modfloor => return c.divide(kind, y_width, signed, a, a_width, b, b_width),
            .reduce_and => {
                var all = m.true;
                for (a, 0..) |w, i| all = try m.both(all, try m.compare(.IEqual, w, try m.number(mask(@min(32, a_width - @as(u32, @intCast(i)) * 32)))));
                return c.question(all, y_width);
            },
            .reduce_xor, .reduce_xnor => {
                var all = a[0];
                for (a[1..]) |w| all = try m.u(.BitwiseXor, all, w);
                const odd = try m.with(.BitwiseAnd, try m.get(.BitCount, m.u32, &.{all}), 1);
                const y = try c.list(words(y_width));
                y[0] = if (kind == .reduce_xnor) try m.with(.BitwiseXor, odd, 1) else odd;
                return y;
            },
            .reduce_or, .reduce_bool => return c.question(try c.notZero(a), y_width),
            .logic_not => return c.question(try c.isZero(a), y_width),
            .logic_and => return c.question(try m.both(try c.notZero(a), try c.notZero(b)), y_width),
            .logic_or => return c.question(try m.either(try c.notZero(a), try c.notZero(b)), y_width),
            .shl, .sshl, .shr, .sshr, .shift, .shiftx => {
                const width = @max(a_width, y_width);
                const n = words(width);
                const sign = signed and kind != .shiftx;
                const zero = try m.number(0);
                const x = try c.trim(try c.extend(a, a_width, sign, n), width);
                const amount = try c.distance(b, b_width);
                if (kind == .shl or kind == .sshl) return c.trim(try c.shift(x, amount, true, zero), y_width);
                if (kind == .sshr and signed) {
                    const full = try c.extend(a, a_width, true, n);
                    return c.trim(try c.shift(full, amount, false, try m.with(.ShiftRightArithmetic, full[n - 1], 31)), y_width);
                }
                const right = try c.trim(try c.shift(x, amount, false, zero), y_width);
                if (!signed_amount or (kind != .shift and kind != .shiftx)) return right;
                // A negative amount shifts left.
                const minus = try c.trim(try c.subtract(try c.list(@intCast(b.len)), b), b_width);
                const left = try c.trim(try c.shift(x, try c.distance(minus, b_width), true, zero), y_width);
                return c.choose(try c.bit(b, b_width - 1), left, right);
            },
            else => {},
        }
        const compares = switch (kind) {
            .eq, .eqx, .ne, .nex, .lt, .le, .gt, .ge => true,
            else => false,
        };
        // Of a sum, the bits above y do not matter.
        const n = if (compares) words(@max(a_width, b_width)) else words(y_width);
        const p = try c.extend(a, a_width, signed, n);
        const q = try c.extend(b, b_width, signed, n);
        const y = try c.list(n);
        switch (kind) {
            .eq, .eqx, .ne, .nex => {
                if (n == 1) {
                    return c.question(try m.compare(if (kind == .eq or kind == .eqx) .IEqual else .INotEqual, p[0], q[0]), y_width);
                }
                for (y, p, q) |*to, u, v| to.* = try m.u(.BitwiseXor, u, v);
                return c.question(try if (kind == .eq or kind == .eqx) c.isZero(y) else c.notZero(y), y_width);
            },
            .lt => return c.question(try c.less(p, q, signed), y_width),
            .ge => return c.question(try m.opposite(try c.less(p, q, signed)), y_width),
            .gt => return c.question(try c.less(q, p, signed), y_width),
            .le => return c.question(try m.opposite(try c.less(q, p, signed)), y_width),
            .add => return c.trim(try c.add(p, q), y_width),
            .sub => return c.trim(try c.subtract(p, q), y_width),
            .neg => return c.trim(try c.subtract(y, p), y_width),
            .mul => return c.trim(try c.multiply(p, q), y_width),
            .pos => return c.trim(p, y_width),
            .not => for (y, p) |*to, u| {
                to.* = try m.with(.BitwiseXor, u, 0xffff_ffff);
            },
            .@"and" => for (y, p, q) |*to, u, v| {
                to.* = try m.u(.BitwiseAnd, u, v);
            },
            .@"or" => for (y, p, q) |*to, u, v| {
                to.* = try m.u(.BitwiseOr, u, v);
            },
            .xor => for (y, p, q) |*to, u, v| {
                to.* = try m.u(.BitwiseXor, u, v);
            },
            .xnor => for (y, p, q) |*to, u, v| {
                to.* = try m.with(.BitwiseXor, try m.u(.BitwiseXor, u, v), 0xffff_ffff);
            },
            else => unreachable,
        }
        return c.trim(y, y_width);
    }
};
