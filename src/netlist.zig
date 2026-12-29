// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Loads a word-level Yosys netlist (write_json) and checks it.
//!
//! A netlist is a list of cells (adders, multiplexers, registers, memories)
//! joined by numbered one-bit nets.  synthesis.zig makes one from VHDL.
const std = @import("std");
const json = std.json;
const loads = @import("loads.zig");
const Allocator = std.mem.Allocator;

/// A net number, or one of the four constants.
pub const Bit = enum(u32) {
    zero = std.math.maxInt(u32) - 3,
    one,
    undefined_value,
    high_z,
    _,

    pub fn isConst(b: Bit) bool {
        return @intFromEnum(b) >= @intFromEnum(Bit.zero);
    }

    pub fn jsonParse(gpa: Allocator, source: anytype, options: json.ParseOptions) !Bit {
        switch (try source.nextAllocMax(gpa, .alloc_if_needed, options.max_value_len.?)) {
            inline .number, .allocated_number => |s| {
                const n = std.fmt.parseInt(u32, s, 10) catch return error.UnexpectedToken;
                if (n >= @intFromEnum(Bit.zero)) return error.Overflow;
                return @enumFromInt(n);
            },
            inline .string, .allocated_string => |s| {
                if (s.len != 1) return error.UnexpectedToken;
                return switch (s[0]) {
                    '0' => .zero,
                    '1' => .one,
                    'x' => .undefined_value,
                    'z' => .high_z,
                    else => error.UnexpectedToken,
                };
            },
            else => return error.UnexpectedToken,
        }
    }
};

/// Every cell type the loader accepts.  Anything else is an error, so that a
/// cell is never silently ignored.
pub const Kind = enum {
    // one bit at a time
    not,
    pos,
    @"and",
    @"or",
    xor,
    xnor,
    mux,
    pmux,
    // many bits to one
    reduce_and,
    reduce_or,
    reduce_xor,
    reduce_xnor,
    reduce_bool,
    logic_not,
    logic_and,
    logic_or,
    // comparison
    eq,
    ne,
    eqx,
    nex,
    lt,
    le,
    gt,
    ge,
    // arithmetic
    neg,
    add,
    sub,
    mul,
    div,
    mod,
    divfloor,
    modfloor,
    // shifts
    shl,
    shr,
    sshl,
    sshr,
    shift,
    shiftx,
    // registers
    dff,
    dffe,
    adff,
    adffe,
    sdff,
    sdffe,
    sdffce,
    aldff,
    aldffe,
    dlatch,
    dffsr,
    dffsre,
    // memory with all its ports
    mem_v2,

    pub fn isRegister(k: Kind) bool {
        return switch (k) {
            .dff, .dffe, .adff, .adffe, .sdff, .sdffe, .sdffce, .aldff, .aldffe, .dffsr, .dffsre => true,
            else => false,
        };
    }
};

pub const Pin = struct { name: []const u8, output: bool, bits: []const Bit };
pub const Param = struct { name: []const u8, value: []const u8 };

pub const Cell = struct {
    name: []const u8,
    kind: Kind,
    pins: []const Pin,
    params: []const Param,
    /// Proven: the old value of this register never matters, see fleeting.zig.
    fleeting: bool = false,

    pub fn pin(c: *const Cell, name: []const u8) []const Bit {
        for (c.pins) |p| if (std.mem.eql(u8, p.name, name)) return p.bits;
        return &.{};
    }

    /// A numeric parameter, or 0 if the cell does not have it.
    pub fn param(c: *const Cell, name: []const u8) u32 {
        for (c.params) |p| if (std.mem.eql(u8, p.name, name)) {
            const digits = p.value[p.value.len -| 32..];
            return std.fmt.parseInt(u32, digits, 2) catch 0;
        };
        return 0;
    }
};

pub const Port = struct { name: []const u8, input: bool, bits: []const Bit };
/// Any named signal of the design, also inside it.
pub const Signal = struct { name: []const u8, bits: []const Bit };

