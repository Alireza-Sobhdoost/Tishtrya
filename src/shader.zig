// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Writes a design as SPIR-V, for running many pieces of time on any GPU with Vulkan:
//! AMD, Intel, NVIDIA, inside the processor or not.
//!
//! Why not CUDA, as for the rest of the GPU code: only NVIDIA runs that.  Why not a
//! language with a compiler, such as GLSL: then every user would have to install it,
//! because each design is a new program.  SPIR-V goes directly to the graphics driver.
//!
//! The steps, their order and the groups are those of compile.zig, the places of the
//! values those of layout.zig, and the kernels do the same as gpu/pieces.cu.  Two things
//! differ, because many drivers copy a function to every place that calls it:
//!
//!   - Both halves of a clock, and the clocks before a piece counts, go through the same
//!     loop.  So the design is there only once.
//!   - A clock edge first collects which lazy groups are needed by any register, and then
//!     calculates them once.
//!
//!   for every half clock:      inputs, clock level
//!     until nothing changes:   calculate() ── edges(): plan ── demand() ── take ── give
//!     low half: record         high half: next random value
const std = @import("std");
const Allocator = std.mem.Allocator;
const board = @import("board.zig");
const compile = @import("compile.zig");
const cuts = @import("cuts.zig");
const engine = @import("engine.zig");
const layout = @import("layout.zig");
const cells = @import("shader_cells.zig");
const spirv = @import("spirv.zig");
const Compiler = compile.Compiler;
const Engine = engine.Engine;
const Operand = engine.Operand;
const Number = cells.Number;
const Id = spirv.Id;
const Module = spirv.Module;

/// Threads that start together.  Every Vulkan GPU can do that many.
pub const group = 128;

/// Words that come with the start of a kernel: the address of the table, then for
/// copyPieces first, step, last, pieces, starts, and how many threads there are.
pub const pushed = 8;

/// How a piece finds its values.  Most GPUs need fewer instructions for memory that has a
/// number: 77 000 instead of 150 000 for a game on Intel, which was 2.5 times as fast.  NVIDIA
/// is a tenth faster with addresses.
pub const Reach = enum { numbers, addresses };

/// Memory with a fixed number: the values as u8, u16 and u32, then `pending` in the same way.
pub const bound = 6;

/// `Job` is the type of the table that gpu.zig gives to the kernels.
/// `e` must not be compiled.  Everything lives in `arena`.
pub fn write(comptime Job: type, arena: Allocator, e: *const Engine, record: ?*const cuts.Record, most: u32, wanted: *const layout.Wanted, reach: Reach) !layout.Design {
    var c: Compiler = try .prepare(arena, e, record, most);
    var m: Module = try .init(arena);
    var w: Writer = .{ .arena = arena, .c = &c, .e = e, .m = &m, .cells = .{ .m = &m }, .reach = reach, .active = undefined, .need = undefined, .due = undefined, .open = undefined, .names = .empty };
    w.values = try .init(arena, e.values.len);
    w.pending = try .init(arena, c.pending);
    w.bases = try arena.alloc(Id, e.memories.len);
    for (w.bases) |*x| x.* = m.new();
    w.active = try w.variables(2 * engine.wordsFor(c.group_sizes.items.len));
    w.need = try w.variables(w.active.len);
    w.due = try w.variables((c.banks.items.len + 31) / 32);
    w.open = try w.variables((c.gates.len + 31) / 32);
    for (&w.value_memory, &w.pending_memory, &w.value_start, &w.pending_start, 0..) |*a, *b, *x, *y, size| {
        a.* = if (reach == .addresses) try m.address(@intCast(size)) else try m.bind(@intCast(size), @intCast(size));
        b.* = if (reach == .addresses) try m.address(@intCast(size)) else try m.bind(@intCast(size), @intCast(size + 3));
        x.* = try m.variable(.private, m.u32);
        y.* = try m.variable(.private, m.u32);
    }
    w.changed = try m.variable(.private, m.u32);
    w.level = try m.variable(.private, m.u32);
    if (needsDivider(e)) try w.cells.prepare();
    try w.groups();
    try w.edges();

    var k: Kernels(Job) = .{ .w = &w, .m = &m };
    try k.prepare();
    const text_words = try k.pieces(wanted);
    try k.compare();
    try k.copy();

    const bases = try arena.alloc(u32, e.memories.len);
    var design = try layout.finish(arena, e, &w.values, &w.pending, bases, text_words);
    for (bases, w.bases) |base, id| try m.define(id, base * 32);
    design.code = std.mem.sliceAsBytes(try m.finish());
    return design;
}

fn needsDivider(e: *const Engine) bool {
    for (e.steps) |*s| switch (s.kind) {
        .div, .mod, .divfloor, .modfloor => if (s.a.width > 32 or s.b.width > 32) return true,
        else => {},
    };
    return false;
}

/// Where 32-bit word `i` of a value is: in the list of u8, u16 or u32, and so many bytes
/// after its start.  The last 64 bits take only as many bytes as they need, see layout.zig.
const Part = struct { size: u2, offset: u32 };
fn partOf(width: u32, i: usize) Part {
    const bytes = layout.lastSize(width, i / 2);
    const long: u32 = @intCast(i);
    return .{ .size = if (bytes == 1) 0 else if (bytes == 2) 1 else 2, .offset = long / 2 * 8 + long % 2 * 4 };
}

