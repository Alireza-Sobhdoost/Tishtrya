// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Finds out how a netlist could be split between CPU and GPU.
//!
//! The design is divided in two:
//!   feedback      everything that some register needs, directly or not, to
//!                 calculate its own next value.  Clock 10 needs clock 9.
//!   feed-forward  the rest.  Nothing in the design ever waits for it, so it
//!                 can be calculated later, many clocks at a time.
//!
//! Dependencies are followed cell by cell, not bit by bit inside a cell.  That
//! can only make the feedback part too big, never too small.
const std = @import("std");
const Allocator = std.mem.Allocator;
const nl = @import("netlist.zig");
const Netlist = nl.Netlist;
const Cell = nl.Cell;
const Bit = nl.Bit;

pub const Part = enum { feedback, feed_forward };

/// One step of the simulation: a cell, or one port side of a memory.
pub const Node = struct {
    cell: u32,
    role: enum { logic, register, memory_write, memory_read },
    port: u32 = 0,
    part: Part = .feed_forward,
    /// Position among the steps between two clocks: 1 needs only registers and
    /// inputs, 2 needs level 1, and so on.  0 for registers.
    level: u32 = 0,

    fn isClocked(n: Node) bool {
        return n.role == .register or n.role == .memory_write;
    }
};

/// Rough FPGA size of one cell.  Cells are counted one by one, but a real tool
/// packs several into one LUT, so the LUT count is too high.  Use it to compare
/// parts, not to see whether a design fits.
pub const Cost = struct {
    luts: u64 = 0,
    dsps: u64 = 0,

    fn of(c: *const Cell) Cost {
        const a: u64 = c.pin("A").len;
        const b: u64 = c.pin("B").len;
        const y: u64 = c.pin("Y").len;
        const widest = @max(a, b);
        const with_constant = allConst(c.pin("A")) or allConst(c.pin("B"));
        return switch (c.kind) {
            .not, .pos => .{}, // absorbed by the next LUT
            .@"and", .@"or", .xor, .xnor, .mux => .{ .luts = y },
            .pmux => .{ .luts = y * c.pin("S").len },
            .reduce_and, .reduce_or, .reduce_xor, .reduce_xnor, .reduce_bool, .logic_not => .{ .luts = (a + 1) / 3 },
            .logic_and, .logic_or => .{ .luts = (a + b + 1) / 3 },
            .eq, .ne, .eqx, .nex => .{ .luts = if (with_constant) (widest + 1) / 3 else (2 * widest + 1) / 3 },
            .lt, .le, .gt, .ge => .{ .luts = if (with_constant) (widest + 1) / 3 else widest },
            .neg, .add, .sub => .{ .luts = y },
            // one DSP block multiplies 18 x 18 bits
            .mul => .{ .dsps = ((a + 17) / 18) * ((b + 17) / 18) },
            .div, .mod, .divfloor, .modfloor => .{ .luts = a * (b + 1) },
            .shl, .shr, .sshl, .sshr, .shift, .shiftx => .{ .luts = @max(a, y) * @min(b, 6) },
            else => .{},
        };
    }
};

fn allConst(bits: []const Bit) bool {
    for (bits) |b| if (!b.isConst()) return false;
    return true;
}

pub const PartReport = struct {
    steps: u32 = 0,
    luts: u64 = 0,
    dsps: u64 = 0,
    register_bits: u64 = 0,
    ram_bits: u64 = 0,
    rom_bits: u64 = 0,
    /// Steps on each level, counted inside this part.
    levels: []u32 = &.{},

    pub fn widest(p: *const PartReport) u32 {
        return if (p.levels.len == 0) 0 else std.mem.max(u32, p.levels);
    }
    pub fn average(p: *const PartReport) f64 {
        var sum: u64 = 0;
        for (p.levels) |n| sum += n;
        return if (p.levels.len == 0) 0 else @as(f64, @floatFromInt(sum)) / @as(f64, @floatFromInt(p.levels.len));
    }
};

pub const Signal = struct { name: []const u8, bits: u32 };
pub const Clock = struct { name: []const u8, registers: u32, from_input: bool };
pub const Output = struct { name: []const u8, bits: u32, feed_forward: Cost, depth: u32 };

