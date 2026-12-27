// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! What every kind of cell calculates, on whole numbers of any width.
//!
//! tishtrya does not call this file itself: compile.zig puts a copy next to
//! the code it generates, which calls these functions.
const max = @import("std").math.maxInt;

pub fn U(comptime width: u16) type {
    return @Int(.unsigned, width);
}
fn I(comptime width: u16) type {
    return @Int(.signed, width);
}

pub const Kind = enum {
    not,
    pos,
    neg,
    @"and",
    @"or",
    xor,
    xnor,
    add,
    sub,
    mul,
    div,
    mod,
    divfloor,
    modfloor,
    reduce_and,
    reduce_or,
    reduce_bool,
    reduce_xor,
    reduce_xnor,
    logic_not,
    logic_and,
    logic_or,
    eq,
    eqx,
    ne,
    nex,
    lt,
    le,
    gt,
    ge,
    shl,
    sshl,
    shr,
    sshr,
    shift,
    shiftx,
};

/// Reads a value from the value array, lowest word first.
pub fn load(comptime width: u16, v: [*]const u64, word: usize) U(width) {
    if (width <= 64) return @truncate(v[word]);
    var y: U(width) = 0;
    inline for (0..(width + 63) / 64) |i| y |= @as(U(width), @as(U(@min(64, width - i * 64)), @truncate(v[word + i]))) << (i * 64);
    return y;
}

/// Writes a value.  Returns whether it was different before.
pub fn store(comptime width: u16, v: [*]u64, word: usize, y: U(width)) bool {
    var changed = false;
    inline for (0..(width + 63) / 64) |i| {
        const new: u64 = @as(U(@min(64, width - i * 64)), @truncate(y >> (i * 64)));
        changed = (v[word + i] != new) or changed;
        v[word + i] = new;
    }
    return changed;
}

/// Address `offset` is the first one.  Any other address outside gives 0.
pub fn memory(comptime width: u16, v: [*]const u64, base: usize, size: u64, offset: u64, address: u64) U(width) {
    const i = address -% offset;
    return if (i < size) load(width, v, base + i * ((width + 63) / 64)) else 0;
}

/// Writes the bits of `data` that have a 1 in `enable`.  Returns whether the
/// memory changed.
pub fn write(comptime width: u16, v: [*]u64, base: usize, size: u64, offset: u64, address: u64, data: U(width), enable: U(width)) bool {
    const i = address -% offset;
    if (i >= size) return false;
    const word = base + i * ((width + 63) / 64);
    return store(width, v, word, (load(width, v, word) & ~enable) | (data & enable));
}

/// `length` bits of x, starting at `from`, moved to bit `to` of a wider number.
pub fn part(comptime width: u16, comptime to: u16, comptime length: u16, x: anytype, comptime from: u16) U(width) {
    return @as(U(width), @as(U(length), @truncate(x >> from))) << to;
}

/// A number from its words, lowest first.
pub fn join(comptime width: u16, words: [(width + 63) / 64]u64) U(width) {
    var y: U(width) = 0;
    inline for (words, 0..) |word, i| y |= @as(U(width), @as(U(@min(64, width - i * 64)), @truncate(word))) << (i * 64);
    return y;
}

pub fn bit(x: anytype, comptime i: u16) bool {
    return @as(u1, @truncate(x >> i)) != 0;
}

/// Cuts or extends a number to another width.
fn ext(comptime width: u16, comptime signed: bool, x: anytype) U(width) {
    const own = @bitSizeOf(@TypeOf(x));
    if (width <= own) return @truncate(x);
    if (!signed) return x;
    return @bitCast(@as(I(width), @as(I(own), @bitCast(x))));
}