pub const Netlist = struct {
    top: []const u8,
    ports: []const Port,
    cells: []const Cell,
    /// The best name found for every net; empty if it has none.
    names: []const []const u8,
    /// Signals with a name from the VHDL source that still exist.  Synthesis
    /// removes those that nothing uses.
    signals: []const Signal,
    /// What a register output starts with; undefined_value if not given.
    initial: []const Bit,

    pub fn nameOf(n: *const Netlist, b: Bit) []const u8 {
        return if (b.isConst()) "constant" else n.names[@intFromEnum(b)];
    }
};

/// Says what is wrong when load() fails.
pub const Problem = struct {
    text: []const u8 = "",

    fn set(p: *Problem, arena: Allocator, comptime fmt: []const u8, args: anytype) error{ OutOfMemory, BadNetlist } {
        p.text = try std.fmt.allocPrint(arena, fmt, args);
        return error.BadNetlist;
    }
};

// The parts of the JSON file that are used.
const FileCell = struct {
    type: []const u8,
    parameters: json.ArrayHashMap(json.Value) = .{},
    port_directions: json.ArrayHashMap([]const u8) = .{},
    connections: json.ArrayHashMap([]const Bit) = .{},
};
const FilePort = struct { direction: []const u8, bits: []const Bit };
const FileNet = struct {
    hide_name: u1 = 0,
    bits: []const Bit,
    attributes: struct { init: []const u8 = "" } = .{},
};
const FileModule = struct {
    ports: json.ArrayHashMap(FilePort) = .{},
    cells: json.ArrayHashMap(FileCell) = .{},
    netnames: json.ArrayHashMap(FileNet) = .{},
};
const File = struct {
    modules: json.ArrayHashMap(FileModule),
    /// The names of cells, written by fleeting.zig
    tishtrya_fleeting: []const []const u8 = &.{},
};
pub const fleeting_key = "tishtrya_fleeting";

/// Everything returned lives in `arena`.
pub fn load(arena: Allocator, text: []const u8, problem: *Problem) !Netlist {
    const file = json.parseFromSliceLeaky(File, arena, text, .{ .ignore_unknown_fields = true }) catch |e| {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        if (std.mem.startsWith(u8, text, "{\"do\":"))
            return problem.set(arena, "this is a recording, not a design. Play it with: tishtrya serve DESIGN.json < RECORDING.jsonl", .{});
        return problem.set(arena, "not a Yosys JSON netlist ({s})", .{@errorName(e)});
    };
    if (file.modules.map.count() != 1)
        return problem.set(arena, "expected one flat module, found {d}", .{file.modules.map.count()});
    const module = &file.modules.map.values()[0];

    const cells = try arena.alloc(Cell, module.cells.map.count());
    for (cells, module.cells.map.keys(), module.cells.map.values()) |*c, name, *f|
        c.* = try loadCell(arena, name, f, problem);
    for (file.tishtrya_fleeting) |name| {
        const i = module.cells.map.getIndex(name) orelse return problem.set(arena, "there is no register {s}", .{name});
        cells[i].fleeting = true;
    }

    const ports = try arena.alloc(Port, module.ports.map.count());
    for (ports, module.ports.map.keys(), module.ports.map.values()) |*p, name, f| {
        const input = if (std.mem.eql(u8, f.direction, "inout"))
            onlyRead(cells, f.bits)
        else
            std.mem.eql(u8, f.direction, "input");
        if (!input and !std.mem.eql(u8, f.direction, "output") and !std.mem.eql(u8, f.direction, "inout"))
            return problem.set(arena, "port {s}: direction {s} is not supported", .{ name, f.direction });
        p.* = .{ .name = name, .input = input, .bits = f.bits };
    }

    const names = try nameNets(arena, module, ports, cells);
    var netlist: Netlist = .{
        .top = file.modules.map.keys()[0],
        .ports = ports,
        .cells = cells,
        .names = names,
        .signals = &.{},
        .initial = try initialValues(arena, module, names.len, problem),
    };
    try loads.replace(arena, &netlist, problem);
    const driven = try checkDrivers(arena, &netlist, problem);
    netlist.signals = try findSignals(arena, module, driven);
    return netlist;
}