const Writer = struct {
    arena: Allocator,
    c: *Compiler,
    e: *const Engine,
    m: *Module,
    cells: cells.Cells,
    reach: Reach,
    values: layout.Space = undefined,
    pending: layout.Space = undefined,
    /// The start of each memory, known at the end.
    bases: []Id = undefined,

    // Variables of a piece.  Bits: groups to calculate, groups that are needed for this
    // edge, banks that take their inputs, and gates that are open.
    active: []Id,
    need: []Id,
    due: []Id,
    open: []Id,
    changed: Id = 0,
    /// The level of the clocks
    level: Id = 0,
    /// The memory of the values as u8, u16 and u32, and where this piece begins in it.
    value_memory: [3]Id = undefined,
    pending_memory: [3]Id = undefined,
    value_start: [3]Id = undefined,
    pending_start: [3]Id = undefined,

    /// Values that this function has already, by their first word.
    names: std.AutoHashMapUnmanaged(u32, Number),
    /// Functions
    calculate: Id = 0,
    demand: Id = 0,
    demand_conditions: Id = 0,
    settle_edges: Id = 0,

    fn variables(w: *Writer, count: usize) ![]Id {
        const list = try w.arena.alloc(Id, @max(1, count));
        for (list) |*x| x.* = try w.m.variable(.private, w.m.u32);
        return list;
    }

    fn begin(w: *Writer) void {
        w.m.begin();
        w.names.clearRetainingCapacity();
    }

    // Memory

    const Space = enum { values, pending };

    fn memoryOf(w: *Writer, space: Space, size: u2) !Id {
        const memory = if (space == .values) w.value_memory[size] else w.pending_memory[size];
        return if (w.reach == .addresses) w.m.once(memory, w.m.memory[size]) else memory;
    }
    fn startOf(w: *Writer, space: Space, size: u2) !Id {
        return w.m.once(if (space == .values) w.value_start[size] else w.pending_start[size], w.m.u32);
    }
    /// The index of a part of the value at byte `at`.
    fn place(w: *Writer, space: Space, at: u32, p: Part) !Id {
        return w.m.with(.IAdd, try w.startOf(space, p.size), (at + p.offset) * 32 >> p.size);
    }

    fn load(w: *Writer, space: Space, at: u32, width: u32) !Number {
        const y = try w.arena.alloc(Id, cells.words(width));
        for (y, 0..) |*to, i| {
            const p = partOf(width, i);
            to.* = try w.m.read(try w.memoryOf(space, p.size), p.size, try w.place(space, at, p));
        }
        return y;
    }
    fn put(w: *Writer, space: Space, at: u32, width: u32, x: Number) !void {
        for (x, 0..) |from, i| {
            const p = partOf(width, i);
            try w.m.change(try w.memoryOf(space, p.size), p.size, try w.place(space, at, p), from);
        }
    }
    /// Whether the value was different before.  Writes nothing yet.
    fn differs(w: *Writer, at: u32, width: u32, x: Number) !Id {
        const old = try w.load(.values, at, width);
        const y = try w.arena.alloc(Id, x.len);
        for (y, old, x) |*to, a, b| to.* = try w.m.u(.BitwiseXor, a, b);
        return w.cells.notZero(y);
    }

    // Operands

    fn nameOf(w: *Writer, p: *const Operand.Piece) !Number {
        const v = w.c.valueOf(p);
        if (w.names.get(v.first)) |x| return x;
        const x = try w.load(.values, w.values.at(v.first, v.width), v.width);
        try w.names.put(w.arena, v.first, x);
        return x;
    }

    /// Loads what an operand needs, if this function has not done so.  A value that is
    /// loaded inside a condition is not there after it, so load it before.
    fn fetch(w: *Writer, o: *const Operand) !void {
        for (o.pieces) |*p| _ = try w.nameOf(p);
    }

    /// An operand without bits is one 0 bit.
    fn operand(w: *Writer, o: *const Operand) !Number {
        const m = w.m;
        const width = @max(1, o.width);
        const y = try w.arena.dupe(Id, try w.cells.constant(o.constant, width));
        var i: usize = 0;
        while (i < o.pieces.len) {
            // Pieces end at every 64 bits; join those that continue each other.
            const p = &o.pieces[i];
            const v = w.c.valueOf(p);
            const from = (p.word - v.first) * 64 + p.shift;
            const to = p.to_word * 64 + p.to_shift;
            var length: u32 = @popCount(p.mask);
            i += 1;
            while (i < o.pieces.len) : (i += 1) {
                const q = &o.pieces[i];
                if (w.c.valueOf(q) != v or (q.word - v.first) * 64 + q.shift != from + length or q.to_word * 64 + q.to_shift != to + length) break;
                length += @popCount(q.mask);
            }
            const x = try w.nameOf(p);
            for (to / 32..(to + length - 1) / 32 + 1) |word| {
                const at = @as(i32, @intCast(word * 32)) - @as(i32, @intCast(to));
                const left: u32 = if (at < 0) @intCast(-at) else 0;
                const first: u32 = if (at < 0) from else from + @as(u32, @intCast(at));
                const count = @min(32 - left, from + length - first);
                var z = try w.cells.bits(x, first, count);
                // Above the end of a value there are only zeros, and the shift drops the rest.
                if (count < 32 - left and first + count < v.width) z = try m.with(.BitwiseAnd, z, (@as(u32, 1) << @intCast(count)) - 1);
                z = try m.with(.ShiftLeftLogical, z, left);
                y[word] = try m.u(.BitwiseOr, y[word], z);
            }
        }
        return y;
    }

    /// Whether the signal is at its active level, or, without `active`, not.
    fn isAt(w: *Writer, l: *const engine.Level, active: bool) !Id {
        const x = try w.cells.notZero(try w.operand(&l.from));
        return if (l.active_high == active) x else w.m.opposite(x);
    }

    // Groups

    fn mark(w: *Writer, variable: Id, bits: u32) !void {
        if (bits != 0) try w.m.store(variable, try w.m.with(.BitwiseOr, try w.m.load(variable), bits));
    }

    fn wake(w: *Writer, list: []const u32, except: u32) !void {
        for (w.active, 0..) |variable, word| {
            var mask: u32 = 0;
            for (list) |g| if (g != except and g / 32 == word) {
                mask |= @as(u32, 1) << @intCast(g % 32);
            };
            try w.mark(variable, mask);
        }
    }

    fn groups(w: *Writer) !void {
        const c = w.c;
        const functions = try w.arena.alloc(Id, c.group_sizes.items.len);
        var at: usize = 0;
        for (c.group_sizes.items, functions, 0..) |size, *function, number| {
            function.* = 0;
            if (size == 0) continue;
            function.* = w.m.new();
            w.begin();
            for (c.order.items[at..][0..size]) |index| try w.step(index, @intCast(number));
            try w.m.end(function.*);
            at += size;
        }
        const first_lazy = std.mem.alignForward(u32, c.eager_groups, 64);
        // Lower groups first, so that threads that run side by side meet again.
        w.calculate = w.m.new();
        w.begin();
        for (0..@min(first_lazy / 32, w.active.len)) |word| try w.runGroups(functions, word, null);
        try w.m.end(w.calculate);
        const rest = @min(@max(first_lazy, c.condition_groups) / 32, w.active.len);
        w.demand_conditions = w.m.new();
        w.begin();
        for (@min(first_lazy / 32, w.active.len)..rest) |word| try w.runGroups(functions, word, w.need[word]);
        try w.m.end(w.demand_conditions);
        w.demand = w.m.new();
        w.begin();
        for (rest..w.active.len) |word| try w.runGroups(functions, word, w.need[word]);
        try w.m.end(w.demand);
    }

    fn runGroups(w: *Writer, functions: []const Id, word: usize, mask: ?Id) !void {
        const m = w.m;
        const all = functions[@min(word * 32, functions.len)..@min(word * 32 + 32, functions.len)];
        var any = false;
        for (all) |f| any = any or f != 0;
        if (!any) return;
        const allowed = if (mask) |x| try m.load(x) else try m.number(0xffff_ffff);
        const outer = try m.when(try m.isSet(try m.u(.BitwiseAnd, try m.load(w.active[word]), allowed)));
        for (0..4) |part| {
            var some: u32 = 0;
            for (0..8) |i| if (part * 8 + i < all.len and all[part * 8 + i] != 0) {
                some |= @as(u32, 1) << @intCast(part * 8 + i);
            };
            if (some == 0) continue;
            const inner = try m.when(try m.isSet(try m.with(.BitwiseAnd, try m.u(.BitwiseAnd, try m.load(w.active[word]), allowed), some)));
            for (0..8) |i| {
                const bit = part * 8 + i;
                if (some >> @intCast(bit) & 1 == 0) continue;
                const one = @as(u32, 1) << @intCast(bit);
                const now = try m.load(w.active[word]);
                const x = try m.when(try m.isSet(try m.with(.BitwiseAnd, try m.u(.BitwiseAnd, now, allowed), one)));
                try m.store(w.active[word], try m.with(.BitwiseAnd, now, ~one));
                try m.call(all[bit]);
                try m.done(x);
            }
            try m.done(inner);
        }
        try m.done(outer);
    }

    fn step(w: *Writer, index: u32, number: u32) !void {
        const m = w.m;
        const s = &w.e.steps[index];
        const width = s.y_width;
        var y: Number = undefined;
        if (s.memory != engine.no_memory) {
            y = try w.readMemory(&w.e.memories[s.memory], w.bases[s.memory], try w.operand(&s.a));
        } else if (s.kind == .mux or s.kind == .pmux) {
            const which = try w.operand(&s.s);
            y = try w.operand(&s.a);
            // The lowest bit that is set wins, so it is the last one here.
            var i = s.choices.len;
            while (i > 0) {
                i -= 1;
                y = try w.cells.choose(try w.cells.bit(which, @intCast(i)), try w.operand(&s.choices[i]), y);
            }
        } else if (s.kind == .reduce_and and s.a.width == 0) {
            y = try w.cells.constant(&.{1}, width);
        } else {
            y = try w.cells.run(s.kind, width, s.signed, s.signed_amount, try w.operand(&s.a), @max(1, s.a.width), try w.operand(&s.b), @max(1, s.b.width));
        }
        try w.names.put(w.arena, s.y, y);

        const users = w.c.group_users[w.e.slot_of_step[index]];
        var wakes = false;
        for (users) |g| wakes = wakes or g != number;
        if (!wakes and !w.c.values[s.y].kept) return;
        const at = w.values.at(s.y, width);
        if (!wakes) return w.put(.values, at, width, y);
        const x = try m.when(try w.differs(at, width, y));
        try w.put(.values, at, width, y);
        try w.wake(users, number);
        try m.done(x);
    }

    // Memories

    /// The number of an entry, and whether there is one.  Address `offset` is the first.
    fn entryAt(w: *Writer, x: *const engine.Memory, address: Number) !struct { index: Id, inside: Id } {
        const m = w.m;
        var inside = m.true;
        var low = address[0];
        if (address.len > 1) {
            const offset = try w.cells.constant(&.{x.offset}, 64);
            const at = try w.cells.subtract(address[0..2], offset);
            low = at[0];
            inside = try m.compare(.IEqual, at[1], try m.number(0));
        } else low = try m.with(.ISub, low, x.offset);
        return .{ .index = low, .inside = try m.both(inside, try m.compare(.ULessThan, low, try m.number(x.size))) };
    }
    /// Where a part of an entry is.
    fn entryPlace(w: *Writer, x: *const engine.Memory, base: Id, index: Id, p: Part) !Id {
        const m = w.m;
        // `base` counts bytes of all 32 pieces.
        const start = try m.u(.IAdd, try w.startOf(.values, p.size), try m.with(.ShiftRightLogical, base, p.size));
        return m.with(.IAdd, try m.u(.IAdd, start, try m.with(.IMul, index, layout.sizeOf(x.width) * 32 >> p.size)), p.offset * 32 >> p.size);
    }
    fn readMemory(w: *Writer, x: *const engine.Memory, base: Id, address: Number) !Number {
        const m = w.m;
        const at = try w.entryAt(x, address);
        const zero = try m.number(0);
        const index = try m.choose(at.inside, at.index, zero);
        const y = try w.arena.alloc(Id, cells.words(x.width));
        for (y, 0..) |*to, i| {
            const p = partOf(x.width, i);
            to.* = try m.choose(at.inside, try m.read(try w.memoryOf(.values, p.size), p.size, try w.entryPlace(x, base, index, p)), zero);
        }
        return y;
    }

    // Registers and memories: like writeEdges() in compile.zig

    fn edges(w: *Writer) !void {
        const m = w.m;
        const e = w.e;
        const Edge = struct { clock: usize, rising: bool, plan: Id, ask: ?Id, take: Id, give: Id };
        var list: std.ArrayList(Edge) = .empty;
        for (e.clocks, 0..) |*k, i| for ([_]bool{ true, false }) |rising| {
            const users = if (rising) &k.rising else &k.falling;
            if (users.registers.len == 0 and users.writes.len == 0) continue;
            try list.append(w.arena, .{ .clock = i, .rising = rising, .plan = try w.plan(i, rising), .ask = try w.ask(i, rising), .take = try w.take(i, rising), .give = try w.give(i, rising) });
        };
        const resets = try w.resetSignals();

        w.settle_edges = m.new();
        w.begin();
        const zero = try m.number(0);
        try m.store(w.changed, zero);
        const levels = try w.arena.alloc(Id, e.clocks.len);
        const moved = try w.arena.alloc(Id, e.clocks.len);
        for (e.clocks, levels, moved) |*k, *level, *move| {
            level.* = try w.cells.notZero(try w.operand(&k.from));
            const at = w.values.at(k.previous, 1);
            const now: Number = try w.arena.dupe(Id, &.{try m.toNumber(level.*)});
            move.* = try w.differs(at, 1, now);
            const x = try m.when(move.*);
            try w.put(.values, at, 1, now);
            try m.done(x);
        }
        const reset = try w.arena.alloc(Id, resets.len);
        for (resets, reset) |registers, *to| to.* = try w.isAt(&e.registers[registers[0]].async_reset.?, true);
        const happens = try w.arena.alloc(Id, list.items.len);
        for (list.items, happens) |edge, *to|
            to.* = try m.both(moved[edge.clock], if (edge.rising) levels[edge.clock] else try m.opposite(levels[edge.clock]));

        for (w.need) |x| try m.store(x, zero);
        for (list.items, happens) |edge, now| try w.callWhen(now, edge.plan);
        if (w.c.condition_steps > w.c.eager_steps) try m.call(w.demand_conditions);
        for (list.items, happens) |edge, now| if (edge.ask) |f| try w.callWhen(now, f);
        try m.call(w.demand);
        for (list.items, happens) |edge, now| try w.callWhen(now, edge.take);
        // Before anything changes.
        for (resets, reset) |registers, now| {
            if (!w.anyLoads(registers)) continue;
            const x = try m.when(now);
            // What it loads here is not there afterwards.
            const before = try w.names.clone(w.arena);
            for (registers) |i| if (e.registers[i].load) |*o| try w.put(.pending, w.pending.at(e.registers[i].pending, o.width), o.width, try w.operand(o));
            w.names = before;
            try m.done(x);
        }
        for (list.items, happens) |edge, now| try w.callWhen(now, edge.give);
        for (resets, reset) |registers, now| {
            const x = try m.when(now);
            for (registers) |i| {
                const r = &e.registers[i];
                try w.assign(r, if (r.load != null) try w.load(.pending, w.pending.at(r.pending, r.d.width), r.d.width) else try w.cells.constant(r.reset_value, r.d.width));
            }
            try m.done(x);
        }
        try m.end(w.settle_edges);
    }

    fn callWhen(w: *Writer, condition: Id, function: Id) !void {
        const x = try w.m.when(condition);
        try w.m.call(function);
        try w.m.done(x);
    }

    /// Gives a register its new value.
    fn assign(w: *Writer, r: *const engine.Register, value: Number) !void {
        const m = w.m;
        const at = w.values.at(r.q, r.d.width);
        const x = try m.when(try w.differs(at, r.d.width, value));
        try w.put(.values, at, r.d.width, value);
        try m.store(w.changed, try m.number(1));
        try w.wake(w.c.group_users[r.slot], std.math.maxInt(u32));
        try m.done(x);
    }

    /// Bits that are collected one by one, for a list of variables.
    const Bits = struct {
        w: *Writer,
        words: []Id,

        fn init(w: *Writer, variables_: []const Id) !Bits {
            const words = try w.arena.alloc(Id, variables_.len);
            @memset(words, try w.m.number(0));
            return .{ .w = w, .words = words };
        }

        fn add(b: *Bits, word: usize, bits: u32, when: Id) !void {
            const m = b.w.m;
            if (bits == 0) return;
            const x = try m.number(bits);
            b.words[word] = try m.u(.BitwiseOr, b.words[word], if (when == m.true) x else try m.choose(when, x, try m.number(0)));
        }

        fn addGroups(b: *Bits, masks: Compiler.Masks, when: Id) !void {
            for (masks.keys(), masks.values()) |word, mask| for (0..2) |half|
                try b.add(word * 2 + half, @truncate(mask >> @intCast(half * 32)), when);
        }

        fn save(b: *const Bits, variables_: []const Id) !void {
            const m = b.w.m;
            for (variables_, b.words) |variable, x| if (m.isNumber(x) != 0) try m.store(variable, try m.u(.BitwiseOr, try m.load(variable), x));
        }
    };

    /// Which gates are open at this edge, which banks without a gate take their inputs,
    /// and what must be calculated for both.
    fn plan(w: *Writer, clock: usize, rising: bool) !Id {
        const m = w.m;
        const id = m.new();
        w.begin();
        // Other clocks may move at the same time.
        for (w.due, 0..) |variable, word| {
            var own: u32 = 0;
            for (w.c.banks.items, 0..) |*bank, number| if (bank.clock == clock and bank.rising == rising and number / 32 == word) {
                own |= @as(u32, 1) << @intCast(number % 32);
            };
            if (own != 0) try m.store(variable, try m.with(.BitwiseAnd, try m.load(variable), ~own));
        }
        const rows = try w.c.rows(clock, rising);
        var due: Bits = try .init(w, w.due);
        var need: Bits = try .init(w, w.need);
        for (rows) |*row| if (row.gate == null) for (row.banks, row.first..) |*bank, number| try w.askBank(bank, number, &due, &need);
        const open = try w.arena.alloc(Id, w.open.len);
        for (w.open, open) |variable, *x| x.* = try m.load(variable);
        for (rows) |*row| if (row.gate) |g| {
            var now = m.true;
            for (g.parts) |*l| now = try m.both(now, try w.isAt(l, true));
            if (g.reset) |*l| now = try m.either(now, try w.isAt(l, true));
            const number = row.banks[0].gate;
            const bit = @as(u32, 1) << @intCast(number % 32);
            open[number / 32] = try m.u(.BitwiseOr, try m.with(.BitwiseAnd, open[number / 32], ~bit), try m.choose(now, try m.number(bit), try m.number(0)));
            try need.addGroups(try w.c.conditionNeeds(row.banks), now);
            // What the banks share with conditions behind other gates is calculated now too.
            for (row.banks) |*bank| {
                var masks = try w.c.needs(bank);
                for (masks.keys(), masks.values()) |word, *mask| if (word * 64 >= w.c.condition_groups) {
                    mask.* = 0;
                };
                try need.addGroups(masks, now);
            }
        };
        try due.save(w.due);
        try need.save(w.need);
        for (w.open, open) |variable, x| try m.store(variable, x);
        try m.end(id);
        return id;
    }

    /// Which banks behind open gates take their inputs.  Returns null if there are none.
    fn ask(w: *Writer, clock: usize, rising: bool) !?Id {
        const rows = try w.c.rows(clock, rising);
        for (rows) |*row| {
            if (row.gate != null) break;
        } else return null;
        const id = w.m.new();
        w.begin();
        for (rows) |*row| if (row.gate != null) {
            const x = try w.enter(row);
            var due: Bits = try .init(w, w.due);
            var need: Bits = try .init(w, w.need);
            for (row.banks, row.first..) |*bank, number| try w.askBank(bank, number, &due, &need);
            try due.save(w.due);
            try need.save(w.need);
            try w.m.done(x);
        };
        try w.m.end(id);
        return id;
    }

    /// What follows is only for an open gate, until done().
    fn enter(w: *Writer, row: *const Compiler.Row) !Module.If {
        const number = row.banks[0].gate;
        const x = try w.m.when(try w.m.isSet(try w.m.with(.BitwiseAnd, try w.m.load(w.open[number / 32]), @as(u32, 1) << @intCast(number % 32))));
        w.names.clearRetainingCapacity();
        return x;
    }

    fn askBank(w: *Writer, bank: *const Compiler.Bank, number: usize, due: *Bits, need: *Bits) !void {
        const m = w.m;
        const e = w.e;
        var now = m.true;
        if (bank.write) |i| {
            const p = &e.writes[i];
            const enable = try w.operand(&p.enable);
            now = try w.cells.notZero(enable);
            try w.put(.pending, w.pending.at(p.pending + 1 + engine.wordsFor(p.data.width), p.data.width), p.data.width, enable);
        } else {
            const first = &e.registers[bank.registers.items[0]];
            const sync = if (first.enable_first) null else first.sync_reset;
            if (first.async_reset) |*l| now = try w.isAt(l, false);
            if (first.enable) |*l| {
                var on = try w.isAt(l, true);
                if (sync) |*x| on = try m.either(on, try w.isAt(x, true));
                now = try m.both(now, on);
            }
        }
        try due.add(number / 32, @as(u32, 1) << @intCast(number % 32), now);
        try need.addGroups(try w.c.needs(bank), now);
    }

    fn isDue(w: *Writer, number: usize) !Id {
        return w.m.isSet(try w.m.with(.BitwiseAnd, try w.m.load(w.due[number / 32]), @as(u32, 1) << @intCast(number % 32)));
    }

    /// The registers and memories take their inputs, but do not change yet.
    fn take(w: *Writer, clock: usize, rising: bool) !Id {
        const m = w.m;
        const e = w.e;
        const id = m.new();
        w.begin();
        for (try w.c.rows(clock, rising)) |*row| {
            const inside = if (row.gate != null) try w.enter(row) else null;
            for (row.banks, row.first..) |*bank, number| {
                const x = try m.when(try w.isDue(number));
                w.names.clearRetainingCapacity();
                if (bank.write) |i| {
                    const p = &e.writes[i];
                    const address = try w.operand(&p.address);
                    try w.put(.pending, w.pending.at(p.pending, 64), 64, (try w.cells.extend(address, 0, false, 2))[0..2]);
                    try w.put(.pending, w.pending.at(p.pending + 1, p.data.width), p.data.width, try w.operand(&p.data));
                } else for (bank.registers.items) |i| {
                    const r = &e.registers[i];
                    var value = try w.operand(&r.d);
                    if (r.sync_reset) |*l| value = try w.cells.choose(try w.isAt(l, true), try w.cells.constant(r.reset_value, r.d.width), value);
                    try w.put(.pending, w.pending.at(r.pending, r.d.width), r.d.width, value);
                }
                try m.done(x);
            }
            if (inside) |x| try m.done(x);
        }
        try m.end(id);
        return id;
    }

    /// The registers and memories change.
    fn give(w: *Writer, clock: usize, rising: bool) !Id {
        const m = w.m;
        const e = w.e;
        const id = m.new();
        w.begin();
        for (try w.c.rows(clock, rising)) |*row| {
            const inside = if (row.gate != null) try w.enter(row) else null;
            for (row.banks, row.first..) |*bank, number| {
                const x = try m.when(try w.isDue(number));
                if (bank.write) |i| try w.writeMemory(&e.writes[i]) else for (bank.registers.items) |i| {
                    const r = &e.registers[i];
                    try w.assign(r, try w.load(.pending, w.pending.at(r.pending, r.d.width), r.d.width));
                }
                try m.done(x);
            }
            if (inside) |x| try m.done(x);
        }
        try m.end(id);
        return id;
    }

    fn writeMemory(w: *Writer, p: anytype) !void {
        const m = w.m;
        const x = &w.e.memories[p.memory];
        const base = w.bases[p.memory];
        const at = try w.entryAt(x, try w.load(.pending, w.pending.at(p.pending, 64), 64));
        const inside = try m.when(at.inside);
        const data = try w.load(.pending, w.pending.at(p.pending + 1, x.width), x.width);
        const enable = try w.load(.pending, w.pending.at(p.pending + 1 + engine.wordsFor(x.width), x.width), x.width);
        const new = try w.arena.alloc(Id, data.len);
        const difference = try w.arena.alloc(Id, data.len);
        for (new, difference, data, enable, 0..) |*to, *d, value, mask, i| {
            const part = partOf(x.width, i);
            const old = try m.read(try w.memoryOf(.values, part.size), part.size, try w.entryPlace(x, base, at.index, part));
            d.* = try m.u(.BitwiseAnd, try m.u(.BitwiseXor, old, value), mask);
            to.* = try m.u(.BitwiseXor, old, d.*);
        }
        const differs_ = try m.when(try w.cells.notZero(difference));
        for (new, 0..) |value, i| {
            const part = partOf(x.width, i);
            try m.change(try w.memoryOf(.values, part.size), part.size, try w.entryPlace(x, base, at.index, part), value);
        }
        try m.store(w.changed, try m.number(1));
        try w.wake(try w.c.groupsOf(x.readers), std.math.maxInt(u32));
        try m.done(differs_);
        try m.done(inside);
    }

    /// The registers of each signal that resets some without a clock.
    fn resetSignals(w: *Writer) ![]const []const u32 {
        const Key = struct { word: u32, shift: u6, high: bool };
        var signals: std.AutoArrayHashMapUnmanaged(Key, std.ArrayList(u32)) = .empty;
        for (w.e.async_registers) |i| {
            const l = &w.e.registers[i].async_reset.?;
            // a constant reset has no pieces
            const key: Key = if (l.from.pieces.len == 0)
                .{ .word = std.math.maxInt(u32), .shift = @intCast(l.from.constant[0] & 1), .high = l.active_high }
            else
                .{ .word = l.from.pieces[0].word, .shift = l.from.pieces[0].shift, .high = l.active_high };
            const entry = try signals.getOrPutValue(w.arena, key, .empty);
            try entry.value_ptr.append(w.arena, i);
        }
        const lists = try w.arena.alloc([]const u32, signals.count());
        for (signals.values(), lists) |*list, *to| to.* = list.items;
        return lists;
    }

    fn anyLoads(w: *const Writer, registers: []const u32) bool {
        for (registers) |i| if (w.e.registers[i].load != null) return true;
        return false;
    }

    fn setPin(w: *Writer, p: *const engine.Pin, value: Number) !void {
        const width = p.value.width;
        const at = w.values.at(p.word, width);
        const new = (try w.cells.run(.pos, width, false, false, value, @intCast(value.len * 32), value, 1))[0..cells.words(width)];
        const x = try w.m.when(try w.differs(at, width, new));
        try w.put(.values, at, width, new);
        if (p.feeds_logic) try w.wake(w.c.group_users[p.slot], std.math.maxInt(u32));
        try w.m.done(x);
    }
};

