//! Reads board files and connects a board to a design.
//!
//! A board file in boards/ describes one real or made-up board: its clocks,
//! buttons, lights and screen, with the names that its maker gave the pins.  It
//! knows nothing about any design.  A design that uses the same names is connected
//! by itself; upper and lower case are the same, as in VHDL.  For other names a
//! pins file says which port belongs to which pin of the board.
//!
//! Both are in ZON, Zig's own data format.  Pins and ports are written as
//! "VGA_HS", "KEY[0]" or "q[15:12]", with the bits counted from 0 at the right.
const std = @import("std");
const nl = @import("netlist.zig");
const Engine = @import("engine.zig").Engine;
const Allocator = std.mem.Allocator;

/// The level at which something is on, pressed or lit.
pub const Active = enum { low, high };

/// What a board file can contain.
pub const File = struct {
    name: []const u8,
    clocks: []const Clock,
    reset: ?Reset = null,
    buttons: []const Named = &.{},
    switches: []const Named = &.{},
    leds: []const Named = &.{},
    /// Seven-segment digits.  Bit 0 is segment a (top), bit 6 is g (middle), an
    /// eighth bit is the point.
    digits: []const Named = &.{},
    screen: ?Monitor = null,

    pub const Clock = struct { pin: []const u8, hz: u64 };
    /// Active during the first `clocks` clocks.
    pub const Reset = struct { pin: []const u8, active: Active = .high, clocks: u64 = 4 };
    pub const Named = struct { name: []const u8, pin: []const u8, active: Active = .high };
    pub const Monitor = struct { hsync: []const u8, vsync: []const u8, red: []const u8, green: []const u8, blue: []const u8 };
};

/// What a pins file contains: a list of these.
pub const Connection = struct { board: []const u8, design: []const u8 };

/// Some neighbouring bits of an input or output of the engine.
pub const Pin = struct {
    port: u32,
    shift: u6,
    width: u32,

    pub fn mask(p: Pin) u64 {
        const ones = if (p.width == 64) ~@as(u64, 0) else (@as(u64, 1) << @intCast(p.width)) - 1;
        return ones << p.shift;
    }
};

pub const Part = struct {
    name: []const u8,
    pin: Pin,
    active: Active,

    /// The bits of the port when it is on or off.
    pub fn bits(p: *const Part, on: bool) u64 {
        return if (on == (p.active == .high)) p.pin.mask() else 0;
    }
};

pub const Screen = struct { hsync: Pin, vsync: Pin, red: Pin, green: Pin, blue: Pin };

/// A board, connected to a design.  It contains only what the design uses.
pub const Board = struct {
    name: []const u8,
    clocks: []const u32,
    hz: u64,
    reset: ?Part,
    reset_clocks: u64,
    buttons: []const Part,
    switches: []const Part,
    leds: []const Part,
    digits: []const Part,
    screen: ?Screen,
    /// Names of the parts that the design does not use.
    missing: []const []const u8,
    /// Input bits of the design that are not on the board.  They stay 0.
    unused: []const Pin,

    /// A button or switch.
    pub fn findControl(b: *const Board, name: []const u8) ?*const Part {
        for ([_][]const Part{ b.buttons, b.switches }) |list|
            for (list) |*p| if (same(p.name, name)) return p;
        return null;
    }
};

/// Without a pins file, `pins` is null.
pub fn read(io: std.Io, arena: Allocator, path: []const u8, pins: ?[]const u8, e: *const Engine, problem: *nl.Problem) !Board {
    const file = try readZon(File, io, arena, path, problem);
    const connections = if (pins) |p| try readZon([]const Connection, io, arena, p, problem) else &.{};
    return connect(arena, &file, connections, e, problem);
}

fn readZon(T: type, io: std.Io, arena: Allocator, path: []const u8, problem: *nl.Problem) !T {
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 20)) catch |err| {
        problem.text = try std.fmt.allocPrint(arena, "cannot read {s}: {s}", .{ path, @errorName(err) });
        return error.BadNetlist;
    };
    return parse(T, arena, text, problem) catch |err| {
        if (err == error.BadNetlist) problem.text = try std.fmt.allocPrint(arena, "{s}:{s}", .{ path, problem.text });
        return err;
    };
}

