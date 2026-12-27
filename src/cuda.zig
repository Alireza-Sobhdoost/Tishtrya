// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Writes a design as CUDA code, for running many pieces of time on a GPU.
//!
//! The steps, their order and the groups are those of compile.zig.  What differs is
//! the language, and where the values are, see layout.zig.
//!
//! The result is one file: gpu/operations.cu, then the design, then gpu/pieces.cu.
const std = @import("std");
const Allocator = std.mem.Allocator;
const board = @import("board.zig");
const layout = @import("layout.zig");
const compile = @import("compile.zig");
const cuts = @import("cuts.zig");
const engine = @import("engine.zig");
const Compiler = compile.Compiler;
const Engine = engine.Engine;
const Operand = engine.Operand;

const none = std.math.maxInt(u32);

const Design = layout.Design;
const Wanted = layout.Wanted;

/// `e` must not be compiled.  Everything lives in `arena`.
pub fn write(arena: Allocator, e: *const Engine, record: ?*const cuts.Record, group: u32, wanted: *const Wanted) !Design {
    var c: Compiler = try .prepare(arena, e, record, group);
    var out: std.Io.Writer.Allocating = .init(arena);
    var w: Writer = .{ .arena = arena, .c = &c, .e = e, .w = &out.writer, .active_words = engine.wordsFor(c.group_sizes.items.len) };
    w.values = try .init(arena, e.values.len);
    w.pending = try .init(arena, c.pending);
    try w.groups();
    try w.edges();
    try w.inputs(wanted.clocks);
    const text_words = try w.outputs(wanted);

    // Memories go after everything else.
    const bases = try arena.alloc(u32, e.memories.len);
    var design = try layout.finish(arena, e, &w.values, &w.pending, bases, text_words);
    var head: std.Io.Writer.Allocating = .init(arena);
    try head.writer.print("// Written by tishtrya.\n#define ACTIVE_WORDS {d}\n#define TEXT_WORDS {d}\n", .{ @max(1, w.active_words), @max(1, text_words) });
    for (bases, 0..) |base, number| try head.writer.print("#define MEMORY{d} {d}\n", .{ number, base });
    design.code = try std.mem.concat(arena, u8, &.{ head.written(), @embedFile("gpu/operations.cu"), out.written(), @embedFile("gpu/pieces.cu") });
    return design;
}