fn loadCell(arena: Allocator, name: []const u8, f: *const FileCell, problem: *Problem) !Cell {
    const kind = if (f.type.len > 1 and f.type[0] == '$') std.meta.stringToEnum(Kind, f.type[1..]) else null;
    if (kind == null) return problem.set(arena, "cell {s}: type {s} is not supported", .{ name, f.type });

    const pins = try arena.alloc(Pin, f.connections.map.count());
    for (pins, f.connections.map.keys(), f.connections.map.values()) |*p, pin_name, bits| {
        const direction = f.port_directions.map.get(pin_name) orelse "missing";
        const output = std.mem.eql(u8, direction, "output");
        if (!output and !std.mem.eql(u8, direction, "input"))
            return problem.set(arena, "cell {s}: pin {s} has direction {s}", .{ name, pin_name, direction });
        p.* = .{ .name = pin_name, .output = output, .bits = bits };
    }

    const params = try arena.alloc(Param, f.parameters.map.count());
    for (params, f.parameters.map.keys(), f.parameters.map.values()) |*p, param_name, value| switch (value) {
        .string => |s| p.* = .{ .name = param_name, .value = s },
        else => return problem.set(arena, "cell {s}: parameter {s} is not a string", .{ name, param_name }),
    };

    const cell: Cell = .{ .name = name, .kind = kind.?, .pins = pins, .params = params };
    try checkWidths(arena, &cell, problem);
    return cell;
}

/// The width parameters must agree with the number of bits connected.
fn checkWidths(arena: Allocator, c: *const Cell, problem: *Problem) !void {
    const expect = struct {
        fn f(a: Allocator, cell: *const Cell, pin: []const u8, width: u64, p: *Problem) !void {
            const got = cell.pin(pin).len;
            if (got != width)
                return p.set(a, "cell {s}: pin {s} has {d} bits, expected {d}", .{ cell.name, pin, got, width });
        }
    }.f;
    const width: u64 = c.param("WIDTH");
    if (c.kind == .mem_v2) {
        const reads: u64 = c.param("RD_PORTS");
        const writes: u64 = c.param("WR_PORTS");
        const address: u64 = c.param("ABITS");
        try expect(arena, c, "RD_ADDR", reads * address, problem);
        try expect(arena, c, "RD_DATA", reads * width, problem);
        try expect(arena, c, "WR_ADDR", writes * address, problem);
        try expect(arena, c, "WR_DATA", writes * width, problem);
        try expect(arena, c, "WR_EN", writes * width, problem);
        // synthesis.zig keeps read registers outside the memory.
        for (c.params) |p| if (std.mem.eql(u8, p.name, "RD_CLK_ENABLE") and std.mem.indexOfScalar(u8, p.value, '1') != null)
            return problem.set(arena, "cell {s}: clocked read ports are not supported", .{c.name});
    } else if (c.kind == .dlatch) {
        try expect(arena, c, "EN", 1, problem);
        try expect(arena, c, "D", width, problem);
        try expect(arena, c, "Q", width, problem);
    } else if (c.kind.isRegister()) {
        try expect(arena, c, "CLK", 1, problem);
        try expect(arena, c, "D", width, problem);
        try expect(arena, c, "Q", width, problem);
    } else if (c.kind == .mux or c.kind == .pmux) {
        const selects: u64 = if (c.kind == .mux) 1 else c.param("S_WIDTH");
        try expect(arena, c, "S", selects, problem);
        try expect(arena, c, "A", width, problem);
        try expect(arena, c, "B", width * selects, problem);
        try expect(arena, c, "Y", width, problem);
    } else {
        try expect(arena, c, "A", c.param("A_WIDTH"), problem);
        try expect(arena, c, "B", c.param("B_WIDTH"), problem);
        try expect(arena, c, "Y", c.param("Y_WIDTH"), problem);
    }
}

/// A two-way port that the design never drives is an input.  One it does not use
/// at all has constant bits and is an output.
fn onlyRead(cells: []const Cell, bits: []const Bit) bool {
    for (bits) |b| {
        if (b.isConst()) return false;
        for (cells) |c| for (c.pins) |p| {
            if (p.output and std.mem.indexOfScalar(Bit, p.bits, b) != null) return false;
        };
    }
    return true;
}