fn parse(T: type, arena: Allocator, text: []const u8, problem: *nl.Problem) !T {
    @setEvalBranchQuota(10000);
    var diagnostics: std.zon.parse.Diagnostics = .{};
    return std.zon.parse.fromSliceAlloc(T, arena, try arena.dupeZ(u8, text), &diagnostics, .{ .free_on_error = false }) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.ParseZon => {
            const all = try std.fmt.allocPrint(arena, "{f}", .{&diagnostics});
            problem.text = std.mem.trimEnd(u8, all, "\n");
            return error.BadNetlist;
        },
    };
}

/// Everything returned lives in `arena`.  Errors are explained in `problem`.
pub fn connect(arena: Allocator, f: *const File, connections: []const Connection, e: *const Engine, problem: *nl.Problem) !Board {
    var r: Reader = .{
        .arena = arena,
        .e = e,
        .problem = problem,
        .connections = connections,
        .connected = try arena.alloc(bool, connections.len),
        .driven = try arena.alloc(u64, e.inputs.len),
    };
    @memset(r.connected, false);
    @memset(r.driven, 0);
    for (connections, 0..) |c, i| for (connections[0..i]) |other|
        if (same(c.board, other.board)) return r.fail("{s} is connected twice", .{c.board});

    var clocks: std.ArrayList(u32) = .empty;
    var hz: u64 = 0;
    for (f.clocks) |c| {
        const pin = try r.input(c.pin, 1, 1) orelse {
            try r.missing.append(arena, c.pin);
            continue;
        };
        if (e.inputs[pin.port].value.width != 1) return r.fail("clock {s} must be an input of its own", .{c.pin});
        if (c.hz == 0) return r.fail("clock {s} needs a speed", .{c.pin});
        if (hz != 0 and c.hz != hz) return r.fail("the design uses clocks with different speeds, which is not possible yet", .{});
        hz = c.hz;
        try clocks.append(arena, pin.port);
    }
    if (clocks.items.len == 0) {
        const names = try arena.alloc([]const u8, f.clocks.len);
        for (f.clocks, names) |c, *n| n.* = c.pin;
        return r.fail("the design uses no clock of this board. Clocks: {s}. Inputs of the design: {s}. A pins file can connect them", .{
            try std.mem.join(arena, ", ", names), try r.portNames(e.inputs),
        });
    }
    var reset: ?Part = null;
    if (f.reset) |x| {
        if (try r.input(x.pin, 1, 1)) |pin| reset = .{ .name = x.pin, .pin = pin, .active = x.active } else try r.missing.append(arena, x.pin);
    }
    var board: Board = .{
        .name = f.name,
        .clocks = clocks.items,
        .hz = hz,
        .reset = reset,
        .reset_clocks = if (f.reset) |x| x.clocks else 0,
        .buttons = try r.parts(f.buttons, true, 1, 1),
        .switches = try r.parts(f.switches, true, 1, 1),
        .leds = try r.parts(f.leds, false, 1, 1),
        .digits = try r.parts(f.digits, false, 7, 8),
        .screen = if (f.screen) |*s| try r.monitor(s) else null,
        .missing = undefined,
        .unused = try r.unused(),
    };
    for (connections, r.connected) |c, ok| if (!ok) return r.fail("the board has no pin called {s}", .{c.board});
    board.missing = r.missing.items;
    return board;
}