const Writer = struct {
    arena: Allocator,
    c: *Compiler,
    e: *const Engine,
    w: *std.Io.Writer,
    active_words: u32,
    values: layout.Space = undefined,
    pending: layout.Space = undefined,

    fn groups(w: *Writer) !void {
        const c = w.c;
        var at: usize = 0;
        for (c.group_sizes.items, 0..) |size, group| {
            if (size == 0) continue;
            const scope = c.newScope();
            try w.w.print("static __device__ __noinline__ Active g{d}(const Values v) {{\n    Active a = {{}};\n", .{group});
            for (c.order.items[at..][0..size]) |index| try w.step(index, @intCast(group), scope);
            try w.w.writeAll("    return a;\n}\n");
            at += size;
        }
        // Lazy groups: brings those in `m` up to date.
        const first_lazy = std.mem.alignForward(u32, c.eager_groups, 64);
        for (first_lazy / 64..w.active_words) |word| {
            try w.w.print("static __device__ __noinline__ Active demand{d}(const Values v, Active a, u64 m) {{\n", .{word});
            try w.runGroups(word, " & m");
            try w.w.writeAll("    return a;\n}\n");
        }
        // Lower groups first, so that the threads of a bundle meet again.
        try w.w.writeAll("D void calculate(const Values& v, Active& a) {\n");
        for (0..first_lazy / 64) |word| {
            try w.w.print("    if (a.w[{d}] & 0x{x}ull) {{\n", .{ word, w.present(word, 0, 64) });
            try w.runGroups(word, "");
            try w.w.writeAll("    }\n");
        }
        try w.w.writeAll("}\n");
    }

    fn present(w: *const Writer, word: usize, from: usize, to: usize) u64 {
        var mask: u64 = 0;
        for (from..to) |i| {
            const group = word * 64 + i;
            if (group < w.c.group_sizes.items.len and w.c.group_sizes.items[group] != 0) mask |= @as(u64, 1) << @intCast(i);
        }
        return mask;
    }

    fn runGroups(w: *Writer, word: usize, and_mask: []const u8) !void {
        for (0..8) |eight| {
            const some = w.present(word, eight * 8, eight * 8 + 8);
            if (some == 0) continue;
            try w.w.print("    if (a.w[{d}]{s} & 0x{x}ull) {{\n", .{ word, and_mask, some });
            for (eight * 8..eight * 8 + 8) |i| if (some >> @intCast(i) & 1 != 0) {
                const bit = @as(u64, 1) << @intCast(i);
                try w.w.print("        if (a.w[{d}]{s} & 0x{x}ull) {{ a.w[{d}] &= ~0x{x}ull; const Active n = g{d}(v);", .{ word, and_mask, bit, word, bit, word * 64 + i });
                for (0..w.active_words) |k| try w.w.print(" a.w[{d}] |= n.w[{d}];", .{ k, k });
                try w.w.writeAll(" }\n");
            };
            try w.w.writeAll("    }\n");
        }
    }

    /// Gives a name to every value that this operand needs and that has none yet.
    fn names(w: *Writer, o: *const Operand, scope: u32, outer: u32) !void {
        for (o.pieces) |*p| {
            const v = w.c.valueOf(p);
            if (v.named_in == scope or v.named_in == outer) continue;
            v.named_in = scope;
            try w.w.print("    const T<{d}> x{d} = load<{d}>(v, {d});\n", .{ v.width, v.first, v.width, w.values.at(v.first, v.width) });
        }
    }

    fn step(w: *Writer, index: u32, group: u32, scope: u32) !void {
        const s = &w.e.steps[index];
        var inputs_of: Compiler.Operands = .{ .step = s };
        while (inputs_of.next()) |o| try w.names(o, scope, scope);

        try w.w.print("    const T<{d}> x{d} = ", .{ s.y_width, s.y });
        if (s.memory != engine.no_memory) {
            const m = &w.e.memories[s.memory];
            try w.w.print("memory<{d}>(v, MEMORY{d}, {d}, {d}, ", .{ m.width, s.memory, m.size, m.offset });
            try w.low(&s.a);
            try w.w.writeAll(")");
        } else if (s.kind == .mux or s.kind == .pmux) {
            for (s.choices, 0..) |*choice, i| {
                try w.w.writeAll("bit(");
                try w.operand(&s.s);
                try w.w.print(", {d}) ? T<{d}>(", .{ i, s.y_width });
                try w.operand(choice);
                try w.w.writeAll(") : ");
            }
            try w.w.print("T<{d}>(", .{s.y_width});
            try w.operand(&s.a);
            try w.w.writeAll(")");
        } else if (s.kind == .reduce_and and s.a.width == 0) {
            try w.w.print("make<{d}>(1)", .{s.y_width});
        } else {
            try w.w.print("run<k_{s}, {d}, {}, {}, {d}, {d}>(", .{ @tagName(s.kind), s.y_width, s.signed, s.signed_amount, @max(1, s.a.width), @max(1, s.b.width) });
            try w.operand(&s.a);
            try w.w.writeAll(", ");
            try w.operand(&s.b);
            try w.w.writeAll(")");
        }
        try w.w.writeAll(";\n");

        const value = &w.c.values[s.y];
        value.named_in = scope;
        const users = w.c.group_users[w.e.slot_of_step[index]];
        var wakes = false;
        for (users) |g| wakes = wakes or g != group;
        if (!wakes and !value.kept) return;
        const at = w.values.at(s.y, s.y_width);
        if (!wakes) return w.w.print("    store<{d}>(v, {d}, x{d});\n", .{ s.y_width, at, s.y });
        try w.w.print("    if (store<{d}>(v, {d}, x{d})) {{", .{ s.y_width, at, s.y });
        try w.wake(users, group);
        try w.w.writeAll(" }\n");
    }

    fn wake(w: *Writer, list: []const u32, except: u32) !void {
        for (0..w.active_words) |word| {
            var mask: u64 = 0;
            for (list) |g| if (g != except and g / 64 == word) {
                mask |= @as(u64, 1) << @intCast(g % 64);
            };
            if (mask != 0) try w.w.print(" a.w[{d}] |= 0x{x}ull;", .{ word, mask });
        }
    }

    /// An operand without bits is written as one 0 bit.
    fn operand(w: *Writer, o: *const Operand) !void {
        const width = @max(1, o.width);
        if (width > 64 and o.pieces.len > 0) {
            const v = w.c.valueOf(&o.pieces[0]);
            if (!isWhole(w.c, o)) {
                try w.w.print("join<{d}>(", .{width});
                for (o.constant, 0..) |constant, word| {
                    if (word != 0) try w.w.writeAll(", ");
                    for (o.pieces) |*p| if (p.to_word == word) try w.piece(64, p.to_shift, p, @popCount(p.mask));
                    try w.w.print("{d}ull", .{constant});
                }
                return w.w.writeAll(")");
            }
            return w.w.print("x{d}", .{v.first});
        }
        if (width <= 64 and isWhole(w.c, o)) return w.w.print("x{d}", .{w.c.valueOf(&o.pieces[0]).first});
        try w.w.writeAll("(");
        var i: usize = 0;
        while (i < o.pieces.len) {
            // Pieces end at every 64 bits; join those that continue each other.
            const p = &o.pieces[i];
            var length: u32 = @popCount(p.mask);
            i += 1;
            while (i < o.pieces.len) : (i += 1) {
                const q = &o.pieces[i];
                if (w.c.valueOf(q) != w.c.valueOf(p) or q.word * 64 + q.shift != p.word * 64 + p.shift + length or
                    q.to_word * 64 + q.to_shift != p.to_word * 64 + p.to_shift + length) break;
                length += @popCount(q.mask);
            }
            try w.piece(width, p.to_word * 64 + p.to_shift, p, length);
        }
        try w.number(width, o.constant);
        try w.w.writeAll(")");
    }

    fn piece(w: *Writer, width: u32, to: u32, p: *const Operand.Piece, length: u32) !void {
        const v = w.c.valueOf(p);
        try w.w.print("part<{d},{d},{d},{d}>(x{d}) | ", .{ width, to, length, (p.word - v.first) * 64 + p.shift, v.first });
    }

    /// Whether the operand is exactly one value.
    fn isWhole(c: *Compiler, o: *const Operand) bool {
        if (o.pieces.len == 0) return false;
        const v = c.valueOf(&o.pieces[0]);
        if (v.width != o.width or o.pieces.len != engine.wordsFor(o.width)) return false;
        for (o.pieces, 0..) |*p, i|
            if (p.word != v.first + i or p.to_word != i or p.shift != 0 or p.to_shift != 0 or
                @popCount(p.mask) != @min(64, o.width - 64 * i)) return false;
        return true;
    }

    fn number(w: *Writer, width: u32, words: []const u64) !void {
        if (width <= 32) return w.w.print("{d}u", .{if (words.len == 0) 0 else words[0]});
        if (width <= 64) return w.w.print("{d}ull", .{words[0]});
        try w.w.print("join<{d}>(", .{width});
        for (words, 0..) |x, i| try w.w.print("{s}{d}ull", .{ if (i == 0) "" else ", ", x });
        try w.w.writeAll(")");
    }

    /// The lowest 64 bits, as a u64
    fn low(w: *Writer, o: *const Operand) !void {
        try w.w.print("low<{d}>(", .{@max(1, o.width)});
        try w.operand(o);
        try w.w.writeAll(")");
    }

    /// Whether the signal is at its active level, or, without `active`, not.
    fn level(w: *Writer, l: *const engine.Level, active: bool) !void {
        try w.w.writeAll(if (l.active_high == active) "nz(" else "!nz(");
        try w.operand(&l.from);
        try w.w.writeAll(")");
    }

    // Registers and memories: like writeEdges() in compile.zig

    const edge_names = [_][]const u8{ "rising", "falling" };

    fn edges(w: *Writer) !void {
        const e = w.e;
        const async_resets = try w.resets();
        for (e.clocks, 0..) |*k, i| for (edge_names, [_]*const engine.Clock.Users{ &k.rising, &k.falling }) |name, users| {
            if (users.registers.len != 0 or users.writes.len != 0) try w.banks(name, i, users == &k.rising);
        };
        try w.w.writeAll("D bool edges(const Values& v, const Values& pending, Active& a) {\n");
        const scope = w.c.newScope();
        for (e.clocks, 0..) |*k, i| {
            try w.names(&k.from, scope, scope);
            try w.w.print("    const u32 clock{d} = nz(", .{i});
            try w.operand(&k.from);
            const at = w.values.at(k.previous, 1);
            try w.w.print(");\n    const bool moved{d} = store<1>(v, {d}, clock{d});\n", .{ i, at, i });
        }
        for (async_resets, 0..) |r, i| {
            const l = &e.registers[r[0]].async_reset.?;
            try w.names(&l.from, scope, scope);
            try w.w.print("    const bool reset{d} = ", .{i});
            try w.level(l, true);
            try w.w.writeAll(";\n");
        }
        for (0..2) |half| {
            if (half == 1) {
                // Before anything changes.
                for (async_resets, 0..) |list, i| if (w.anyLoads(list)) try w.w.print("    if (reset{d}) read_reset{d}(v, pending);\n", .{ i, i });
                try w.w.writeAll("    bool changed = false;\n");
            }
            for (e.clocks, 0..) |*k, i| for (edge_names, [_]*const engine.Clock.Users{ &k.rising, &k.falling }) |name, users| {
                if (users.registers.len == 0 and users.writes.len == 0) continue;
                try w.w.print("    if (moved{d} && {s}clock{d}) ", .{ i, if (users == &k.rising) "" else "!", i });
                try if (half == 0) w.w.print("a = read_{s}{d}(v, pending, a);\n", .{ name, i }) else w.w.print("changed = write_{s}{d}(v, pending, a) || changed;\n", .{ name, i });
            };
        }
        for (0..async_resets.len) |i| try w.w.print("    if (reset{d}) changed = write_reset{d}(v, pending, a) || changed;\n", .{ i, i });
        try w.w.writeAll("    return changed;\n}\n");
    }

    fn banks(w: *Writer, name: []const u8, clock: usize, rising: bool) !void {
        const c = w.c;
        const all = try c.rows(clock, rising);
        for (all) |*row| if (row.gate) |g| {
            try w.w.print("static __device__ __noinline__ Active read_gate{d}(const Values v, const Values pending, Active a) {{\n", .{g.word});
            try w.demand(try c.conditionNeeds(row.banks));
            for (row.banks) |*bank| try w.read(bank);
            try w.w.print("    return a;\n}}\nD bool write_gate{d}(const Values& v, const Values& pending, Active& a) {{\n    bool changed = false;\n", .{g.word});
            for (row.banks) |*bank| try w.give(bank);
            try w.w.writeAll("    return changed;\n}\n");
        };

        try w.w.print("static __device__ __noinline__ Active read_{s}{d}(const Values v, const Values pending, Active a) {{\n", .{ name, clock });
        for (all) |*row| {
            const g = row.gate orelse {
                for (row.banks) |*bank| try w.read(bank);
                continue;
            };
            const scope = c.newScope();
            try w.w.writeAll("    {\n");
            for (g.parts) |*l| try w.names(&l.from, scope, scope);
            if (g.reset) |*l| try w.names(&l.from, scope, scope);
            try w.w.writeAll("    const bool open = (");
            for (g.parts, 0..) |*l, i| {
                if (i != 0) try w.w.writeAll(" && ");
                try w.level(l, true);
            }
            try w.w.writeAll(")");
            if (g.reset) |*l| {
                try w.w.writeAll(" || ");
                try w.level(l, true);
            }
            try w.w.print(";\n    store<1>(pending, {d}, open);\n    if (open) a = read_gate{d}(v, pending, a);\n    }}\n", .{ w.pending.at(g.word, 1), g.word });
        }
        try w.w.print("    return a;\n}}\n\nD bool write_{s}{d}(const Values& v, const Values& pending, Active& a) {{\n    bool changed = false;\n", .{ name, clock });
        for (all) |*row| if (row.gate) |g|
            try w.w.print("    if (load<1>(pending, {d})) changed = write_gate{d}(v, pending, a) || changed;\n", .{ w.pending.at(g.word, 1), g.word })
        else for (row.banks) |*bank| try w.give(bank);
        try w.w.writeAll("    return changed;\n}\n");
    }

    /// Code by which a bank takes its inputs, if it is due.
    fn read(w: *Writer, bank: *const Compiler.Bank) !void {
        const c = w.c;
        const e = w.e;
        const outer = c.newScope();
        const inner = c.newScope();
        try w.w.writeAll("    {\n");
        if (bank.write) |i| {
            const p = &e.writes[i];
            const width = p.data.width;
            const words = engine.wordsFor(width);
            try w.names(&p.enable, outer, outer);
            try w.w.print("    const T<{d}> enable = ", .{width});
            try w.operand(&p.enable);
            try w.w.print(";\n    store<{d}>(pending, {d}, enable);\n    if (nz(enable)) {{\n", .{ width, w.pending.at(p.pending + 1 + words, width) });
            try w.demand(try c.needs(bank));
            try w.names(&p.address, inner, outer);
            try w.names(&p.data, inner, outer);
            try w.w.print("    store<64>(pending, {d}, ", .{w.pending.at(p.pending, 64)});
            try w.low(&p.address);
            try w.w.print(");\n    store<{d}>(pending, {d}, ", .{ width, w.pending.at(p.pending + 1, width) });
            try w.operand(&p.data);
            try w.w.writeAll(");\n    }\n    }\n");
            return;
        }
        const first = &e.registers[bank.registers.items[0]];
        const sync = if (first.enable_first) null else first.sync_reset;
        for ([_]?engine.Level{ first.async_reset, first.enable, sync }) |x| if (x) |*l| try w.names(&l.from, outer, outer);
        try w.w.writeAll("    const bool due = ");
        if (first.async_reset) |*l| try w.level(l, false) else try w.w.writeAll("true");
        if (first.enable) |*l| {
            try w.w.writeAll(" && (");
            try w.level(l, true);
            if (sync) |*x| {
                try w.w.writeAll(" || ");
                try w.level(x, true);
            }
            try w.w.writeAll(")");
        }
        try w.w.print(";\n    store<1>(pending, {d}, due);\n    if (due) {{\n", .{w.pending.at(bank.due_word, 1)});
        try w.demand(try c.needs(bank));
        for (bank.registers.items) |i| {
            const r = &e.registers[i];
            try w.names(&r.d, inner, outer);
            if (r.sync_reset) |*l| try w.names(&l.from, inner, outer);
            try w.w.print("    store<{d}>(pending, {d}, ", .{ r.d.width, w.pending.at(r.pending, r.d.width) });
            if (r.sync_reset) |*l| {
                try w.level(l, true);
                try w.w.print(" ? T<{d}>(", .{r.d.width});
                try w.number(r.d.width, r.reset_value);
                try w.w.print(") : T<{d}>(", .{r.d.width});
                try w.operand(&r.d);
                try w.w.writeAll("));\n");
                continue;
            }
            try w.operand(&r.d);
            try w.w.writeAll(");\n");
        }
        try w.w.writeAll("    }\n    }\n");
    }

    /// Code by which it changes.
    fn give(w: *Writer, bank: *const Compiler.Bank) !void {
        const c = w.c;
        const e = w.e;
        if (bank.write) |i| {
            const p = &e.writes[i];
            const m = &e.memories[p.memory];
            const enable = w.pending.at(p.pending + 1 + engine.wordsFor(m.width), m.width);
            try w.w.print("    if (write<{d}>(v, MEMORY{d}, {d}, {d}, load<64>(pending, {d}), load<{d}>(pending, {d}), load<{d}>(pending, {d}))) {{ changed = true;", .{
                m.width, p.memory,                             m.size,  m.offset, w.pending.at(p.pending, 64),
                m.width, w.pending.at(p.pending + 1, m.width), m.width, enable,
            });
            try w.wake(try c.groupsOf(m.readers), none);
            try w.w.writeAll(" }\n");
            return;
        }
        try w.w.print("    if (load<1>(pending, {d})) {{\n", .{w.pending.at(bank.due_word, 1)});
        for (bank.registers.items) |i| {
            const r = &e.registers[i];
            try w.w.print("    if (store<{d}>(v, {d}, load<{d}>(pending, {d}))) {{ changed = true;", .{ r.d.width, w.values.at(r.q, r.d.width), r.d.width, w.pending.at(r.pending, r.d.width) });
            try w.wake(c.group_users[r.slot], none);
            try w.w.writeAll(" }\n");
        }
        try w.w.writeAll("    }\n");
    }

    fn demand(w: *Writer, masks: Compiler.Masks) !void {
        for (masks.keys(), masks.values()) |word, mask| try w.w.print("    if (a.w[{d}] & 0x{x}ull) a = demand{d}(v, a, 0x{x}ull);\n", .{ word, mask, word, mask });
    }

    /// One function for every signal that resets registers without a clock.  Returns
    /// the registers of each.
    fn resets(w: *Writer) ![]const []const u32 {
        const Key = struct { word: u32, shift: u6, high: bool };
        var signals: std.AutoArrayHashMapUnmanaged(Key, std.ArrayList(u32)) = .empty;
        for (w.e.async_registers) |i| {
            const l = &w.e.registers[i].async_reset.?;
            // a constant reset has no pieces
            const key: Key = if (l.from.pieces.len == 0)
                .{ .word = none, .shift = @intCast(l.from.constant[0] & 1), .high = l.active_high }
            else
                .{ .word = l.from.pieces[0].word, .shift = l.from.pieces[0].shift, .high = l.active_high };
            const entry = try signals.getOrPutValue(w.arena, key, .empty);
            try entry.value_ptr.append(w.arena, i);
        }
        const lists = try w.arena.alloc([]const u32, signals.count());
        for (signals.values(), lists, 0..) |*list, *to, number_of| {
            to.* = list.items;
            if (w.anyLoads(list.items)) {
                try w.w.print("D void read_reset{d}(const Values& v, const Values& pending) {{\n", .{number_of});
                const scope = w.c.newScope();
                for (list.items) |i| if (w.e.registers[i].load) |*o| {
                    try w.names(o, scope, scope);
                    try w.w.print("    store<{d}>(pending, {d}, ", .{ o.width, w.pending.at(w.e.registers[i].pending, o.width) });
                    try w.operand(o);
                    try w.w.writeAll(");\n");
                };
                try w.w.writeAll("}\n");
            }
            try w.w.print("D bool write_reset{d}(const Values& v, const Values& pending, Active& a) {{\n    bool changed = false;\n", .{number_of});
            for (list.items) |i| {
                const r = &w.e.registers[i];
                try w.w.print("    if (store<{d}>(v, {d}, ", .{ r.d.width, w.values.at(r.q, r.d.width) });
                if (r.load != null) try w.w.print("load<{d}>(pending, {d})", .{ r.d.width, w.pending.at(r.pending, r.d.width) }) else try w.number(r.d.width, r.reset_value);
                try w.w.writeAll(")) { changed = true;");
                try w.wake(w.c.group_users[r.slot], none);
                try w.w.writeAll(" }\n");
            }
            try w.w.writeAll("    return changed;\n}\n");
        }
        return lists;
    }

    fn anyLoads(w: *const Writer, registers: []const u32) bool {
        for (registers) |i| if (w.e.registers[i].load != null) return true;
        return false;
    }

    // What goes in and out

    fn setPin(w: *Writer, p: *const engine.Pin, value: []const u8) !void {
        try w.w.print("if (store<{d}>(v, {d}, make<{d}>({s}))) {{", .{ p.value.width, w.values.at(p.word, p.value.width), p.value.width, value });
        if (p.feeds_logic) try w.wake(w.c.group_users[p.slot], none);
        try w.w.writeAll(" }\n");
    }

    fn inputs(w: *Writer, clocks: []const u32) !void {
        try w.w.writeAll("D void setClocks(const Values& v, Active& a, u32 level) {\n");
        for (clocks) |i| {
            try w.w.writeAll("    ");
            try w.setPin(&w.e.inputs[i], "level");
        }
        try w.w.writeAll("}\nstatic __device__ __noinline__ void setInput(const Values& v, Active& a, u32 input, u64 value) {\n    switch (input) {\n");
        for (w.e.inputs, 0..) |*p, i| {
            try w.w.print("        case {d}: ", .{i});
            try w.setPin(p, "value");
            try w.w.writeAll("            break;\n");
        }
        try w.w.writeAll("    }\n}\n");
    }

    /// Returns how many words the outputs take.
    fn outputs(w: *Writer, wanted: *const Wanted) !u32 {
        var words: u32 = 0;
        try w.w.writeAll("static __device__ __noinline__ void recordText(const Values& v, u32* to) {\n");
        var scope = w.c.newScope();
        for (wanted.outputs) |i| {
            const o = &w.e.outputs[i].value;
            try w.names(o, scope, scope);
            try w.w.print("    {{ const T<{d}> y = ", .{@max(1, o.width)});
            try w.operand(o);
            try w.w.writeAll(";");
            for (0..(o.width + 31) / 32) |k| {
                try w.w.print(" to[{d}] = get(y, {d});", .{ words * 32, k * 32 });
                words += 1;
            }
            try w.w.writeAll(" }\n");
        }
        // The same bits as Sample in pieces.zig
        try w.w.writeAll("}\nD u32 stretch(u32 x, u32 bits) {\n    if (bits >= 8) return x >> (bits - 8);\n    const u32 most = (1u << bits) - 1;\n    return (x * 255 + most / 2) / most;\n}\nD u32 sample(const Values& v) {\n    u32 s = 0;\n");
        scope = w.c.newScope();
        if (wanted.screen) |s| for ([_]board.Pin{ s.red, s.green, s.blue, s.hsync, s.vsync }, 0..) |pin, i| {
            const o = &w.e.outputs[pin.port].value;
            try w.names(o, scope, scope);
            try w.w.print("    s |= {s}((u32)(((", .{if (i < 3) "stretch" else "(u32)nz"});
            try w.low(o);
            try w.w.print(") & {d}ull) >> {d})", .{ pin.mask(), pin.shift });
            if (i < 3) try w.w.print(", {d}", .{pin.width});
            try w.w.print(") << {d};\n", .{@as(u32, @intCast(if (i < 4) 8 * i else 25))});
        };
        try w.w.writeAll("    return s;\n}\n");
        return words;
    }
};