pub const Analysis = struct {
    nodes: []const Node,
    /// The unclocked nodes, each one after everything it needs.
    order: []const u32,
    parts: std.EnumArray(Part, PartReport),
    depth: u32,
    /// Values the feed-forward part needs from the feedback part every clock.
    crossing: []const Signal,
    crossing_bits: u32,
    clocks: []const Clock,
    outputs: []const Output,
};

const none = std.math.maxInt(u32);

const Graph = struct {
    nodes: []Node,
    driver: []u32, // node driving each net, or none for input ports
    inputs: []const []const u32, // nodes each node needs, without repeats
};

pub fn analyse(arena: Allocator, n: *const Netlist, problem: *nl.Problem) !Analysis {
    const g = try buildGraph(arena, n);
    const order = try levelize(arena, n, &g, problem);
    try findFeedback(arena, &g);

    var depth: u32 = 0;
    for (g.nodes) |node| depth = @max(depth, node.level);
    const crossing = try findCrossing(arena, n, &g);
    var crossing_bits: u32 = 0;
    for (crossing) |s| crossing_bits += s.bits;
    return .{
        .nodes = g.nodes,
        .order = order,
        .parts = try measureParts(arena, n, &g, order),
        .depth = depth,
        .crossing = crossing,
        .crossing_bits = crossing_bits,
        .clocks = try findClocks(arena, n, &g),
        .outputs = try measureOutputs(arena, n, &g),
    };
}

/// The nets a node reads.  Write-only pins of a memory belong to its write
/// node, addresses to its read nodes.
fn forInputs(n: *const Netlist, node: Node, context: anytype) !void {
    const c = &n.cells[node.cell];
    switch (node.role) {
        .logic, .register => for (c.pins) |p| {
            if (!p.output) try context.visit(p.bits);
        },
        .memory_write => for ([_][]const u8{ "WR_CLK", "WR_EN", "WR_ADDR", "WR_DATA" }) |name| {
            try context.visit(c.pin(name));
        },
        .memory_read => {
            const w = c.param("ABITS");
            try context.visit(c.pin("RD_ADDR")[node.port * w ..][0..w]);
        },
    }
}

fn buildGraph(arena: Allocator, n: *const Netlist) !Graph {
    var nodes: std.ArrayList(Node) = .empty;
    const driver = try arena.alloc(u32, n.names.len);
    @memset(driver, none);
    // The node that writes each memory, for its read nodes.
    const writer = try arena.alloc(u32, n.cells.len);
    @memset(writer, none);

    for (n.cells, 0..) |*c, i| {
        const cell: u32 = @intCast(i);
        if (c.kind == .mem_v2) {
            if (c.param("WR_PORTS") != 0) {
                writer[i] = @intCast(nodes.items.len);
                try nodes.append(arena, .{ .cell = cell, .role = .memory_write });
            }
            const w = c.param("WIDTH");
            for (0..c.param("RD_PORTS")) |port| {
                for (c.pin("RD_DATA")[port * w ..][0..w]) |b| driver[@intFromEnum(b)] = @intCast(nodes.items.len);
                try nodes.append(arena, .{ .cell = cell, .role = .memory_read, .port = @intCast(port) });
            }
            continue;
        }
        for (c.pins) |p| if (p.output) {
            for (p.bits) |b| driver[@intFromEnum(b)] = @intCast(nodes.items.len);
        };
        try nodes.append(arena, .{ .cell = cell, .role = if (c.kind.isRegister()) .register else .logic });
    }

    const Collector = struct {
        arena: Allocator,
        driver: []const u32,
        seen: []u32,
        node: u32 = 0,
        list: std.ArrayList(u32) = .empty,

        fn add(s: *@This(), from: u32) !void {
            if (from == none or s.seen[from] == s.node) return;
            s.seen[from] = s.node;
            try s.list.append(s.arena, from);
        }
        fn visit(s: *@This(), bits: []const Bit) !void {
            for (bits) |b| if (!b.isConst()) try s.add(s.driver[@intFromEnum(b)]);
        }
    };
    var collector: Collector = .{ .arena = arena, .driver = driver, .seen = try arena.alloc(u32, nodes.items.len) };
    @memset(collector.seen, none);
    const inputs = try arena.alloc([]const u32, nodes.items.len);
    for (nodes.items, inputs, 0..) |node, *in, i| {
        collector.node = @intCast(i);
        try forInputs(n, node, &collector);
        if (node.role == .memory_read) try collector.add(writer[node.cell]);
        in.* = try collector.list.toOwnedSlice(arena);
    }
    return .{ .nodes = nodes.items, .driver = driver, .inputs = inputs };
}

