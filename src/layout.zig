// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Where a piece of time keeps its values in the memory of a GPU.  The same for both
//! languages of the GPU code: cuda.zig and shader.zig.
//!
//! A value gets its place when the code first mentions it, so that values that are used
//! together lie together, and it takes only as many bytes as it needs.  32 pieces that run
//! side by side share a block, in which the same value of all 32 is together.
const std = @import("std");
const Allocator = std.mem.Allocator;
const board = @import("board.zig");
const engine = @import("engine.zig");
const Engine = engine.Engine;

const none = std.math.maxInt(u32);

/// Where a piece keeps a word of the engine's value array.  The same as in pieces.cu.
pub const Place = extern struct { at: u32, size: u32 };

pub const Design = struct {
    /// CUDA as text, or the words of a SPIR-V module
    code: []const u8,
    /// The state: words of the registers and memories, then of clocks and inputs.
    words: []const u32,
    places: []const Place,
    /// How many of them are registers and memories.
    compared: u32,
    /// Bytes for each piece.
    value_bytes: u32,
    pending_bytes: u32,
    /// 32-bit words for the outputs in one clock.
    text_words: u32,
};

pub const Wanted = struct {
    /// The inputs that are clocks.
    clocks: []const u32,
    /// The outputs for a trace.
    outputs: []const u32,
    screen: ?*const board.Screen,
};

/// Bytes of a value.  bytes() in operations.cu
pub fn sizeOf(width: u32) u32 {
    return if (width <= 8) 1 else if (width <= 16) 2 else if (width <= 32) 4 else 8 * engine.wordsFor(width);
}

/// Bytes of the i-th 64-bit word of a value
pub fn lastSize(width: u32, i: usize) u32 {
    return sizeOf(@intCast(@min(64, width - 64 * i)));
}

pub const Space = struct {
    places: []u32,
    used: u32 = 0,

    pub fn init(arena: Allocator, words: usize) !Space {
        const s: Space = .{ .places = try arena.alloc(u32, words) };
        @memset(s.places, none);
        return s;
    }

    pub fn at(s: *Space, first: u32, width: u32) u32 {
        const place = &s.places[first];
        if (place.* == none) {
            const size = sizeOf(@max(1, width));
            place.* = std.mem.alignForward(u32, s.used, @min(4, size));
            s.used = place.* + size;
        }
        return place.*;
    }
};

/// Puts the memories behind everything else, and lists the state.  Call it when the code
/// of the design is written.  `bases` gets the place of each memory.
pub fn finish(arena: Allocator, e: *const Engine, values: *Space, pending: *const Space, bases: []u32, text_words: u32) !Design {
    var words: std.ArrayList(u32) = .empty;
    var places: std.ArrayList(Place) = .empty;
    for (e.registers) |*r| if (!r.fleeting) try keep(arena, r, values, &words, &places);
    for (e.memories, bases) |*m, *to| {
        const each = sizeOf(m.width);
        const base = std.mem.alignForward(u32, values.used, @min(4, each));
        values.used = base + each * m.size;
        to.* = base;
        for (0..m.size) |address| for (0..m.words) |i| {
            try words.append(arena, m.base + @as(u32, @intCast(address * m.words + i)));
            try places.append(arena, .{ .at = base + @as(u32, @intCast(each * address + 8 * i)), .size = lastSize(m.width, i) });
        };
    }
    const compared: u32 = @intCast(words.items.len);
    for (e.registers) |*r| if (r.fleeting) try keep(arena, r, values, &words, &places);
    for (e.clocks) |*k| {
        try words.append(arena, k.previous);
        try places.append(arena, .{ .at = values.at(k.previous, 1), .size = 1 });
    }
    for (e.inputs) |*p| for (0..engine.wordsFor(p.value.width)) |i| {
        try words.append(arena, p.word + @as(u32, @intCast(i)));
        try places.append(arena, .{ .at = values.at(p.word, p.value.width) + @as(u32, @intCast(8 * i)), .size = lastSize(p.value.width, i) });
    };
    for (e.frozen) |f| for (0..engine.wordsFor(f.width)) |i| {
        try words.append(arena, f.q + @as(u32, @intCast(i)));
        try places.append(arena, .{ .at = values.at(f.q, f.width) + @as(u32, @intCast(8 * i)), .size = lastSize(f.width, i) });
    };
    return .{
        .code = "",
        .words = words.items,
        .places = places.items,
        .compared = compared,
        .value_bytes = std.mem.alignForward(u32, values.used, 8),
        .pending_bytes = std.mem.alignForward(u32, @max(pending.used, 8), 8),
        .text_words = text_words,
    };
}

/// The words of a register belong to the state of a piece.
fn keep(arena: Allocator, r: *const engine.Register, values: *Space, words: *std.ArrayList(u32), places: *std.ArrayList(Place)) !void {
    const at = values.at(r.q, r.d.width);
    for (0..engine.wordsFor(r.d.width)) |i| {
        try words.append(arena, r.q + @as(u32, @intCast(i)));
        try places.append(arena, .{ .at = at + @as(u32, @intCast(8 * i)), .size = lastSize(r.d.width, i) });
    }
}