/// VHDL does not distinguish upper and lower case.
fn same(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

const Reader = struct {
    arena: Allocator,
    e: *const Engine,
    problem: *nl.Problem,
    connections: []const Connection,
    /// Which of them were used.
    connected: []bool,
    missing: std.ArrayList([]const u8) = .empty,
    /// For every input: the bits that something already drives.
    driven: []u64,
    names: std.StringHashMapUnmanaged(void) = .empty,

    fn fail(r: *Reader, comptime fmt: []const u8, args: anytype) error{ OutOfMemory, BadNetlist } {
        r.problem.text = try std.fmt.allocPrint(r.arena, fmt, args);
        return error.BadNetlist;
    }

    fn parts(r: *Reader, from: []const File.Named, inputs: bool, least: u32, most: u32) ![]const Part {
        var to: std.ArrayList(Part) = .empty;
        for (from) |x| {
            if ((try r.names.getOrPut(r.arena, x.name)).found_existing) return r.fail("two parts are called {s}", .{x.name});
            const pin = if (inputs) try r.input(x.pin, least, most) else try r.find(x.pin, false, least, most);
            if (pin) |p| try to.append(r.arena, .{ .name = x.name, .pin = p, .active = x.active }) else try r.missing.append(r.arena, x.name);
        }
        return to.items;
    }

    fn monitor(r: *Reader, s: *const File.Monitor) !?Screen {
        var screen: Screen = undefined;
        var absent: std.ArrayList([]const u8) = .empty;
        const fields = @typeInfo(Screen).@"struct".fields;
        inline for (fields) |f| {
            const pin = @field(s, f.name);
            const most: u32 = if (std.mem.endsWith(u8, f.name, "sync")) 1 else 16;
            if (try r.find(pin, false, 1, most)) |p| @field(screen, f.name) = p else try absent.append(r.arena, pin);
        }
        if (absent.items.len == 0) return screen;
        try r.missing.append(r.arena, "screen");
        if (absent.items.len == fields.len) return null;
        return r.fail("the screen also needs {s}", .{try std.mem.join(r.arena, ", ", absent.items)});
    }

    fn input(r: *Reader, text: []const u8, least: u32, most: u32) !?Pin {
        const p = try r.find(text, true, least, most) orelse return null;
        if (r.driven[p.port] & p.mask() != 0) return r.fail("two parts of the board drive the same input: {s} and another one", .{text});
        r.driven[p.port] |= p.mask();
        return p;
    }

    /// The port of the design for a pin of the board, or null if it is not used.
    fn find(r: *Reader, pin: []const u8, is_input: bool, least: u32, most: u32) !?Pin {
        const pin_base, const pin_range = split(pin);
        var text = pin;
        var explicit = false;
        for (r.connections, r.connected) |c, *connected| {
            if (same(c.board, pin)) {
                text = c.design;
            } else if (pin_range.len != 0 and same(c.board, pin_base)) {
                if (split(c.design)[1].len != 0) return r.fail("connect every bit of {s} separately", .{pin_base});
                text = try std.mem.concat(r.arena, u8, &.{ c.design, pin_range });
            } else continue;
            connected.* = true;
            explicit = true;
            if (same(c.board, pin)) break; // one bit wins over the whole
        }

        const ports = if (is_input) r.e.inputs else r.e.outputs;
        const name, const range = split(text);
        const port: u32 = for (ports, 0..) |p, i| {
            if (same(p.name, name)) break @intCast(i);
        } else return if (explicit) r.fail("the design has no {s} called {s}; there are: {s}", .{
            if (is_input) "input" else "output", name, try r.portNames(ports),
        }) else null;
        const width = ports[port].value.width;
        const high, const low = parseRange(range, width) orelse
            return r.fail("cannot understand {s}; write it as NAME, NAME[3] or NAME[7:4]", .{text});
        if (high >= width) return if (explicit) r.fail("{s}: {s} has only {d} bits", .{ text, name, width }) else null;
        const bits = high - low + 1;
        if (bits < least or bits > most) return if (least == most)
            r.fail("{s} has {d} bits, but {s} needs {d}", .{ text, bits, pin, least })
        else
            r.fail("{s} has {d} bits, but {s} needs {d} to {d}", .{ text, bits, pin, least, most });
        if (high >= 64) return r.fail("{s}: only the lowest 64 bits of a port can be used", .{text});
        return .{ .port = port, .shift = @intCast(low), .width = bits };
    }

    fn portNames(r: *Reader, ports: anytype) ![]const u8 {
        const names = try r.arena.alloc([]const u8, ports.len);
        for (ports, names) |p, *n| n.* = p.name;
        return std.mem.join(r.arena, ", ", names);
    }

    fn unused(r: *Reader) ![]const Pin {
        var list: std.ArrayList(Pin) = .empty;
        for (r.e.inputs, r.driven, 0..) |p, driven, port| {
            const width = @min(64, p.value.width);
            var bit: u32 = 0;
            while (bit < width) {
                const start = bit;
                while (bit < width and driven >> @intCast(bit) & 1 == 0) bit += 1;
                if (bit > start) try list.append(r.arena, .{ .port = @intCast(port), .shift = @intCast(start), .width = bit - start });
                bit += 1;
            }
        }
        return list.items;
    }
};

/// "KEY[0]" is "KEY" and "[0]".
fn split(text: []const u8) struct { []const u8, []const u8 } {
    const open = std.mem.indexOfScalar(u8, text, '[') orelse text.len;
    return .{ text[0..open], text[open..] };
}

/// "" is the whole port, "[3]" one bit, "[7:4]" four.  Returns high and low.
fn parseRange(text: []const u8, width: u32) ?struct { u32, u32 } {
    if (text.len == 0) return if (width == 0) null else .{ width - 1, 0 };
    if (text.len < 3 or text[0] != '[' or text[text.len - 1] != ']') return null;
    const inside = text[1 .. text.len - 1];
    const colon = std.mem.indexOfScalar(u8, inside, ':') orelse {
        const bit = std.fmt.parseInt(u32, inside, 10) catch return null;
        return .{ bit, bit };
    };
    const high = std.fmt.parseInt(u32, inside[0..colon], 10) catch return null;
    const low = std.fmt.parseInt(u32, inside[colon + 1 ..], 10) catch return null;
    return if (high < low) null else .{ high, low };
}

/// Shows what was found, so that a person can check it.
pub fn print(w: *std.Io.Writer, b: *const Board, e: *const Engine) !void {
    try w.print("{s}\n", .{b.name});
    for (b.clocks) |c| try w.print("  {s:<10}{s:<14}{d} Hz\n", .{ "clock", e.inputs[c].name, b.hz });
    if (b.reset) |*p| {
        try w.print("  {s:<10}", .{"reset"});
        try printPin(w, e.inputs, p.pin);
        try w.print("{s}, first {d} clocks\n", .{ @tagName(p.active), b.reset_clocks });
    }
    try printParts(w, "button", b.buttons, e.inputs);
    try printParts(w, "switch", b.switches, e.inputs);
    try printParts(w, "led", b.leds, e.outputs);
    try printParts(w, "digit", b.digits, e.outputs);
    if (b.screen) |s| inline for (@typeInfo(Screen).@"struct".fields) |f| {
        try w.print("  {s:<10}", .{"screen"});
        try printPin(w, e.outputs, @field(s, f.name));
        try w.print("{s}\n", .{f.name});
    };
    for (b.unused) |p| {
        try w.print("  {s:<10}", .{"no part"});
        try printPin(w, e.inputs, p);
        try w.writeAll("stays 0\n");
    }
    for (b.missing, 0..) |name, i| try w.print("{s}{s}", .{ if (i == 0) "\n  not used by the design: " else ", ", name });
    if (b.missing.len != 0) try w.writeByte('\n');
}

fn printParts(w: *std.Io.Writer, kind: []const u8, parts: []const Part, ports: anytype) !void {
    for (parts) |*p| {
        try w.print("  {s:<10}", .{kind});
        try printPin(w, ports, p.pin);
        try w.print("{s}, active {s}\n", .{ p.name, @tagName(p.active) });
    }
}

fn printPin(w: *std.Io.Writer, ports: anytype, p: Pin) !void {
    var buffer: [80]u8 = undefined;
    const name = ports[p.port].name;
    const text = (if (p.width == ports[p.port].value.width)
        std.fmt.bufPrint(&buffer, "{s}", .{name})
    else if (p.width == 1)
        std.fmt.bufPrint(&buffer, "{s}[{d}]", .{ name, p.shift })
    else
        std.fmt.bufPrint(&buffer, "{s}[{d}:{d}]", .{ name, p.shift + p.width - 1, p.shift })) catch name;
    try w.print("{s:<14}", .{text});
}

const test_design =
    \\{"modules":{"top":{"ports":{
    \\"clk":{"direction":"input","bits":[2]},
    \\"key":{"direction":"input","bits":[3,4,5,6]},
    \\"q":{"direction":"output","bits":[3,4,5,6,3,4,5,6]}},"cells":{},"netnames":{}}}}
;

fn testConnect(arena: Allocator, text: []const u8, pins: []const u8, problem: *nl.Problem) !Board {
    const n = try nl.load(arena, test_design, problem);
    const a = try @import("analysis.zig").analyse(arena, &n, problem);
    const e = try Engine.init(arena, &n, &a, .changed, problem);
    const file = try parse(File, arena, text, problem);
    return connect(arena, &file, try parse([]const Connection, arena, pins, problem), &e, problem);
}

const test_board =
    \\.{ .name = "test", .clocks = .{ .{ .pin = "CLK", .hz = 50 }, .{ .pin = "CLK2", .hz = 20 } },
    \\   .reset = .{ .pin = "RST" },
    \\   .buttons = .{ .{ .name = "KEY2", .pin = "KEY[2]", .active = .low }, .{ .name = "KEY4", .pin = "KEY[4]" } },
    \\   .digits = .{.{ .name = "HEX", .pin = "HEX" }} }
;

test "a design with the names of the board needs no pins file" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var problem: nl.Problem = .{};
    const b = try testConnect(arena.allocator(), test_board, ".{}", &problem);
    const key = b.findControl("KEY2").?;
    try std.testing.expectEqual(0, key.bits(true));
    try std.testing.expectEqual(4, key.bits(false));
    try std.testing.expectEqual(1, b.clocks.len);
    try std.testing.expectEqual(50, b.hz);
    try std.testing.expectEqualDeep(&[_][]const u8{ "CLK2", "RST", "KEY4", "HEX" }, b.missing);
    try std.testing.expectEqualDeep(&[_]Pin{ .{ .port = 1, .shift = 0, .width = 2 }, .{ .port = 1, .shift = 3, .width = 1 } }, b.unused);
}