/// Sets every level and returns the unclocked nodes in an order in which each
/// one comes after everything it needs.
fn levelize(arena: Allocator, n: *const Netlist, g: *const Graph, problem: *nl.Problem) ![]const u32 {
    const waiting = try arena.alloc(u32, g.nodes.len);
    @memset(waiting, 0);
    var total: usize = 0;
    for (g.nodes, g.inputs, waiting) |node, in, *w| {
        if (node.isClocked()) continue;
        total += 1;
        for (in) |from| w.* += @intFromBool(!g.nodes[from].isClocked());
    }
    const users = try reverse(arena, g.inputs);
    var order: std.ArrayList(u32) = try .initCapacity(arena, total);
    for (g.nodes, waiting, 0..) |*node, w, i| if (!node.isClocked() and w == 0) {
        node.level = 1;
        order.appendAssumeCapacity(@intCast(i));
    };
    var next: usize = 0;
    while (next < order.items.len) : (next += 1) {
        const from = order.items[next];
        for (users[from]) |to| {
            const node = &g.nodes[to];
            if (node.isClocked()) continue;
            node.level = @max(node.level, g.nodes[from].level + 1);
            waiting[to] -= 1;
            if (waiting[to] == 0) order.appendAssumeCapacity(to);
        }
    }
    if (order.items.len != total) {
        for (g.nodes, waiting) |node, w| if (w != 0) {
            const c = &n.cells[node.cell];
            const y = c.pin("Y");
            problem.text = try std.fmt.allocPrint(arena, "logic loop without a register, at or after {s} ({s})", .{
                c.name, if (y.len != 0) n.nameOf(y[0]) else "memory",
            });
            return error.BadNetlist;
        };
        unreachable;
    }
    return order.items;
}

fn reverse(arena: Allocator, inputs: []const []const u32) ![]const []const u32 {
    const count = try arena.alloc(u32, inputs.len);
    @memset(count, 0);
    for (inputs) |in| for (in) |from| {
        count[from] += 1;
    };
    const users = try arena.alloc([]u32, inputs.len);
    for (users, count) |*u, *c| {
        u.* = try arena.alloc(u32, c.*);
        c.* = 0;
    }
    for (inputs, 0..) |in, to| for (in) |from| {
        users[from][count[from]] = @intCast(to);
        count[from] += 1;
    };
    const result = try arena.alloc([]const u32, inputs.len);
    for (result, users) |*r, u| r.* = u;
    return result;
}

/// Removes nodes that no remaining node uses, again and again.  What cannot be
/// removed is on a loop or needed by one: the feedback part.
fn findFeedback(arena: Allocator, g: *const Graph) !void {
    const users = try arena.alloc(u32, g.nodes.len);
    @memset(users, 0);
    for (g.inputs) |in| for (in) |from| {
        users[from] += 1;
    };
    var work: std.ArrayList(u32) = .empty;
    for (g.nodes, users, 0..) |*node, u, i| {
        node.part = .feedback;
        if (u == 0) try work.append(arena, @intCast(i));
    }
    while (work.pop()) |i| {
        g.nodes[i].part = .feed_forward;
        for (g.inputs[i]) |from| {
            users[from] -= 1;
            if (users[from] == 0) try work.append(arena, from);
        }
    }
}

