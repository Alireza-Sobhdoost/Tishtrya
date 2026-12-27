// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Runs any design in designs/ under Verilator with the same stimulus and
//! output hash as tb.vhd.
//!   usage: sim CLOCKS [TRACE_FILE]
//!
//! Verilator generates a C++ class, which Zig cannot call directly;
//! verilator_glue.cpp wraps it in two C functions.
const std = @import("std");

extern fn dut_new() ?*anyopaque;
/// Sets the inputs, returns q as it is before the rising edge, then clocks once.
extern fn dut_clock(dut: *anyopaque, rst: u8, stim: u32) u32;

const c = @cImport({
    @cInclude("stdio.h");
    @cInclude("stdlib.h");
});

export fn main(argc: c_int, argv: [*][*:0]u8) c_int {
    if (argc < 2) {
        std.debug.print("usage: {s} CLOCKS [TRACE_FILE]\n", .{argv[0]});
        return 2;
    }
    const clocks = std.fmt.parseInt(u64, std.mem.span(argv[1]), 10) catch {
        std.debug.print("not a number: {s}\n", .{argv[1]});
        return 2;
    };
    const trace: ?*c.FILE = if (argc > 2) c.fopen(argv[2], "w") orelse {
        c.perror(argv[2]);
        return 1;
    } else null;
    const dut = dut_new() orelse return 1;

    var s: u32 = 1;
    var hash: u32 = 0;
    var i: u64 = 0;
    while (i < clocks) : (i += 1) {
        const q = dut_clock(dut, @intFromBool(i < 4), s);
        if (i >= 4) {
            hash = std.math.rotl(u32, hash, 5) ^ q;
            if (trace) |f| _ = c.fprintf(f, "%08X\n", q);
        }
        // xorshift32
        s ^= s << 13;
        s ^= s >> 17;
        s ^= s << 5;
    }
    if (trace) |f| _ = c.fclose(f);
    _ = c.printf("hash %08X\n", hash);
    return 0;
}