test "a pins file connects other names" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var problem: nl.Problem = .{};
    const b = try testConnect(arena.allocator(), test_board,
        \\.{ .{ .board = "KEY[2]", .design = "key[0]" }, .{ .board = "rst", .design = "key[3]" },
        \\   .{ .board = "HEX", .design = "q[7:1]" } }
    , &problem);
    try std.testing.expectEqual(1, b.findControl("KEY2").?.pin.mask());
    try std.testing.expectEqual(8, b.reset.?.pin.mask());
    try std.testing.expectEqual(0xfe, b.digits[0].pin.mask());
}

test "explains mistakes in board and pins files" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const clock = ".{ .name = \"t\", .clocks = .{.{ .pin = \"clk\", .hz = 1 }}, ";
    const cases = [_][3][]const u8{
        .{ ".{ .name = \"t\", .clocks = .{} }", ".{}", "uses no clock of this board" },
        .{ ".{ .name = \"t\", .clocks = .{.{ .pin = \"CLOCK\", .hz = 1 }} }", ".{}", "Clocks: CLOCK. Inputs of the design: clk, key." },
        .{ ".{ .name = \"t\", .clocks = .{.{ .pin = \"key[0]\", .hz = 1 }} }", ".{}", "an input of its own" },
        .{ ".{ .name = \"t\", .clocks = .{.{ .pin = \"clk\", .hz = 0 }} }", ".{}", "needs a speed" },
        .{ ".{ .name = \"t\", .clocks = .{ .{ .pin = \"clk\", .hz = 1 }, .{ .pin = \"clk\", .hz = 1 } } }", ".{}", "drive the same input" },
        .{ clock ++ ".lamps = 1 }", ".{}", "lamps" },
        .{ clock ++ ".buttons = .{.{ .name = \"a\", .pin = \"key\" }} }", ".{}", "has 4 bits, but key needs 1" },
        .{ clock ++ ".buttons = .{.{ .name = \"a\", .pin = \"key[0:1]\" }} }", ".{}", "cannot understand" },
        .{ clock ++ ".buttons = .{ .{ .name = \"a\", .pin = \"key[0]\" }, .{ .name = \"a\", .pin = \"key[1]\" } } }", ".{}", "two parts are called a" },
        .{ clock ++ ".screen = .{ .hsync = \"q[0]\", .vsync = \"VS\", .red = \"q\", .green = \"q\", .blue = \"q\" } }", ".{}", "also needs VS" },
        .{ test_board, ".{.{ .board = \"KEY[9]\", .design = \"key[1]\" }}", "the board has no pin called KEY[9]" },
        .{ test_board, ".{.{ .board = \"KEY[4]\", .design = \"go\" }}", "no input called go; there are: clk, key" },
        .{ test_board, ".{.{ .board = \"KEY[4]\", .design = \"key[4]\" }}", "key has only 4 bits" },
        .{ test_board, ".{.{ .board = \"KEY[4]\", .design = \"key[2]\" }}", "drive the same input" },
        .{ test_board, ".{.{ .board = \"KEY\", .design = \"key[2]\" }}", "connect every bit of KEY separately" },
        .{ test_board, ".{ .{ .board = \"RST\", .design = \"key[0]\" }, .{ .board = \"rst\", .design = \"key[1]\" } }", "rst is connected twice" },
    };
    for (cases) |c| {
        var problem: nl.Problem = .{};
        try std.testing.expectError(error.BadNetlist, testConnect(arena.allocator(), c[0], c[1], &problem));
        if (std.mem.indexOf(u8, problem.text, c[2]) == null) {
            std.debug.print("expected \"{s}\", got \"{s}\"\n", .{ c[2], problem.text });
            return error.TestUnexpectedResult;
        }
    }
}