fn measureParts(arena: Allocator, n: *const Netlist, g: *const Graph, order: []const u32) !std.EnumArray(Part, PartReport) {
    var parts: std.EnumArray(Part, PartReport) = .initFill(.{});
    for (g.nodes) |node| {
        const p = parts.getPtr(node.part);
        const c = &n.cells[node.cell];
        const memory_bits = @as(u64, c.param("WIDTH")) * c.param("SIZE");
        switch (node.role) {
            .register => p.register_bits += c.pin("Q").len,
            .memory_write => p.ram_bits += memory_bits,
            .memory_read => {
                p.steps += 1;
                if (node.port == 0 and c.param("WR_PORTS") == 0) p.rom_bits += memory_bits;
            },
            .logic => {
                p.steps += 1;
                const cost: Cost = .of(c);
                p.luts += cost.luts;
                p.dsps += cost.dsps;
            },
        }
    }
    // Levels inside each part: values from the other part are already there.
    const level = try arena.alloc(u32, g.nodes.len);
    @memset(level, 0);
    var histogram: std.EnumArray(Part, std.ArrayList(u32)) = .initFill(.empty);
    for (order) |i| {
        const part = g.nodes[i].part;
        for (g.inputs[i]) |from| if (g.nodes[from].part == part) {
            level[i] = @max(level[i], level[from]);
        };
        level[i] += 1;
        const h = histogram.getPtr(part);
        if (h.items.len < level[i]) try h.append(arena, 0);
        h.items[level[i] - 1] += 1;
    }
    for (std.enums.values(Part)) |part| parts.getPtr(part).levels = histogram.getPtr(part).items;
    return parts;
}

fn findCrossing(arena: Allocator, n: *const Netlist, g: *const Graph) ![]const Signal {
    const Collector = struct {
        arena: Allocator,
        n: *const Netlist,
        g: *const Graph,
        seen: []bool,
        signals: std.StringArrayHashMapUnmanaged(u32) = .empty,

        fn visit(s: *@This(), bits: []const Bit) !void {
            for (bits) |b| {
                if (b.isConst() or s.seen[@intFromEnum(b)]) continue;
                s.seen[@intFromEnum(b)] = true;
                const from = s.g.driver[@intFromEnum(b)];
                if (from == none or s.g.nodes[from].part != .feedback) continue;
                const entry = try s.signals.getOrPutValue(s.arena, s.n.nameOf(b), 0);
                entry.value_ptr.* += 1;
            }
        }
    };
    var collector: Collector = .{ .arena = arena, .n = n, .g = g, .seen = try arena.alloc(bool, n.names.len) };
    @memset(collector.seen, false);
    for (g.nodes) |node| if (node.part == .feed_forward) try forInputs(n, node, &collector);

    const signals = try arena.alloc(Signal, collector.signals.count());
    for (signals, collector.signals.keys(), collector.signals.values()) |*s, name, bits| s.* = .{ .name = name, .bits = bits };
    std.mem.sort(Signal, signals, {}, struct {
        fn wider(_: void, a: Signal, b: Signal) bool {
            return a.bits > b.bits;
        }
    }.wider);
    return signals;
}

fn findClocks(arena: Allocator, n: *const Netlist, g: *const Graph) ![]const Clock {
    var clocks: std.AutoArrayHashMapUnmanaged(Bit, u32) = .empty;
    for (g.nodes) |node| if (node.isClocked()) {
        const pin = n.cells[node.cell].pin(if (node.role == .register) "CLK" else "WR_CLK");
        for (pin, 0..) |b, i| {
            // A clock that never moves: see latches in loads.zig.
            if (b.isConst()) continue;
            if (std.mem.indexOfScalar(Bit, pin[0..i], b) != null) continue;
            (try clocks.getOrPutValue(arena, b, 0)).value_ptr.* += 1;
        }
    };
    const result = try arena.alloc(Clock, clocks.count());
    for (result, clocks.keys(), clocks.values()) |*r, b, registers| r.* = .{
        .name = n.nameOf(b),
        .registers = registers,
        .from_input = !b.isConst() and g.driver[@intFromEnum(b)] == none,
    };
    return result;
}