/// The programs of every GPU thread.  They read their table as 32-bit words, two for each
/// address and each 64-bit number.
fn Kernels(comptime Job: type) type {
    return struct {
        const K = @This();
        w: *Writer,
        m: *Module,
        push: Id = 0,
        group_id: Id = 0,
        local_id: Id = 0,
        vector3: Id = 0,
        push_u32: Id = 0,
        /// The table, and the number of this piece
        job: Id = 0,
        n: Id = 0,
        random: Id = 0,
        /// The clock, and the next one with new inputs, low word first
        clock: [2]Id = undefined,
        next: [2]Id = undefined,
        /// The clock of the piece that is recorded
        row_place: Id = 0,

        fn prepare(k: *K) !void {
            const m = k.m;
            k.push = try m.pushed(pushed);
            k.push_u32 = try m.pushPointer();
            k.vector3 = try m.vector3();
            k.group_id = try m.builtIn(k.vector3, Module.workgroup_id);
            k.local_id = try m.builtIn(m.u32, Module.local_index);
            k.job = try m.address(2);
            k.n = try m.variable(.private, m.u32);
            k.random = try m.variable(.private, m.u32);
            for ([_]*Id{ &k.clock[0], &k.clock[1], &k.next[0], &k.next[1] }) |x| x.* = try m.variable(.private, m.u32);
        }

        fn parameter(k: *K, i: u32) !Id {
            const m = k.m;
            return m.load(try m.get(.AccessChain, k.push_u32, &.{ k.push, try m.number(i) }));
        }
        /// Sets `job`, and returns the number of this thread.
        fn start(k: *K) !Id {
            const m = k.m;
            k.w.begin();
            try m.store(k.job, try m.toAddress(try k.parameter(0), try k.parameter(1), 2));
            const g = try m.get(.CompositeExtract, m.u32, &.{ try m.get(.Load, k.vector3, &.{k.group_id}), 0 });
            return m.u(.IAdd, try m.with(.IMul, g, group), try m.load(k.local_id));
        }

        fn table(k: *K) !Id {
            return k.m.get(.Load, k.m.memory[2], &.{k.job});
        }
        /// A number of the table, or the low word of one with 64 bits.
        fn of(k: *K, comptime name: []const u8) !Id {
            return k.m.read(try k.table(), 2, try k.m.number(@offsetOf(Job, name) / 4));
        }
        fn high(k: *K, comptime name: []const u8) !Id {
            return k.m.read(try k.table(), 2, try k.m.number(@offsetOf(Job, name) / 4 + 1));
        }
        fn at(k: *K, comptime name: []const u8, size: u2) !Id {
            return k.m.toAddress(try k.of(name), try k.high(name), size);
        }
        fn word(k: *K, comptime name: []const u8, index: Id) !Id {
            return k.m.read(try k.at(name, 2), 2, index);
        }

        /// 32 pieces share a block of `bytes` * 32 bytes: where piece n begins, for lists of
        /// u8, u16 and u32.
        fn begins(k: *K, n: Id, bytes: Id) ![3]Id {
            const m = k.m;
            const block = try m.u(.IMul, try m.with(.ShiftRightLogical, n, 5), bytes);
            const lane = try m.with(.BitwiseAnd, n, 31);
            var y: [3]Id = undefined;
            for (&y, 0..) |*to, size| to.* = try m.u(.IAdd, try m.with(.IMul, block, @as(u32, 32) >> @intCast(size)), lane);
            return y;
        }
        /// (n / 32) * each * 32 + n % 32: where the numbers of piece n begin in a table with
        /// `each` of them for every piece.
        fn row(k: *K, n: Id, each: Id) !Id {
            const m = k.m;
            const block = try m.u(.IMul, try m.with(.ShiftRightLogical, n, 5), each);
            return m.u(.IAdd, try m.with(.IMul, block, 32), try m.with(.BitwiseAnd, n, 31));
        }

        const Spot = struct { memory: [3]Id, begin: [3]Id };
        fn spot(k: *K, comptime name: []const u8, n: Id) !Spot {
            var x: Spot = .{ .memory = undefined, .begin = try k.begins(n, try k.of("value_bytes")) };
            if (k.w.reach == .numbers and comptime std.mem.eql(u8, name, "values")) x.memory = k.w.value_memory else for (&x.memory, 0..) |*to, size| to.* = try k.at(name, @intCast(size));
            return x;
        }
        /// A word of the state, at place i of the list `places`.
        const Place = struct { at: Id, size: Id };
        fn placeOf(k: *K, places: Id, i: Id) !Place {
            const m = k.m;
            const x = try m.with(.IMul, i, 2);
            return .{ .at = try m.read(places, 2, x), .size = try m.read(places, 2, try m.with(.IAdd, x, 1)) };
        }
        /// Does something for the size that this place has.
        fn readPlace(k: *K, s: *const Spot, p: Place) ![2]Id {
            const m = k.m;
            const zero = try m.number(0);
            const y = [2]Id{ try m.local(), try m.local() };
            for (y) |x| try m.store(x, zero);
            for (0..3) |size| {
                const x = try m.when(if (size == 2) try m.opposite(try m.compare(.ULessThan, p.size, try m.number(4))) else try m.compare(.IEqual, p.size, try m.number(@as(u32, 1) << @intCast(size))));
                const i = try m.u(.IAdd, s.begin[size], try m.with(.IMul, p.at, @as(u32, 32) >> @intCast(size)));
                try m.store(y[0], try m.read(s.memory[size], @intCast(size), i));
                if (size == 2) {
                    const long = try m.when(try m.compare(.IEqual, p.size, try m.number(8)));
                    try m.store(y[1], try m.read(s.memory[2], 2, try m.with(.IAdd, i, 32)));
                    try m.done(long);
                }
                try m.done(x);
            }
            return .{ try m.load(y[0]), try m.load(y[1]) };
        }
        fn writePlace(k: *K, s: *const Spot, p: Place, x: [2]Id) !void {
            const m = k.m;
            for (0..3) |size| {
                const y = try m.when(if (size == 2) try m.opposite(try m.compare(.ULessThan, p.size, try m.number(4))) else try m.compare(.IEqual, p.size, try m.number(@as(u32, 1) << @intCast(size))));
                const i = try m.u(.IAdd, s.begin[size], try m.with(.IMul, p.at, @as(u32, 32) >> @intCast(size)));
                try m.change(s.memory[size], @intCast(size), i, x[0]);
                if (size == 2) {
                    const long = try m.when(try m.compare(.IEqual, p.size, try m.number(8)));
                    try m.change(s.memory[2], 2, try m.with(.IAdd, i, 32), x[1]);
                    try m.done(long);
                }
                try m.done(y);
            }
        }

        // runPieces

        /// Returns how many words the outputs take.
        fn pieces(k: *K, wanted: *const layout.Wanted) !u32 {
            const m = k.m;
            const w = k.w;
            const inputs = try k.setInputs();
            const clocks = m.new();
            w.begin();
            for (wanted.clocks) |i| try w.setPin(&w.e.inputs[i], try w.arena.dupe(Id, &.{try m.load(w.level)}));
            try m.end(clocks);
            const settle = try k.settling(clocks);
            const text = try k.recordText(wanted);
            const sample = try k.recordSample(wanted);
            const keep = try k.keepStart();
            const run = try k.runAll(inputs, settle, sample, text.function, keep);

            const main = m.new();
            const n = try k.start();
            try m.returnWhen(try m.opposite(try m.compare(.ULessThan, n, try k.of("count"))));
            try m.returnWhen(try m.isSet(try m.look(try k.at("stop", 2))));
            try m.store(k.n, n);
            if (w.reach == .addresses) for (0..3) |size| {
                try m.write(.Store, &.{ w.value_memory[size], try k.at("values", @intCast(size)) });
                try m.write(.Store, &.{ w.pending_memory[size], try k.at("pending", @intCast(size)) });
            };
            for (w.value_start, try k.begins(n, try k.of("value_bytes"))) |to, from| try m.store(to, from);
            for (w.pending_start, try k.begins(n, try k.of("pending_bytes"))) |to, from| try m.store(to, from);
            try m.store(k.random, try k.word("random", n));

            const zero = try m.number(0);
            const s = try k.spot("values", n);
            const places = try k.at("state", 2);
            const base = try k.at("base", 2);
            const l = try m.each(zero, try k.of("state_count"));
            {
                const i = try m.load(l.counter);
                const from = try m.with(.IMul, i, 2);
                try k.writePlace(&s, try k.placeOf(places, i), .{ try m.read(base, 2, from), try m.read(base, 2, try m.with(.IAdd, from, 1)) });
            }
            try m.endLoop(l);
            // The first piece begins in the real state.
            const later = try m.when(try m.isSet(n));
            const count = try k.of("given_count");
            const given_places = try k.at("given_places", 2);
            const given = try k.at("given", 2);
            const row_ = try m.u(.IMul, n, count);
            const g = try m.each(zero, count);
            {
                const i = try m.load(g.counter);
                const from = try m.with(.IMul, try m.u(.IAdd, row_, i), 2);
                try k.writePlace(&s, try k.placeOf(given_places, i), .{ try m.read(given, 2, from), try m.read(given, 2, try m.with(.IAdd, from, 1)) });
            }
            try m.endLoop(g);
            try m.done(later);
            for (w.active) |x| try m.store(x, try m.number(0xffff_ffff));
            for (w.due) |x| try m.store(x, zero);
            for (k.next) |x| try m.store(x, zero);
            try m.call(run);
            try m.end(main);
            try m.startable(main, "runPieces", group);
            return text.words;
        }

        /// Until nothing changes any more.  `changed` stays 1 if it never ends.
        fn settling(k: *K, clocks: Id) !Id {
            const m = k.m;
            const id = m.new();
            k.w.begin();
            try m.call(clocks);
            const l = try m.each(try m.number(0), try m.number(1000));
            try m.call(k.w.calculate);
            try m.call(k.w.settle_edges);
            try m.leaveWhen(l, try m.compare(.IEqual, try m.load(k.w.changed), try m.number(0)));
            try m.endLoop(l);
            try m.end(id);
            return id;
        }

        fn runAll(k: *K, inputs: Id, settle: Id, sample: Id, text: Id, keep: Id) !Id {
            const m = k.m;
            const w = k.w;
            const id = m.new();
            w.begin();
            const zero = try m.number(0);
            const one = try m.number(1);
            const n = try m.load(k.n);
            const warm_up = try k.of("warm_up");
            const length = try k.of("length");
            const first = try m.compare(.IEqual, n, zero);
            // Halves of clocks.  The first piece needs none before it counts.
            const from = try m.choose(first, try m.with(.ShiftLeftLogical, warm_up, 1), zero);
            const until = try m.with(.ShiftLeftLogical, try m.u(.IAdd, warm_up, length), 1);
            // The clock where it begins: first_clock + n * length - warm_up, or without the last.
            const skip = try m.wide(.UMulExtended, n, length);
            const begin = try w.cells.add(&.{ try k.of("first_clock"), try k.high("first_clock") }, &skip);
            const here = try w.cells.subtract(begin, &.{ try m.choose(first, zero, warm_up), zero });
            for (k.clock, here) |to, x| try m.store(to, x);
            const cancel = try k.at("cancel", 2);
            const stop = try k.at("stop", 2);
            const watches = try m.compare(.IEqual, try m.with(.BitwiseAnd, n, 1023), zero);

            const l = try m.each(from, until);
            const half = try m.load(l.counter);
            const t = try m.with(.ShiftRightLogical, half, 1);
            const low = try m.compare(.IEqual, try m.with(.BitwiseAnd, half, 1), zero);
            const counts = try m.opposite(try m.compare(.ULessThan, t, warm_up));
            const place = try m.u(.ISub, t, warm_up);
            {
                const x = try m.when(low);
                const begins_ = try m.when(try m.compare(.IEqual, t, warm_up));
                try m.call(keep);
                try m.done(begins_);
                const new = try m.when(try m.opposite(try w.cells.less(&.{ try m.load(k.clock[0]), try m.load(k.clock[1]) }, &.{ try m.load(k.next[0]), try m.load(k.next[1]) }, false)));
                try m.call(inputs);
                try m.done(new);
                try m.done(x);
            }
            // Not all pieces fit on the GPU at once, so some of each wave must look.
            const looks = try m.both(counts, try m.compare(.IEqual, try m.with(.BitwiseAnd, half, 15), try m.with(.BitwiseAnd, try m.with(.ShiftLeftLogical, warm_up, 1), 15)));
            const given_up = try m.local();
            try m.store(given_up, zero);
            {
                const x = try m.when(looks);
                const y = try m.when(watches);
                const z = try m.when(try m.isSet(try m.look(cancel)));
                try m.announce(stop, one);
                try m.done(z);
                try m.done(y);
                try m.store(given_up, try m.look(stop));
                try m.done(x);
            }

            try m.store(w.level, try m.with(.BitwiseAnd, half, 1));
            try m.call(settle);
            const x = try m.whenElse(low);
            {
                const y = try m.when(counts);
                try m.store(k.row_place, place);
                for ([_]Id{ sample, text }) |f| if (f != 0) try m.call(f);
                try m.done(y);
            }
            try m.orElse(x);
            {
                var r = try m.load(k.random);
                r = try m.u(.BitwiseXor, r, try m.with(.ShiftLeftLogical, r, 13));
                r = try m.u(.BitwiseXor, r, try m.with(.ShiftRightLogical, r, 17));
                r = try m.u(.BitwiseXor, r, try m.with(.ShiftLeftLogical, r, 5));
                try m.store(k.random, r);
                for (k.clock, try w.cells.add(&.{ try m.load(k.clock[0]), try m.load(k.clock[1]) }, &.{ one, zero })) |to, y| try m.store(to, y);
            }
            try m.done(x);
            // Only here: if a whole group leaves in the middle, llvmpipe still runs the rest
            // of the loop, for nobody, and reads from address 0.  It does not matter what
            // comes out of a piece that leaves.
            try m.leaveWhen(l, try m.isSet(try m.u(.BitwiseOr, try m.load(given_up), try m.load(w.changed))));
            try m.endLoop(l);

            try m.change(try k.at("failed", 2), 2, n, try m.load(w.changed));
            try m.change(try k.at("random", 2), 2, n, try m.load(k.random));
            try m.end(id);
            return id;
        }
        /// Sets the inputs for this clock, like Run.clock().
        fn setInputs(k: *K) !Id {
            const m = k.m;
            const w = k.w;
            k.row_place = try m.variable(.private, m.u32);
            const id = m.new();
            w.begin();
            const zero = try m.number(0);
            const ones = try m.number(0xffff_ffff);
            const n = try m.load(k.n);
            const levels = try k.at("levels", 2);
            const row_ = try k.row(n, try k.of("input_count"));
            const clock = [2]Id{ try m.load(k.clock[0]), try m.load(k.clock[1]) };
            const Level = struct {
                // A level has 64 bits.
                fn at(q: *K, start_: Id, input: Id) !Id {
                    return q.m.with(.IMul, try q.m.u(.IAdd, start_, try q.m.with(.IMul, input, 32)), 2);
                }
            };
            {
                const list = try k.at("random_inputs", 2);
                const l = try m.each(zero, try k.of("random_count"));
                const i = try Level.at(k, row_, try m.read(list, 2, try m.load(l.counter)));
                try m.change(levels, 2, i, try m.load(k.random));
                try m.change(levels, 2, try m.with(.IAdd, i, 1), zero);
                try m.endLoop(l);
            }
            for (k.next) |x| try m.store(x, ones);
            {
                const list = try k.at("changes", 2);
                const l = try m.each(zero, try k.of("change_count"));
                const from = try m.with(.IMul, try m.load(l.counter), 10);
                var field: [10]Id = undefined;
                for (&field, 0..) |*to, i| to.* = try m.read(list, 2, try m.with(.IAdd, from, @intCast(i)));
                const mask = field[0..2];
                const value = field[2..4];
                const first = field[4..6];
                const last = field[6..8];
                const begun = try m.opposite(try w.cells.less(&clock, first, false));
                const over = try w.cells.less(last, &clock, false);
                const x = try m.when(try m.both(begun, try m.opposite(over)));
                const i = try Level.at(k, row_, field[8]);
                for (0..2) |half| {
                    const p = try m.with(.IAdd, i, @intCast(half));
                    const old = try m.read(levels, 2, p);
                    try m.change(levels, 2, p, try m.u(.BitwiseOr, try m.u(.BitwiseAnd, old, try m.with(.BitwiseXor, mask[half], 0xffff_ffff)), try m.u(.BitwiseAnd, value[half], mask[half])));
                }
                try m.done(x);
                const after = try w.cells.add(last, &.{ try m.number(1), zero });
                for ([_]Number{ first, after }) |next| {
                    const now = [2]Id{ try m.load(k.next[0]), try m.load(k.next[1]) };
                    const sooner = try m.when(try m.both(try w.cells.less(&clock, next, false), try w.cells.less(next, &now, false)));
                    for (k.next, next) |to, y| try m.store(to, y);
                    try m.done(sooner);
                }
                try m.endLoop(l);
            }
            {
                const x = try m.when(try m.isSet(try k.of("random_count")));
                for (k.next, try w.cells.add(&clock, &.{ try m.number(1), zero })) |to, y| try m.store(to, y);
                try m.done(x);
            }
            {
                const list = try k.at("used_inputs", 2);
                const l = try m.each(zero, try k.of("used_count"));
                const input = try m.read(list, 2, try m.load(l.counter));
                const i = try Level.at(k, row_, input);
                const value = [2]Id{ try m.read(levels, 2, i), try m.read(levels, 2, try m.with(.IAdd, i, 1)) };
                for (w.e.inputs, 0..) |*p, number| {
                    const x = try m.when(try m.compare(.IEqual, input, try m.number(@intCast(number))));
                    try w.setPin(p, &value);
                    try m.done(x);
                }
                try m.endLoop(l);
            }
            try m.end(id);
            return id;
        }

        /// Copies the registers and memories to `starts`.
        fn keepStart(k: *K) !Id {
            const m = k.m;
            const id = m.new();
            k.w.begin();
            const n = try m.load(k.n);
            const from = try k.spot("values", n);
            const to = try k.spot("starts", n);
            const places = try k.at("state", 2);
            const l = try m.each(try m.number(0), try k.of("compared"));
            const p = try k.placeOf(places, try m.load(l.counter));
            try k.writePlace(&to, p, try k.readPlace(&from, p));
            try m.endLoop(l);
            try m.end(id);
            return id;
        }

        /// Where the clock `row_place` of this piece is in a table.
        fn rowNow(k: *K) !Id {
            const m = k.m;
            return m.u(.IAdd, try k.row(try m.load(k.n), try k.of("length")), try m.with(.IMul, try m.load(k.row_place), 32));
        }

        fn recordText(k: *K, wanted: *const layout.Wanted) !struct { function: Id, words: u32 } {
            const m = k.m;
            const w = k.w;
            var words: u32 = 0;
            for (wanted.outputs) |i| words += (w.e.outputs[i].value.width + 31) / 32;
            if (words == 0) return .{ .function = 0, .words = 0 };
            const id = m.new();
            w.begin();
            try m.returnWhen(try w.cells.isZero(&.{ try k.of("text"), try k.high("text") }));
            const to = try k.at("text", 2);
            // The row of every clock holds `words` words for each of 32 pieces.
            const n = try m.load(k.n);
            const block = try m.u(.IAdd, try m.u(.IMul, try m.with(.ShiftRightLogical, n, 5), try k.of("length")), try m.load(k.row_place));
            const start_ = try m.u(.IAdd, try m.with(.IMul, block, 32 * words), try m.with(.BitwiseAnd, n, 31));
            var at_: u32 = 0;
            for (wanted.outputs) |i| {
                const o = &w.e.outputs[i].value;
                const x = try w.operand(o);
                for (0..(o.width + 31) / 32) |part| {
                    try m.change(to, 2, try m.with(.IAdd, start_, at_ * 32), x[part]);
                    at_ += 1;
                }
            }
            try m.end(id);
            return .{ .function = id, .words = words };
        }

        /// The same bits as Sample in pieces.zig
        fn recordSample(k: *K, wanted: *const layout.Wanted) !Id {
            const m = k.m;
            const w = k.w;
            const screen = wanted.screen orelse return 0;
            const id = m.new();
            w.begin();
            try m.returnWhen(try w.cells.isZero(&.{ try k.of("samples"), try k.high("samples") }));
            var all = try m.number(0);
            for ([_]board.Pin{ screen.red, screen.green, screen.blue, screen.hsync, screen.vsync }, 0..) |pin, i| {
                const x = try w.operand(&w.e.outputs[pin.port].value);
                var y = try w.cells.bits(x, pin.shift, @min(32, pin.width));
                if (pin.width < 32) y = try m.with(.BitwiseAnd, y, (@as(u32, 1) << @intCast(pin.width)) - 1);
                if (i >= 3) {
                    y = try m.toNumber(try m.isSet(y));
                } else if (pin.width >= 8) {
                    y = try m.with(.ShiftRightLogical, y, pin.width - 8);
                } else {
                    // From 0 to 255
                    const most = (@as(u32, 1) << @intCast(pin.width)) - 1;
                    if (most != 1) {
                        y = try m.get(.UDiv, m.u32, &.{ try m.with(.IAdd, try m.with(.IMul, y, 255), most / 2), try m.number(most) });
                    } else y = try m.with(.IMul, y, 255);
                }
                all = try m.u(.BitwiseOr, all, try m.with(.ShiftLeftLogical, y, if (i < 4) @intCast(8 * i) else 25));
            }
            try m.change(try k.at("samples", 2), 2, try k.rowNow(), all);
            try m.end(id);
            return id;
        }

        // The other two

        /// Marks the pieces that did not begin where the one before ended.
        fn compare(k: *K) !void {
            const m = k.m;
            const id = m.new();
            const n = try m.with(.IAdd, try k.start(), 1);
            try m.returnWhen(try m.opposite(try m.compare(.ULessThan, n, try k.of("count"))));
            const before = try k.spot("values", try m.with(.ISub, n, 1));
            const begun = try k.spot("starts", n);
            const places = try k.at("state", 2);
            const differs = try m.local();
            try m.store(differs, try m.number(0));
            const l = try m.each(try m.number(0), try k.of("compared"));
            const p = try k.placeOf(places, try m.load(l.counter));
            const a = try k.readPlace(&before, p);
            const b = try k.readPlace(&begun, p);
            try m.store(differs, try m.u(.BitwiseOr, try m.u(.BitwiseXor, a[0], b[0]), try m.u(.BitwiseXor, a[1], b[1])));
            try m.leaveWhen(l, try m.isSet(try m.load(differs)));
            try m.endLoop(l);
            const x = try m.when(try m.isSet(try m.load(differs)));
            const failed = try k.at("failed", 2);
            try m.change(failed, 2, n, try m.with(.BitwiseOr, try m.read(failed, 2, n), 2));
            try m.done(x);
            try m.end(id);
            try m.startable(id, "comparePieces", group);
        }

        /// Copies the states of some pieces into `answer`, one after the other: how they
        /// ended, or how they began.  After each state come the levels of the inputs and
        /// the random value.
        fn copy(k: *K) !void {
            const m = k.m;
            const id = m.new();
            const thread = try k.start();
            const zero = try m.number(0);
            const first = try k.parameter(2);
            const step = try k.parameter(3);
            const last = try k.parameter(4);
            const count = try k.parameter(5);
            const starts = try m.isSet(try k.parameter(6));
            const state_count = try k.of("state_count");
            const input_count = try k.of("input_count");
            const each = try m.with(.IAdd, try m.u(.IAdd, state_count, input_count), 1);
            const all = try m.u(.IMul, count, each);
            const places = try k.at("state", 2);
            const answer = try k.at("answer", 2);
            const levels = try k.at("levels", 2);
            const random = try k.at("random", 2);
            const l = try m.each(thread, all);
            {
                const i = try m.load(l.counter);
                const which = try m.get(.UDiv, m.u32, &.{ i, each });
                const word_ = try m.get(.UMod, m.u32, &.{ i, each });
                const wish = try m.u(.IAdd, first, try m.u(.IMul, which, step));
                const n = try m.choose(try m.compare(.ULessThan, wish, last), wish, last);
                const to = try m.with(.IMul, i, 2);
                const more = try m.with(.IAdd, to, 1);
                const x = try m.whenElse(try m.compare(.ULessThan, word_, state_count));
                {
                    const p = try k.placeOf(places, word_);
                    const y = try m.whenElse(starts);
                    {
                        // Of the start, only registers and memories are kept.
                        const z = try m.when(try m.compare(.ULessThan, word_, try k.of("compared")));
                        const v = try k.readPlace(&try k.spot("starts", n), p);
                        try m.change(answer, 2, to, v[0]);
                        try m.change(answer, 2, more, v[1]);
                        try m.done(z);
                    }
                    try m.orElse(y);
                    const v = try k.readPlace(&try k.spot("values", n), p);
                    try m.change(answer, 2, to, v[0]);
                    try m.change(answer, 2, more, v[1]);
                    try m.done(y);
                }
                try m.orElse(x);
                {
                    const y = try m.whenElse(try m.compare(.ULessThan, word_, try m.with(.ISub, each, 1)));
                    const from = try m.with(.IMul, try m.u(.IAdd, try k.row(n, input_count), try m.with(.IMul, try m.u(.ISub, word_, state_count), 32)), 2);
                    try m.change(answer, 2, to, try m.read(levels, 2, from));
                    try m.change(answer, 2, more, try m.read(levels, 2, try m.with(.IAdd, from, 1)));
                    try m.orElse(y);
                    try m.change(answer, 2, to, try m.read(random, 2, n));
                    try m.change(answer, 2, more, zero);
                    try m.done(y);
                }
                try m.done(x);
                // endLoop() adds one more.
                try m.store(l.counter, try m.with(.ISub, try m.u(.IAdd, i, try k.parameter(7)), 1));
            }
            try m.endLoop(l);
            try m.end(id);
            try m.startable(id, "copyPieces", group);
        }
    };
}