/// Every net in use must be driven by exactly one input port or cell.
/// Returns which nets have a driver.
fn checkDrivers(arena: Allocator, n: *const Netlist, problem: *Problem) ![]const bool {
    const driven = try arena.alloc(bool, n.names.len);
    @memset(driven, false);
    for (n.ports) |p| if (p.input) try drive(arena, n, driven, p.bits, p.name, problem);
    for (n.cells) |c| for (c.pins) |p| if (p.output) try drive(arena, n, driven, p.bits, c.name, problem);
    for (n.ports) |p| if (!p.input) try checkUse(arena, n, driven, p.bits, p.name, problem);
    for (n.cells) |c| for (c.pins) |p| if (!p.output) try checkUse(arena, n, driven, p.bits, c.name, problem);
    return driven;
}

fn findSignals(arena: Allocator, module: *const FileModule, driven: []const bool) ![]const Signal {
    var list: std.ArrayList(Signal) = .empty;
    next: for (module.netnames.map.keys(), module.netnames.map.values()) |name, net| {
        if (net.hide_name != 0 or isGenerated(name)) continue;
        for (net.bits) |b| if (!b.isConst() and (@intFromEnum(b) >= driven.len or !driven[@intFromEnum(b)])) continue :next;
        try list.append(arena, .{ .name = name, .bits = net.bits });
    }
    return list.items;
}

fn drive(arena: Allocator, n: *const Netlist, driven: []bool, bits: []const Bit, by: []const u8, problem: *Problem) !void {
    for (bits) |b| {
        if (b.isConst()) return problem.set(arena, "{s} drives a constant", .{by});
        if (driven[@intFromEnum(b)])
            return problem.set(arena, "net {d} ({s}) has two drivers, one is {s}", .{ @intFromEnum(b), n.nameOf(b), by });
        driven[@intFromEnum(b)] = true;
    }
}

fn checkUse(arena: Allocator, n: *const Netlist, driven: []const bool, bits: []const Bit, by: []const u8, problem: *Problem) !void {
    for (bits) |b| if (!b.isConst() and !driven[@intFromEnum(b)])
        return problem.set(arena, "net {d} ({s}) is used by {s} but nothing drives it", .{ @intFromEnum(b), n.nameOf(b), by });
}

fn nameNets(arena: Allocator, module: *const FileModule, ports: []const Port, cells: []const Cell) ![]const []const u8 {
    var count: usize = 0;
    for (ports) |p| for (p.bits) |b| if (!b.isConst()) {
        count = @max(count, @intFromEnum(b) + 1);
    };
    for (cells) |c| for (c.pins) |p| for (p.bits) |b| if (!b.isConst()) {
        count = @max(count, @intFromEnum(b) + 1);
    };
    const names = try arena.alloc([]const u8, count);
    @memset(names, "");
    for (module.netnames.map.keys(), module.netnames.map.values()) |name, net| {
        if (net.hide_name != 0) continue;
        for (net.bits) |b| if (!b.isConst() and @intFromEnum(b) < count) {
            const best = &names[@intFromEnum(b)];
            if (best.len == 0 or nameRank(name) < nameRank(best.*)) best.* = name;
        };
    }
    return names;
}

fn initialValues(arena: Allocator, module: *const FileModule, count: usize, problem: *Problem) ![]const Bit {
    const initial = try arena.alloc(Bit, count);
    @memset(initial, .undefined_value);
    for (module.netnames.map.keys(), module.netnames.map.values()) |name, net| {
        const text = net.attributes.init;
        if (text.len == 0) continue;
        if (text.len != net.bits.len)
            return problem.set(arena, "net {s}: start value has {d} bits, expected {d}", .{ name, text.len, net.bits.len });
        // the text has the highest bit first
        for (net.bits, 0..) |b, i| {
            if (b.isConst() or @intFromEnum(b) >= count) continue;
            const value: Bit = switch (text[text.len - 1 - i]) {
                '0' => .zero,
                '1' => .one,
                else => continue,
            };
            const old = &initial[@intFromEnum(b)];
            if (old.* != .undefined_value and old.* != value)
                return problem.set(arena, "net {s}: two different start values", .{name});
            old.* = value;
        }
    }
    return initial;
}