/// How much feed-forward work each output port needs.
fn measureOutputs(arena: Allocator, n: *const Netlist, g: *const Graph) ![]const Output {
    var outputs: std.ArrayList(Output) = .empty;
    const seen = try arena.alloc(bool, g.nodes.len);
    var work: std.ArrayList(u32) = .empty;
    for (n.ports) |p| {
        if (p.input) continue;
        var out: Output = .{ .name = p.name, .bits = @intCast(p.bits.len), .feed_forward = .{}, .depth = 0 };
        @memset(seen, false);
        for (p.bits) |b| if (!b.isConst() and g.driver[@intFromEnum(b)] != none)
            try work.append(arena, g.driver[@intFromEnum(b)]);
        while (work.pop()) |i| {
            if (seen[i]) continue;
            seen[i] = true;
            const node = g.nodes[i];
            out.depth = @max(out.depth, node.level);
            if (node.role == .logic and node.part == .feed_forward) {
                const cost: Cost = .of(&n.cells[node.cell]);
                out.feed_forward.luts += cost.luts;
                out.feed_forward.dsps += cost.dsps;
            }
            try work.appendSlice(arena, g.inputs[i]);
        }
        try outputs.append(arena, out);
    }
    return outputs.items;
}

// Test netlists are built from one kind of cell and registers.
const TestCell = struct { kind: nl.Kind, in: []const u32, out: u32 };

fn testAnalyse(arena: Allocator, cells: []const TestCell, problem: *nl.Problem) !Analysis {
    const bits = struct {
        fn f(a: Allocator, numbers: []const u32) ![]const Bit {
            const list = try a.alloc(Bit, numbers.len);
            for (list, numbers) |*b, number| b.* = @enumFromInt(number);
            return list;
        }
    }.f;
    const list = try arena.alloc(Cell, cells.len);
    for (list, cells) |*c, t| {
        const register = t.kind.isRegister();
        const pins = try arena.alloc(nl.Pin, if (register) 3 else 2);
        pins[0] = .{ .name = if (register) "D" else "A", .output = false, .bits = try bits(arena, t.in) };
        pins[1] = .{ .name = if (register) "Q" else "Y", .output = true, .bits = try bits(arena, &.{t.out}) };
        if (register) pins[2] = .{ .name = "CLK", .output = false, .bits = try bits(arena, &.{0}) };
        c.* = .{ .name = "cell", .kind = t.kind, .pins = pins, .params = &.{} };
    }
    const names = try arena.alloc([]const u8, 16);
    @memset(names, "net");
    const n: Netlist = .{
        .signals = &.{},
        .top = "top",
        .ports = &.{.{ .name = "clk", .input = true, .bits = try bits(arena, &.{0}) }},
        .cells = list,
        .names = names,
        .initial = &.{},
    };
    return analyse(arena, &n, problem);
}

test "a counter is feedback, what only reads it is feed-forward" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    var problem: nl.Problem = .{};
    const a = try testAnalyse(state.allocator(), &.{
        .{ .kind = .not, .in = &.{1}, .out = 2 }, // next value
        .{ .kind = .dff, .in = &.{2}, .out = 1 }, // counter
        .{ .kind = .not, .in = &.{4}, .out = 3 }, // needed by the counter's loop below
        .{ .kind = .dff, .in = &.{5}, .out = 4 },
        .{ .kind = .@"and", .in = &.{ 3, 6 }, .out = 5 },
        .{ .kind = .dff, .in = &.{0}, .out = 6 }, // no loop, but the loop needs it
        .{ .kind = .xor, .in = &.{ 1, 4 }, .out = 7 }, // picture
        .{ .kind = .dff, .in = &.{7}, .out = 8 },
        .{ .kind = .not, .in = &.{8}, .out = 9 },
    }, &problem);
    const F = Part.feedback;
    const O = Part.feed_forward;
    for (a.nodes, [_]Part{ F, F, F, F, F, F, O, O, O }) |node, want| try std.testing.expectEqual(want, node.part);
    for (a.nodes, [_]u32{ 1, 0, 1, 0, 2, 0, 1, 0, 1 }) |node, want| try std.testing.expectEqual(want, node.level);
    try std.testing.expectEqual(2, a.crossing_bits);
    try std.testing.expect(a.clocks.len == 1 and a.clocks[0].from_input);
}

test "a loop without a register is an error" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    var problem: nl.Problem = .{};
    try std.testing.expectError(error.BadNetlist, testAnalyse(state.allocator(), &.{
        .{ .kind = .not, .in = &.{1}, .out = 2 },
        .{ .kind = .not, .in = &.{2}, .out = 1 },
    }, &problem));
    try std.testing.expect(std.mem.startsWith(u8, problem.text, "logic loop"));
}
