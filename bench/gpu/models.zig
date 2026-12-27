// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! designs/mac.vhd and designs/vga.vhd written by hand in Zig, for the CPU.
//! kernels.cu is the same in CUDA, for the GPU.
//! They are a stand-in for the engine: they show what the hardware can do, not
//! how netlists will be mapped.
const std = @import("std");

/// One design: q() is its output before the clock edge, clock() is the edge.
pub const Mac = struct {
    x: [8]i32 = @splat(0),
    acc: [8]i64 = @splat(0), // 48 bits used

    pub inline fn q(m: *const Mac) u32 {
        var v: u32 = 0;
        for (m.acc) |a| {
            const u: u64 = @bitCast(a);
            v ^= @as(u32, @truncate(u >> 16)) ^ @as(u32, @truncate(u));
        }
        return v;
    }

    pub inline fn clock(m: *Mac, rst: bool, stim: u32) void {
        if (rst) {
            m.* = .{};
            return;
        }
        const s: i32 = @bitCast(stim);
        const b: i64 = s >> 14;
        for (&m.acc, m.x) |*a, x| a.* +%= @as(i64, x) * b;
        // backwards, so that every stage still sees the old value
        var i: usize = 7;
        while (i > 0) : (i -= 1) m.x[i] = m.x[i - 1];
        m.x[0] = (s << 14) >> 14;
    }
};

pub const Vga = struct {
    pixel_en: bool = false,
    x: u32 = 0,
    y: u32 = 0,
    ball_x: u32 = 100,
    ball_y: u32 = 100,
    right: bool = true,
    down: bool = true,
    out: u32 = 0b0011,

    pub inline fn q(m: *const Vga) u32 {
        return m.out;
    }

    pub inline fn clock(m: *Vga, rst: bool, stim: u32) void {
        _ = stim;
        if (rst) {
            m.* = .{};
            return;
        }
        const old = m.*;
        m.pixel_en = !old.pixel_en;
        if (!old.pixel_en) return;

        if (old.x == 799) {
            m.x = 0;
            m.y = if (old.y == 524) 0 else old.y + 1;
        } else m.x = old.x + 1;

        if (old.x == 0 and old.y == 480) {
            m.ball_x = if (old.right) old.ball_x + 3 else old.ball_x - 3;
            if (old.right and old.ball_x > 590) m.right = false;
            if (!old.right and old.ball_x < 50) m.right = true;
            m.ball_y = if (old.down) old.ball_y + 2 else old.ball_y - 2;
            if (old.down and old.ball_y > 430) m.down = false;
            if (!old.down and old.ball_y < 50) m.down = true;
        }

        var out: u32 = 0;
        if (!(old.x >= 656 and old.x < 752)) out |= 1;
        if (!(old.y >= 490 and old.y < 492)) out |= 2;
        if (old.x < 640 and old.y < 480) {
            const dx = @as(i32, @intCast(old.x)) - @as(i32, @intCast(old.ball_x));
            const dy = @as(i32, @intCast(old.y)) - @as(i32, @intCast(old.ball_y));
            const rgb: u32 = if (dx * dx + dy * dy < 40 * 40)
                0xFC2
            else if ((old.x ^ old.y) & 32 != 0) 0x13B else 0x016;
            out |= 4 | rgb << 4;
        }
        m.out = out;
    }
};

/// Same stimulus and hash as tb.vhd.  tb.vhd is seed 1.
pub inline fn run(comptime Model: type, seed: u32, clocks: u32) u32 {
    var m: Model = .{};
    var s = seed;
    var hash: u32 = 0;
    var i: u32 = 0;
    while (i < clocks) : (i += 1) {
        if (i >= 4) hash = std.math.rotl(u32, hash, 5) ^ m.q();
        m.clock(i < 4, s);
        s ^= s << 13;
        s ^= s >> 17;
        s ^= s << 5;
    }
    return hash;
}