/// Lower is better: names from the VHDL source before GHDL's own n123, then
/// short before long.
fn nameRank(name: []const u8) usize {
    return name.len + @as(usize, if (isGenerated(name)) 1 << 20 else 0);
}

/// GHDL calls what has no name in the VHDL n123, n123_o or n123_q.
fn isGenerated(name: []const u8) bool {
    var last = name[if (std.mem.lastIndexOfScalar(u8, name, '.')) |i| i + 1 else 0..];
    for ([_][]const u8{ "_o", "_q" }) |end| if (std.mem.endsWith(u8, last, end)) {
        last = last[0 .. last.len - 2];
        break;
    };
    return last.len > 1 and last[0] == 'n' and std.mem.indexOfNone(u8, last[1..], "0123456789") == null;
}

fn testLoad(cells: []const u8, expected_problem: ?[]const u8) !void {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try std.fmt.allocPrint(arena,
        \\{{"modules": {{"top": {{
        \\  "ports": {{"a": {{"direction": "input", "bits": [2, 3]}}, "y": {{"direction": "output", "bits": [4, "0"]}}}},
        \\  "cells": {{{s}}},
        \\  "netnames": {{"n7": {{"bits": [4]}}, "result": {{"bits": [4, 3], "attributes": {{"init": "01", "src": "a.vhd:1"}}}}}}
        \\}}}}}}
    , .{cells});
    var problem: Problem = .{};
    const n = load(arena, text, &problem) catch |e| {
        const want = expected_problem orelse {
            std.debug.print("{s}\n", .{problem.text});
            return e;
        };
        if (std.mem.indexOf(u8, problem.text, want) == null) {
            std.debug.print("got: {s}\n", .{problem.text});
            return error.WrongProblem;
        }
        return;
    };
    try std.testing.expect(expected_problem == null);
    try std.testing.expectEqualStrings("result", n.nameOf(@enumFromInt(4)));
    try std.testing.expectEqual(1, n.signals.len);
    try std.testing.expectEqualStrings("result", n.signals[0].name);
    try std.testing.expectEqual(Bit.zero, n.ports[1].bits[1]);
    try std.testing.expectEqualSlices(Bit, &.{ .undefined_value, .undefined_value, .undefined_value, .zero, .one }, n.initial);
}

inline fn testCell(comptime name: []const u8, comptime kind: []const u8, comptime a_width: []const u8, comptime a: []const u8, comptime y: []const u8) []const u8 {
    return comptime "\"" ++ name ++ "\": {\"type\": \"" ++ kind ++ "\", \"parameters\": {\"A_WIDTH\": \"" ++ a_width ++
        "\", \"Y_WIDTH\": \"1\"}, \"port_directions\": {\"A\": \"input\", \"Y\": \"output\"}, " ++
        "\"connections\": {\"A\": [" ++ a ++ "], \"Y\": [" ++ y ++ "]}}";
}

test "names that GHDL makes" {
    for ([_][]const u8{ "n1", "u_a.n12", "n2_o", "c.n15_q" }) |x| try std.testing.expect(isGenerated(x));
    for ([_][]const u8{ "n", "n_o", "n1_dx", "next", "n1.x", "c_number", "count_q" }) |x| try std.testing.expect(!isGenerated(x));
}
test "loads a good netlist" {
    try testLoad(testCell("g", "$reduce_and", "10", "2, 3", "4"), null);
}
test "rejects bad netlists" {
    try testLoad(testCell("g", "$mystery", "10", "2, 3", "4"), "type $mystery is not supported");
    try testLoad(testCell("g", "$reduce_and", "11", "2, 3", "4"), "pin A has 2 bits, expected 3");
    try testLoad(testCell("g", "$reduce_and", "10", "2, 9", "4"), "nothing drives it");
    try testLoad(comptime testCell("g", "$reduce_and", "10", "2, 3", "4") ++ "," ++ testCell("h", "$reduce_or", "10", "2, 3", "4"), "two drivers");
    try testLoad(testCell("g", "$reduce_and", "10", "2, 3", "3"), "two drivers");
}