pub fn run(comptime kind: Kind, comptime Y: u16, comptime signed: bool, comptime signed_amount: bool, a: anytype, b: anytype) U(Y) {
    const A = @bitSizeOf(@TypeOf(a));
    const B = @bitSizeOf(@TypeOf(b));
    const ay = ext(Y, signed, a);
    const by = ext(Y, signed, b);
    return switch (kind) {
        .not => ~ay,
        .pos => ay,
        .neg => 0 -% ay,
        .@"and" => ay & by,
        .@"or" => ay | by,
        .xor => ay ^ by,
        .xnor => ~(ay ^ by),
        .add => ay +% by,
        .sub => ay -% by,
        .mul => ay *% by,
        .div, .mod, .divfloor, .modfloor => divide(kind, Y, signed, a, b),
        .reduce_and => @intFromBool(a == max(U(A))),
        .reduce_or, .reduce_bool => @intFromBool(a != 0),
        .reduce_xor => @as(u1, @truncate(@popCount(a))),
        .reduce_xnor => ~@as(u1, @truncate(@popCount(a))),
        .logic_not => @intFromBool(a == 0),
        .logic_and => @intFromBool(a != 0 and b != 0),
        .logic_or => @intFromBool(a != 0 or b != 0),
        .eq, .eqx, .ne, .nex, .lt, .le, .gt, .ge => @intFromBool(compare(kind, signed, ext(@max(A, B), signed, a), ext(@max(A, B), signed, b))),
        .shl, .sshl => @truncate(left(ext(@max(A, Y), signed, a), b)),
        .shr => @truncate(right(ext(@max(A, Y), signed, a), b)),
        .sshr => blk: {
            const W = @max(A, Y);
            const x = ext(W, signed, a);
            if (!signed) break :blk @truncate(right(x, b));
            const distance = @min(ext(@max(B, 32), false, b), W - 1);
            break :blk @truncate(@as(U(W), @bitCast(@as(I(W), @bitCast(x)) >> @intCast(distance))));
        },
        .shift, .shiftx => blk: {
            const x = ext(@max(A, Y), signed and kind == .shift, a);
            if (signed_amount and bit(b, B - 1)) break :blk @truncate(left(x, 0 -% b));
            break :blk @truncate(right(x, b));
        },
    };
}

fn left(x: anytype, amount: anytype) @TypeOf(x) {
    const distance = ext(@max(@bitSizeOf(@TypeOf(amount)), 32), false, amount);
    return if (distance >= @bitSizeOf(@TypeOf(x))) 0 else x << @intCast(distance);
}

fn right(x: anytype, amount: anytype) @TypeOf(x) {
    const distance = ext(@max(@bitSizeOf(@TypeOf(amount)), 32), false, amount);
    return if (distance >= @bitSizeOf(@TypeOf(x))) 0 else x >> @intCast(distance);
}

fn compare(comptime kind: Kind, comptime signed: bool, a: anytype, b: @TypeOf(a)) bool {
    const T = if (signed) I(@bitSizeOf(@TypeOf(a))) else @TypeOf(a);
    const p: T = @bitCast(a);
    const q: T = @bitCast(b);
    return switch (kind) {
        .eq, .eqx => p == q,
        .ne, .nex => p != q,
        .lt => p < q,
        .le => p <= q,
        .gt => p > q,
        .ge => p >= q,
        else => comptime unreachable,
    };
}

/// Division by zero gives 0.  a and b have at most 64 bits.
fn divide(comptime kind: Kind, comptime Y: u16, comptime signed: bool, a: anytype, b: anytype) U(Y) {
    if (b == 0) return 0;
    if (!signed) {
        const p: u64 = a;
        const q: u64 = b;
        return ext(Y, false, if (kind == .div or kind == .divfloor) p / q else p % q);
    }
    // One bit more than needed: the lowest number divided by -1 is positive.
    const W = if (@max(@bitSizeOf(@TypeOf(a)), @bitSizeOf(@TypeOf(b))) < 64) 64 else 128;
    const p: I(W) = @bitCast(ext(W, true, a));
    const q: I(W) = @bitCast(ext(W, true, b));
    const y: I(W) = switch (kind) {
        .div => @divTrunc(p, q),
        .mod => @rem(p, q),
        .divfloor => @divFloor(p, q),
        .modfloor => p - @divFloor(p, q) * q,
        else => comptime unreachable,
    };
    return ext(Y, true, @as(U(W), @bitCast(y)));
}
