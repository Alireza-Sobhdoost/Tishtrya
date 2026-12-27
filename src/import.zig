// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! `tishtrya import`: makes a board file from the pin file of another tool.
//!
//! A pin file only has names and pins, so what a part is comes from its name:
//! KEY[0] is a button and LEDR[3] a light.  What the file does not say (the active
//! level, sometimes the clock speed) is guessed too, and the user is told.
const std = @import("std");
const nl = @import("netlist.zig");
const pinfile = @import("pinfile.zig");
const board = @import("board.zig");
const vhdl = @import("vhdl.zig");
const Allocator = std.mem.Allocator;
const Active = board.Active;

pub const usage =
    \\       tishtrya import PINFILE BOARD.zon [options]
    \\
    \\Make a board file from a .qsf, .xdc, .ucf, .lpf or .pcf file.
    \\
    \\  --name TEXT              name of the board
    \\  --mhz N                  speed of the clocks, if the file does not say it
    \\  --low A,B,...            these ports are on when they are 0
    \\  --high A,B,...           these ports are on when they are 1
    \\  --switches A,B,...       these ports are switches, not buttons
    \\  --first-digit left       if digits share their wires: digit 0 is on the left
    \\
    \\
;

pub const Options = struct {
    name: ?[]const u8 = null,
    mhz: ?u64 = null,
    low: []const u8 = "",
    high: []const u8 = "",
    switches: []const u8 = "",
    first_digit: ?Side = null,
    /// `low` and `high` come from an earlier time, so not every port must still be there.
    remembered: bool = false,
    /// How the design asks for its inputs, if it is known.
    tested: []const vhdl.Tested = &.{},
    /// Boards whose digits somebody turned around before.
    known: []const KnownDigits = &.{},
    clocks: []const u8 = "",
    /// For clocks whose speed nobody knows.  Without it, that is an error.
    otherwise_mhz: ?u64 = null,
    /// The ports of the design, if it is known already.  Then every one of them gets a
    /// part, whatever it is called.
    ports: []const nl.Port = &.{},

    fn isInput(o: *const Options, name: []const u8) ?bool {
        for (o.ports) |*p| if (std.ascii.eqlIgnoreCase(p.name, name)) return p.input;
        return null;
    }
};
/// `other` only corrects a board: not the side where it is now.
pub const Side = enum { left, right, other };

/// On which side the first digit is, for the boards where the digits are switched on by
/// these pins of the chip.  No pin file says it, but it is the same for every design.
pub const KnownDigits = struct { pins: []const u8, first: Side };

const own_known = [_]KnownDigits{
    // Posedge LogiX1 MegaWing
    .{ .pins = "P46,P45,P41,P32", .first = .left },
};

pub fn knownSide(known: []const KnownDigits, pins: []const u8) ?Side {
    for ([_][]const KnownDigits{ known, &own_known }) |list| for (list) |x| if (std.ascii.eqlIgnoreCase(x.pins, pins)) return x.first;
    return null;
}

/// Where a level or a speed comes from.
pub const Why = enum {
    you,
    /// The pin file
    file,
    name,
    /// The VHDL
    code,
    guess,
    /// It is like that on this board.
    known,
};
pub const Reason = struct { port: []const u8, why: Why };
const Told = struct { note: []const u8 = "", reasons: std.ArrayList(Reason) = .empty };

const Kind = enum { clock, reset, button, @"switch", led, digit, select, hsync, vsync, red, green, blue, other };

/// A port with all its bits, in order.
const Port = struct {
    name: []const u8,
    kind: Kind = .other,
    bits: std.ArrayList(Bit) = .empty,

    const Bit = struct { index: ?u32, name: []const u8, at: []const u8 };
    fn earlier(_: void, a: Bit, b: Bit) bool {
        return (a.index orelse 0) < (b.index orelse 0);
    }
};

/// A board file, and what a person should know about it.
pub const Made = struct {
    zon: []const u8,
    report: []const u8,
    /// What the person should know, because it may be wrong.
    note: []const u8 = "",
    /// For every port, and for "first digit".
    reasons: []const Reason = &.{},
};
pub const first_digit_name = "first digit";

/// Everything returned lives in `arena`.
pub fn make(arena: Allocator, pins: *const pinfile.PinFile, o: *const Options, problem: *nl.Problem) !Made {
    var written: std.Io.Writer.Allocating = .init(arena);
    var report: std.Io.Writer.Allocating = .init(arena);
    var told: Told = .{};
    try convert(arena, pins, o, &written.writer, &report.writer, &told, problem);
    if (told.note.len != 0) try report.writer.print("{s}\n", .{told.note});
    return .{ .zon = written.written(), .report = report.written(), .note = told.note, .reasons = told.reasons.items };
}

pub fn makeFromFile(io: std.Io, arena: Allocator, path: []const u8, o: *const Options, problem: *nl.Problem) !Made {
    const format = pinfile.formatOf(path) orelse return fail(arena, problem, "{s} is not a .qsf, .xdc, .ucf, .lpf or .pcf file", .{path});
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 26)) catch |e|
        return fail(arena, problem, "cannot read {s}: {s}", .{ path, @errorName(e) });
    return make(arena, &try pinfile.parse(arena, format, text), o, problem);
}

/// Without any board: one that has just what the design needs, going by the names of
/// its ports.  `clocks` are the inputs that clock something.
pub fn makeFromDesign(arena: Allocator, n: *const nl.Netlist, clocks: []const []const u8, base: *const Options, problem: *nl.Problem) !Made {
    var locations: std.ArrayList(pinfile.Location) = .empty;
    for (n.ports) |p| {
        if (p.bits.len == 1) try locations.append(arena, .{ .port = p.name, .at = "" }) else for (0..p.bits.len) |i|
            try locations.append(arena, .{ .port = try std.fmt.allocPrint(arena, "{s}[{d}]", .{ p.name, i }), .at = "" });
    }
    var o = base.*;
    o.clocks = try std.mem.join(arena, ",", clocks);
    o.ports = n.ports;
    o.otherwise_mhz = 50;
    return make(arena, &.{ .locations = locations.items }, &o, problem);
}

/// Returns false if the arguments are wrong.
pub fn run(io: std.Io, arena: Allocator, args: []const [:0]const u8, problem: *nl.Problem) !bool {
    if (args.len < 2 or args.len % 2 != 0) return false;
    var o: Options = .{};
    var i: usize = 2;
    while (i < args.len) : (i += 2) {
        const Name = enum { @"--name", @"--mhz", @"--low", @"--high", @"--switches", @"--first-digit" };
        switch (std.meta.stringToEnum(Name, args[i]) orelse return false) {
            .@"--name" => o.name = args[i + 1],
            .@"--mhz" => o.mhz = std.fmt.parseInt(u64, args[i + 1], 10) catch return false,
            .@"--low" => o.low = args[i + 1],
            .@"--high" => o.high = args[i + 1],
            .@"--switches" => o.switches = args[i + 1],
            .@"--first-digit" => o.first_digit = std.meta.stringToEnum(Side, args[i + 1]) orelse return false,
        }
    }
    const from = args[0];
    const to = args[1];
    if (o.name == null) o.name = std.fs.path.stem(to);
    const made = try makeFromFile(io, arena, from, &o, problem);

    const file = std.Io.Dir.cwd().createFile(io, to, .{ .exclusive = true }) catch |e| return if (e == error.PathAlreadyExists)
        fail(arena, problem, "{s} already exists", .{to})
    else
        fail(arena, problem, "cannot write {s}: {s}", .{ to, @errorName(e) });
    defer file.close(io);
    try file.writeStreamingAll(io, made.zon);
    try std.Io.File.stdout().writeStreamingAll(io, made.report);
    return true;
}

fn fail(arena: Allocator, problem: *nl.Problem, comptime fmt: []const u8, args: anytype) error{ OutOfMemory, BadNetlist } {
    problem.text = try std.fmt.allocPrint(arena, fmt, args);
    return error.BadNetlist;
}

fn convert(arena: Allocator, pins: *const pinfile.PinFile, o: *const Options, w: *std.Io.Writer, report: *std.Io.Writer, told_too: *Told, problem: *nl.Problem) !void {
    if (o.first_digit == .other) return fail(arena, problem, "the first digit is left or right", .{});
    if (pins.locations.len == 0) return fail(arena, problem, "the file connects no ports to pins; maybe its lines are still commented out", .{});
    const ports = try collect(arena, pins);
    if (!o.remembered) for ([_][]const u8{ o.low, o.high, o.switches }) |list| {
        var names = std.mem.tokenizeScalar(u8, list, ',');
        while (names.next()) |name| {
            for (ports) |*p| {
                if (contains(p.name, name) or lists(name, p.name)) break;
            } else return fail(arena, problem, "the file has no port called {s}", .{name});
        }
    };

    for (ports) |*p| {
        if (contains(o.switches, p.name)) p.kind = .@"switch";
        if (contains(o.clocks, p.name)) p.kind = .clock else if (o.clocks.len != 0 and p.kind == .clock) p.kind = .other;
        // A name can be wrong, the direction cannot.
        if (o.isInput(p.name)) |input| switch (p.kind) {
            .button, .@"switch", .reset => if (!input) {
                p.kind = .other;
            },
            .led, .digit, .select, .hsync, .vsync, .red, .green, .blue => if (input) {
                p.kind = .other;
            },
            .clock, .other => {},
        };
    }

    try report.print("{d} pins", .{pins.locations.len});
    if (pins.chip) |chip| try report.print(", chip {s}", .{chip});
    try report.writeAll("\n");

    try w.print(".{{\n    .name = \"{f}\",\n", .{std.zig.fmtString(o.name.?)});
    if (pins.chip) |chip| try w.print("    .chip = \"{f}\",\n", .{std.zig.fmtString(chip)});

    // Clocks
    var clocks: usize = 0;
    var guessed_speed = false;
    try w.writeAll("    .clocks = .{\n");
    for (ports) |*p| if (p.kind == .clock) for (p.bits.items) |b| {
        const told = pins.speedOf(b.name);
        const remark = if (pins.remarkOn(b.name)) |r| r.hz else null;
        const hz = told orelse if (o.mhz) |mhz| mhz * 1_000_000 else remark orelse (mhzInName(p.name) orelse o.otherwise_mhz orelse
            return fail(arena, problem, "the file does not say how fast {s} is; add --mhz", .{b.name})) * 1_000_000;
        if (told == null and o.mhz == null) if (remark != null) {
            told_too.note = try std.fmt.allocPrint(arena, "The clock has {d} MHz, because the pin file says so behind {s}.", .{ @as(f64, @floatFromInt(hz)) / 1e6, b.name });
        } else {
            if (mhzInName(p.name) != null) guessed_speed = true else told_too.note = try std.fmt.allocPrint(arena, "The pin file does not say how fast {s} is. {d} MHz is a guess: import it again with another speed if it is wrong.", .{ b.name, o.otherwise_mhz.? });
        };
        try told_too.reasons.append(arena, .{ .port = p.name, .why = if (told != null) .file else if (o.mhz != null) .you else if (remark != null) .file else if (mhzInName(p.name) != null) .name else .guess });
        try w.print("        .{{ .pin = \"{f}\", .hz = {d} }},\n", .{ std.zig.fmtString(b.name), hz });
        try report.print("  {s:<10}{s:<14}{d} Hz\n", .{ "clock", b.name, hz });
        clocks += 1;
    };
    if (clocks == 0) return fail(arena, problem, "no port looks like a clock (CLOCK_50, clk, ...)", .{});
    try w.writeAll("    },\n");

    var first: Side = .right;
    var places: []const u8 = "";
    // Digits that share their wires: one port for the segments, and one bit per digit.
    const turns = try turnsOf(arena, ports);
    var segments: ?*Port = null;
    var left_digits = false;
    if (turns.len != 0) {
        for (ports) |*p| if (p.kind == .digit) {
            if (segments != null) left_digits = true;
            segments = p;
        };
        // With several of them, the file does not say what belongs together.
        if (left_digits) {
            for (ports) |*p| if (p.kind == .digit) {
                p.kind = .other;
            };
            segments = null;
        }
        if (segments == null) for (ports) |*p| if (p.kind == .select) {
            p.kind = .other;
        };
    }

    // Only one reset: the first.
    var reset: ?*Port = null;
    for (ports) |*p| if (p.kind == .reset) {
        if (reset != null or p.bits.items.len != 1) p.kind = .other else reset = p;
    };
    if (reset) |p| {
        const active = try level(arena, pins, o, p, told_too);
        try w.print("    .reset = .{{ .pin = \"{f}\", .active = .{s}, .clocks = 4 }},\n", .{ std.zig.fmtString(p.bits.items[0].name), @tagName(active) });
        try report.print("  {s:<10}{s:<14}active {s}\n", .{ "reset", p.name, @tagName(active) });
    }

    // A screen needs all five.
    const roles = [_]Kind{ .hsync, .vsync, .red, .green, .blue };
    var screen: [roles.len]?*Port = @splat(null);
    for (ports) |*p| if (std.mem.indexOfScalar(Kind, &roles, p.kind)) |role| {
        if (screen[role] == null) screen[role] = p else p.kind = .other;
    };
    if (std.mem.indexOfScalar(?*Port, &screen, null) != null) for (&screen) |*port| {
        if (port.*) |p| p.kind = .other;
        port.* = null;
    };

    for (ports) |*p| if (p.kind == .other) if (o.isInput(p.name)) |input| {
        const bits = p.bits.items.len;
        // Nobody looks at more lights than this.
        p.kind = if (input) (if (bits <= 4) .button else .@"switch") else if (bits <= 32) .led else .other;
    };

    sortNumbered(ports);
    inline for (.{ .{ Kind.button, "buttons" }, .{ Kind.@"switch", "switches" }, .{ Kind.led, "leds" }, .{ Kind.digit, "digits" } }) |list| {
        var any = false;
        for (ports) |*p| if (p.kind == list[0] and p != segments) {
            if (!any) try w.writeAll("    ." ++ list[1] ++ " = .{\n");
            any = true;
            const active = try level(arena, pins, o, p, told_too);
            // A digit is a whole port, everything else is one bit.
            const count = if (p.kind == .digit) 1 else p.bits.items.len;
            for (p.bits.items[0..count]) |b| {
                try w.writeAll("        .{ .name = \"");
                if (p.kind == .digit) {
                    try w.print("{f}\", .pin = \"{f}", .{ std.zig.fmtString(p.name), std.zig.fmtString(p.name) });
                } else {
                    try w.print("{f}", .{std.zig.fmtString(p.name)});
                    if (b.index) |index| try w.print("{d}", .{index});
                    try w.print("\", .pin = \"{f}", .{std.zig.fmtString(b.name)});
                }
                try w.writeAll("\"");
                if (active == .low) try w.writeAll(", .active = .low");
                try w.writeAll(" },\n");
            }
            try report.print("  {s:<10}{s:<14}{d}, active {s}\n", .{ @tagName(p.kind), p.name[0 .. std.mem.indexOfScalar(u8, p.name, ',') orelse p.name.len], count, @tagName(active) });
        };
        if (list[0] == .digit) if (segments) |p| {
            const active = try level(arena, pins, o, p, told_too);
            const select_active = try level(arena, pins, o, turns[0].port, told_too);
            try w.writeAll("    .digits = .{\n");
            for (turns, 0..) |x, i| places = try std.fmt.allocPrint(arena, "{s}{s}{s}", .{ places, if (i == 0) "" else ",", x.bit.at });
            const known = knownSide(o.known, places);
            first = o.first_digit orelse known orelse .right;
            try told_too.reasons.append(arena, .{ .port = first_digit_name, .why = if (o.first_digit != null) .you else if (known != null) .known else .guess });
            // The window has the first part of a kind on the right.
            for (0..turns.len) |number| {
                const x = turns[if (first == .left) turns.len - 1 - number else number];
                try w.print("        .{{ .name = \"digit{d}\", .pin = \"{f}\", .active = .{s}, .select = \"{f}\", .select_active = .{s} }},\n", .{
                    number, std.zig.fmtString(p.name), @tagName(active), std.zig.fmtString(x.bit.name), @tagName(select_active),
                });
            }
            any = true;
            try report.print("  {s:<10}{s:<14}{d}, active {s}\n", .{ "digit", p.bits.items[0].name[0 .. std.mem.indexOfScalar(u8, p.bits.items[0].name, '[') orelse p.bits.items[0].name.len], turns.len, @tagName(active) });
            try report.print("  {s:<10}{s:<14}says whose turn it is, active {s}\n", .{ "", turns[0].port.name, @tagName(select_active) });
        };
        if (any) try w.writeAll("    },\n");
    }

    if (screen[0] != null) {
        try w.writeAll("    .screen = .{\n");
        for (screen, roles) |p, role| {
            try w.print("        .{s} = \"{f}\",\n", .{ @tagName(role), std.zig.fmtString(p.?.name) });
            try report.print("  {s:<10}{s:<14}{s}\n", .{ "screen", p.?.name, @tagName(role) });
        }
        try w.writeAll("    },\n");
    }

    try w.writeAll("    .locations = .{\n");
    for (ports) |*p| if (p.kind != .other) for (p.bits.items) |b| if (b.at.len != 0)
        try w.print("        .{{ .pin = \"{f}\", .at = \"{f}\" }},\n", .{ std.zig.fmtString(b.name), std.zig.fmtString(b.at) });
    try w.writeAll("    },\n}\n");

    var skipped = false;
    for (ports) |*p| if (p.kind == .other) {
        try report.print("{s}{s}", .{ if (skipped) ", " else "\nLeft out: ", p.name });
        skipped = true;
    };
    if (skipped) try report.writeAll("\n");
    if (left_digits) try report.writeAll("The digits share their wires, but the file does not say which belong together.\nYou can add them to the board file by hand.\n");
    if (segments != null and turns.len > 1) try report.print("\n{s} is taken as the digit on the {s}. If it is on the other side, use --first-digit {s}.\n", .{
        turns[0].bit.name, @tagName(first), if (first == .left) "right" else "left",
    });
    try report.writeAll("\nPlease check the active levels: a pin file does not always contain them.\nIf one is wrong, run this again with --low or --high.\n");
    if (guessed_speed) try report.writeAll("The clock speeds come from the names. If one is wrong, use --mhz.\n");
}

/// HEX5, HEX4, ... HEX0 are written in any order, but on a board the number says where a
/// part is.  Ports with other names stay where they are.
fn sortNumbered(ports: []Port) void {
    for (ports, 0..) |*a, i| {
        const x: Numbered = .of(a.name);
        if (x.number == null) continue;
        switch (a.kind) {
            .button, .@"switch", .led, .digit => {},
            else => continue,
        }
        // The smallest of the rest comes here.
        var least = a;
        for (ports[i + 1 ..]) |*b| {
            const y: Numbered = .of(b.name);
            if (b.kind == a.kind and y.number != null and std.ascii.eqlIgnoreCase(x.before, y.before) and std.ascii.eqlIgnoreCase(x.after, y.after) and
                y.number.? < Numbered.of(least.name).number.?) least = b;
        }
        std.mem.swap(Port, a, least);
    }
}

/// HEX and 5, or seg, 1 and _a.
const Numbered = struct {
    before: []const u8,
    number: ?u32,
    after: []const u8,

    fn of(names: []const u8) Numbered {
        // Segments with pins of their own: the first one is enough.
        const name = names[0 .. std.mem.indexOfScalar(u8, names, ',') orelse names.len];
        var end = name.len;
        while (end > 0 and !std.ascii.isDigit(name[end - 1])) end -= 1;
        var start = end;
        while (start > 0 and std.ascii.isDigit(name[start - 1])) start -= 1;
        return .{ .before = name[0..start], .number = std.fmt.parseInt(u32, name[start..end], 10) catch null, .after = name[end..] };
    }
};

const Turn = struct { port: *const Port, bit: Port.Bit, number: u32 };

/// The bits that select a digit, the lowest number first.  They are one port, or several.
fn turnsOf(arena: Allocator, ports: []const Port) ![]Turn {
    var turns: std.ArrayList(Turn) = .empty;
    for (ports) |*p| if (p.kind == .select) for (p.bits.items) |b| {
        const digits = std.mem.trimStart(u8, p.name, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_");
        try turns.append(arena, .{ .port = p, .bit = b, .number = b.index orelse std.fmt.parseInt(u32, digits, 10) catch 0 });
    };
    std.mem.sort(Turn, turns.items, {}, struct {
        fn earlier(_: void, a: Turn, b: Turn) bool {
            return a.number < b.number;
        }
    }.earlier);
    return turns.items;
}

fn collect(arena: Allocator, pins: *const pinfile.PinFile) ![]Port {
    var ports: std.StringArrayHashMapUnmanaged(Port) = .empty;
    for (pins.locations) |l| {
        const open = std.mem.indexOfScalar(u8, l.port, '[');
        const name = l.port[0 .. open orelse l.port.len];
        const index = if (open) |start| std.fmt.parseInt(u32, std.mem.trimEnd(u8, l.port[start + 1 ..], "]"), 10) catch continue else null;
        const port = try ports.getOrPut(arena, name);
        if (!port.found_existing) port.value_ptr.* = .{ .name = name };
        try port.value_ptr.bits.append(arena, .{ .index = index, .name = l.port, .at = l.at });
    }
    for (ports.values()) |*p| {
        std.mem.sort(Port.Bit, p.bits.items, {}, Port.earlier);
        p.kind = try kindOf(arena, p);
    }
    return joinSegments(arena, try colours(arena, ports.values()));
}

/// Without "vga" in its name, a port called R could be anything.  But next to HS and VS,
/// R, G and B together are the colours.
fn colours(arena: Allocator, ports: []Port) ![]Port {
    var found: [5]?*Port = @splat(null);
    for (ports) |*p| {
        const word = try std.ascii.allocLowerString(arena, p.name);
        const role: usize = switch (p.kind) {
            .hsync => 0,
            .vsync => 1,
            .red, .green, .blue => return ports,
            .other => if (one(word, &.{ "r", "red" })) 2 else if (one(word, &.{ "g", "green" })) 3 else if (one(word, &.{ "b", "blue" })) 4 else continue,
            else => continue,
        };
        found[role] = p;
    }
    for (found) |p| if (p == null) return ports;
    for (found[2..], [_]Kind{ .red, .green, .blue }) |p, kind| p.?.kind = kind;
    return ports;
}

/// seg_a, seg_b, ... seg_g are the segments of one digit.  They become one port, which has
/// all their names.
fn joinSegments(arena: Allocator, ports: []Port) ![]Port {
    var joined: std.ArrayList(Port) = .empty;
    next: for (ports) |*first| {
        const name = first.name;
        if (first.kind == .other and name.len > 1 and first.bits.items.len == 1 and std.ascii.toLower(name[name.len - 1]) == 'a' and
            isSegments(std.mem.trimEnd(u8, try std.ascii.allocLowerString(arena, name[0 .. name.len - 1]), "_0123456789")))
        {
            var digit: Port = .{ .name = name, .kind = .digit };
            try digit.bits.append(arena, first.bits.items[0]);
            for ("bcdefg") |letter| {
                const p = for (ports) |*p| {
                    if (p.name.len == name.len and p.bits.items.len == 1 and std.ascii.toLower(p.name[name.len - 1]) == letter and
                        std.ascii.eqlIgnoreCase(p.name[0 .. name.len - 1], name[0 .. name.len - 1])) break p;
                } else break;
                try digit.bits.append(arena, p.bits.items[0]);
                digit.name = try std.mem.concat(arena, u8, &.{ digit.name, ",", p.name });
            }
            if (digit.bits.items.len == 7) {
                try joined.append(arena, digit);
                continue :next;
            }
        }
        try joined.append(arena, first.*);
    }
    // The other six are in it now.
    var left: std.ArrayList(Port) = .empty;
    for (joined.items) |p| {
        for (joined.items) |digit| {
            if (p.name.len < digit.name.len and contains(digit.name, p.name)) break;
        } else try left.append(arena, p);
    }
    return left.items;
}

fn isSegments(word: []const u8) bool {
    return one(word, &.{ "hex", "seg", "segs", "segment", "segments", "sseg", "sevenseg", "seven_seg", "sevensegment", "seven_segment", "sevensegments", "seven_segments" });
}

fn kindOf(arena: Allocator, p: *const Port) !Kind {
    const lower = try std.ascii.allocLowerString(arena, p.name);
    // led_n, KEY0 and btn_1 are the same as led, KEY and btn.
    var word: []const u8 = lower;
    for ([_][]const u8{ "_n", "_i", "_o" }) |end| if (std.mem.endsWith(u8, word, end)) {
        word = word[0 .. word.len - 2];
    };
    word = std.mem.trimEnd(u8, word, "0123456789_");
    const bits = p.bits.items.len;

    if (starts(word, &.{ "clk", "clock", "sysclk", "sys_clk", "osc" })) return .clock;
    if (one(word, &.{ "reset", "resetn", "nreset", "rst", "rstn", "nrst", "sys_rst", "sys_reset", "cpu_reset", "cpu_resetn", "ext_rst" })) return .reset;
    if (one(word, &.{ "key", "keys", "pb", "push_button" }) or starts(word, &.{ "btn", "button" })) return .button;
    if (one(word, &.{ "sw", "switch", "switches", "dip", "dip_sw", "dipsw" })) return .@"switch";
    if (starts(word, &.{"led"})) return .led;
    if (isSegments(word) and (bits == 7 or bits == 8)) return .digit;
    if (one(word, &.{ "an", "anode", "anodes", "dig", "digit_sel", "seg_sel" })) return .select;

    const signal = std.mem.trimStart(u8, if (std.mem.startsWith(u8, lower, "vga")) lower[3..] else lower, "_");
    if (one(signal, &.{ "hs", "hsync", "h_sync" })) return .hsync;
    if (one(signal, &.{ "vs", "vsync", "v_sync" })) return .vsync;
    if (signal.len != lower.len) {
        if (one(signal, &.{ "r", "red" })) return .red;
        if (one(signal, &.{ "g", "green" })) return .green;
        if (one(signal, &.{ "b", "blue" })) return .blue;
    }
    return .other;
}

fn one(word: []const u8, list: []const []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, word, x)) return true;
    return false;
}
fn starts(word: []const u8, list: []const []const u8) bool {
    for (list) |x| if (std.mem.startsWith(u8, word, x)) return true;
    return false;
}

fn level(arena: Allocator, pins: *const pinfile.PinFile, o: *const Options, p: *const Port, told: *Told) !Active {
    const active, const why = levelOf(pins, o, p);
    try told.reasons.append(arena, .{ .port = p.name, .why = why });
    return active;
}

/// The person knows best, then the file, then the name, then the design.
fn levelOf(pins: *const pinfile.PinFile, o: *const Options, p: *const Port) struct { Active, Why } {
    // One name is enough for segments that have pins of their own.
    var names = std.mem.tokenizeScalar(u8, p.name, ',');
    while (names.next()) |name| {
        if (lists(o.low, name)) return .{ .low, .you };
        if (lists(o.high, name)) return .{ .high, .you };
    }
    const first = if (p.bits.items.len != 0) p.bits.items[0].name else p.name;
    if (pins.remarkOn(first)) |r| if (r.low) |low| return .{ if (low) .low else .high, .file };
    if (std.ascii.endsWithIgnoreCase(p.name, "_n")) return .{ .low, .name };
    switch (p.kind) {
        .reset => if (std.ascii.endsWithIgnoreCase(p.name, "n") or std.ascii.startsWithIgnoreCase(p.name, "n")) return .{ .low, .name },
        // Terasic's names for parts that are on at 0.
        .button => if (std.ascii.startsWithIgnoreCase(p.name, "key")) return .{ .low, .name },
        .digit, .select => return .{ .low, .guess },
        else => return .{ .high, .guess },
    }
    // A button takes its pin away from the side where the resistor holds it.
    if (pins.pulledUp(first)) |up| return .{ if (up) .low else .high, .file };
    // A design that only ever asks for '0' means a part that gives 0.
    for (o.tested) |x| if (std.ascii.eqlIgnoreCase(x.name, p.name)) return .{ if (x.zeros != 0 and x.ones == 0) .low else .high, .code };
    return .{ .high, .guess };
}

/// The name is in the list, or that of one of its bits: PB, PB0 or PB[0].
fn lists(list: []const u8, name: []const u8) bool {
    if (contains(list, name)) return true;
    var names = std.mem.tokenizeScalar(u8, list, ',');
    while (names.next()) |x| if (x.len > name.len and std.ascii.startsWithIgnoreCase(x, name) and std.mem.trim(u8, x[name.len..], "[0123456789]").len == 0) return true;
    return false;
}

/// Changes what a board file has wrong, for a board that is there already: which parts
/// are on at 0, and on which side the first digit is.
pub fn correct(arena: Allocator, zon: []const u8, low: []const u8, high: []const u8, first_digit: ?Side, mhz: ?u64, problem: *nl.Problem) ![]const u8 {
    var f = try board.parseFile(arena, zon, problem);
    const buttons = try arena.dupe(board.File.Named, f.buttons);
    const switches = try arena.dupe(board.File.Named, f.switches);
    const leds = try arena.dupe(board.File.Named, f.leds);
    const digits = try arena.dupe(board.File.Digit, f.digits);
    for ([_][]const u8{ low, high }, [_]Active{ .low, .high }) |list, active| {
        var names = std.mem.tokenizeScalar(u8, list, ',');
        while (names.next()) |name| {
            var found = false;
            for ([_][]board.File.Named{ buttons, switches, leds }) |parts| for (parts) |*p| if (means(name, p.name, p.pin)) {
                p.active = active;
                found = true;
            };
            for (digits) |*d| {
                if (means(name, d.name, d.pin)) {
                    d.active = active;
                    found = true;
                }
                if (d.select) |s| if (means(name, s, s)) {
                    d.select_active = active;
                    found = true;
                };
            }
            if (f.reset) |*r| if (means(name, r.pin, r.pin)) {
                r.active = active;
                found = true;
            };
            if (!found) return fail(arena, problem, "the board has no button, switch, light, digit or reset called {s}", .{name});
        }
    }
    if (first_digit) |side| {
        if (digits.len < 2) return fail(arena, problem, "the board does not have several digits", .{});
        if (sideOf(digits) != side) {
            const old = try arena.dupe(board.File.Digit, digits);
            for (digits, 0..) |*d, i| {
                d.* = old[old.len - 1 - i];
                // digit0 is only the name of a place.
                if (d.select != null) d.name = old[i].name;
            }
        }
    }
    if (mhz) |x| {
        const clocks = try arena.dupe(board.File.Clock, f.clocks);
        for (clocks) |*c| c.hz = x * 1_000_000;
        f.clocks = clocks;
    }
    f.buttons = buttons;
    f.switches = switches;
    f.leds = leds;
    f.digits = digits;
    var text: std.Io.Writer.Allocating = .init(arena);
    try std.zon.stringify.serialize(f, .{ .emit_default_optional_fields = false }, &text.writer);
    try text.writer.writeByte('\n');
    return text.written();
}

/// The pins of the chip that switch the digits on, the lowest number first.  Empty if
/// each digit has its own wires, or nobody knows the pins.
pub fn digitPins(arena: Allocator, f: *const board.File) ![]const u8 {
    var text: []const u8 = "";
    if (f.digits.len < 2) return "";
    for (0..f.digits.len) |i| {
        const d = f.digits[if (sideOf(f.digits) == .right) i else f.digits.len - 1 - i];
        const at = for (f.locations) |l| {
            if (std.ascii.eqlIgnoreCase(l.pin, d.select orelse return "")) break l.at;
        } else return "";
        text = try std.fmt.allocPrint(arena, "{s}{s}{s}", .{ text, if (i == 0) "" else ",", at });
    }
    return text;
}

/// The window has the first one of the file on the right.
pub fn sideOf(digits: []const board.File.Digit) Side {
    const first = digits[0];
    const last = digits[digits.len - 1];
    return if (numberIn(first.select orelse first.pin) <= numberIn(last.select orelse last.pin)) .right else .left;
}

/// The name of a part, its pin, or the port of that pin.
fn means(name: []const u8, part: []const u8, pin: []const u8) bool {
    return std.ascii.eqlIgnoreCase(name, part) or contains(pin, name) or
        std.ascii.eqlIgnoreCase(name, pin[0 .. std.mem.indexOfScalar(u8, pin, '[') orelse pin.len]);
}

/// 2 for an[2] and HEX2, 0 without a number.
fn numberIn(name: []const u8) u32 {
    return Numbered.of(name).number orelse 0;
}

fn contains(list: []const u8, name: []const u8) bool {
    var names = std.mem.tokenizeScalar(u8, list, ',');
    while (names.next()) |n| if (std.ascii.eqlIgnoreCase(n, name)) return true;
    return false;
}

/// CLOCK2_50 and clk50mhz are 50 MHz, clk1 says nothing.
fn mhzInName(name: []const u8) ?u64 {
    var end = name.len;
    while (end > 0 and !std.ascii.isDigit(name[end - 1])) end -= 1;
    var start = end;
    while (start > 0 and std.ascii.isDigit(name[start - 1])) start -= 1;
    const mhz = std.fmt.parseInt(u64, name[start..end], 10) catch return null;
    if (mhz == 0 or mhz > 500) return null;
    if (end - start < 2 and !std.ascii.startsWithIgnoreCase(name[end..], "mhz")) return null;
    return mhz;
}

test "recognises parts by their names" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const cases = [_]struct { []const u8, Kind, Active }{
        .{ "CLOCK2_50", .clock, .high }, .{ "clk_i", .clock, .high },
        .{ "PS2_CLK", .other, .high },   .{ "DRAM_CLK", .other, .high },
        .{ "RESET_N", .reset, .low },    .{ "rst", .reset, .high },
        .{ "CPU_RESETN", .reset, .low }, .{ "KEY", .button, .low },
        .{ "btnC", .button, .high },     .{ "btn_n", .button, .low },
        .{ "SW", .@"switch", .high },    .{ "LEDR", .led, .high },
        .{ "led_n", .led, .low },        .{ "VGA_HS", .hsync, .high },
        .{ "Vsync", .vsync, .high },     .{ "vgaRed", .red, .high },
        .{ "VGA_B", .blue, .high },      .{ "b", .other, .high },
        .{ "GPIO_0", .other, .high },    .{ "HEX0", .other, .low },
    };
    for (cases) |c| {
        var p: Port = .{ .name = c[0] };
        try p.bits.append(arena.allocator(), .{ .index = null, .name = c[0], .at = "A1" });
        p.kind = try kindOf(arena.allocator(), &p);
        try std.testing.expectEqual(c[1], p.kind);
        if (p.kind != .other) try std.testing.expectEqual(c[2], levelOf(&.{}, &.{}, &p)[0]);
    }
    try std.testing.expectEqual(50, mhzInName("CLOCK2_50").?);
    try std.testing.expectEqual(100, mhzInName("CLK100MHZ").?);
    try std.testing.expectEqual(null, mhzInName("clk1"));
}

test "a pin file becomes a board file that can be read" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pins = try pinfile.parse(a, .pcf,
        \\set_io clk M9
        \\set_io seg[1] B1
        \\set_io seg[0] B0
        \\set_io seg[2] B2
        \\set_io seg[3] B3
        \\set_io seg[4] B4
        \\set_io seg[5] B5
        \\set_io seg[6] B6
        \\set_io led[1] C1
        \\set_io led[0] C0
        \\set_io hsync D1
        \\set_io uart_tx E1
    );
    var problem: nl.Problem = .{};
    var text: std.Io.Writer.Allocating = .init(a);
    var report: std.Io.Writer.Allocating = .init(a);
    var note: Told = .{};
    try std.testing.expectError(error.BadNetlist, convert(a, &pins, &.{ .name = "x" }, &text.writer, &report.writer, &note, &problem));
    try std.testing.expect(std.mem.indexOf(u8, problem.text, "--mhz") != null);
    text.clearRetainingCapacity();
    report.clearRetainingCapacity();
    try convert(a, &pins, &.{ .name = "x", .mhz = 12, .low = "led" }, &text.writer, &report.writer, &note, &problem);
    const f = try board.parseFile(a, text.written(), &problem);
    try std.testing.expectEqual(12_000_000, f.clocks[0].hz);
    try std.testing.expectEqualStrings("led0", f.leds[0].name);
    try std.testing.expectEqual(Active.low, f.leds[0].active);
    try std.testing.expectEqualStrings("seg", f.digits[0].pin);
    try std.testing.expectEqual(null, f.screen);
    try std.testing.expectEqual(10, f.locations.len);
    try std.testing.expect(std.mem.indexOf(u8, report.written(), "Left out: hsync, uart_tx") != null);
}

test "digits that share their wires" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var text: std.Io.Writer.Allocating = .init(a);
    for (0..7) |i| try text.writer.print("NET \"seg<{d}>\" LOC = A{d};\n", .{ i, i });
    try text.writer.writeAll("NET \"an<1>\" LOC = B1;\nNET \"an<0>\" LOC = B0;\nNET clk LOC = C1;\n");
    const pins = try pinfile.parse(a, .ucf, text.written());
    var problem: nl.Problem = .{};
    for ([_]Side{ .right, .left }) |side| {
        var written: std.Io.Writer.Allocating = .init(a);
        var report: std.Io.Writer.Allocating = .init(a);
        var note: Told = .{};
        try convert(a, &pins, &.{ .name = "x", .mhz = 24, .first_digit = side }, &written.writer, &report.writer, &note, &problem);
        const f = try board.parseFile(a, written.written(), &problem);
        try std.testing.expectEqual(2, f.digits.len);
        try std.testing.expectEqualStrings("digit0", f.digits[0].name);
        try std.testing.expectEqualStrings(if (side == .right) "an[0]" else "an[1]", f.digits[0].select.?);
        try std.testing.expectEqualStrings("seg", f.digits[1].pin);
        try std.testing.expectEqual(Active.low, f.digits[1].select_active);
        try std.testing.expectEqual(10, f.locations.len);
    }
}

test "levels from remarks and from the design, and corrections" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var text: std.Io.Writer.Allocating = .init(a);
    for (0..7) |i| try text.writer.print("NET \"seg<{d}>\" LOC = A{d};\n", .{ i, i });
    try text.writer.writeAll("NET \"an<1>\" LOC = B1;\nNET \"an<0>\" LOC = B0;\nNET clk LOC = C1; # 24MHz\nNET reset LOC = C2; # active-low\nNET btn LOC = C3;\nNET btn2 LOC = C4;\n");
    const pins = try pinfile.parse(a, .ucf, text.written());
    var problem: nl.Problem = .{};
    const made = try make(a, &pins, &.{ .name = "x", .otherwise_mhz = 50, .tested = &.{ .{ .name = "btn", .zeros = 1 }, .{ .name = "btn2", .zeros = 1, .ones = 1 }, .{ .name = "reset", .ones = 1 } } }, &problem);
    var f = try board.parseFile(a, made.zon, &problem);
    try std.testing.expectEqual(24_000_000, f.clocks[0].hz);
    try std.testing.expectEqual(Active.low, f.reset.?.active);
    try std.testing.expectEqual(Active.low, f.buttons[0].active);
    try std.testing.expectEqual(Active.high, f.buttons[1].active);

    const turned = try correct(a, made.zon, "an,btn2", "reset", .left, 12, &problem);
    f = try board.parseFile(a, turned, &problem);
    try std.testing.expectEqualStrings("an[1]", f.digits[0].select.?);
    try std.testing.expectEqualStrings("digit0", f.digits[0].name);
    try std.testing.expectEqual(Active.high, f.reset.?.active);
    try std.testing.expectEqual(Active.low, f.buttons[1].active);
    try std.testing.expectEqual(12_000_000, f.clocks[0].hz);
    // Once more changes nothing.
    try std.testing.expectEqualStrings(turned, try correct(a, turned, "", "", .left, null, &problem));
    try std.testing.expectError(error.BadNetlist, correct(a, turned, "nothing", "", null, null, &problem));
}

test "segments with pins of their own, colours without vga, and switches" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var text: std.Io.Writer.Allocating = .init(a);
    for ("gfedcba") |c| try text.writer.print("NET seg_{c} LOC = S{c};\n", .{ c, c });
    for ([_][]const u8{ "clk", "an<0>", "an<1>", "HS", "VS", "R<0>", "R<1>", "G", "B", "key<0>" }, 0..) |name, i|
        try text.writer.print("NET \"{s}\" LOC = P{d};\n", .{ name, i });
    const pins = try pinfile.parse(a, .ucf, text.written());
    var problem: nl.Problem = .{};
    var written: std.Io.Writer.Allocating = .init(a);
    var report: std.Io.Writer.Allocating = .init(a);
    var note: Told = .{};
    try convert(a, &pins, &.{ .name = "x", .mhz = 24, .high = "seg_a", .switches = "key" }, &written.writer, &report.writer, &note, &problem);
    const f = try board.parseFile(a, written.written(), &problem);
    try std.testing.expectEqual(2, f.digits.len);
    try std.testing.expectEqualStrings("seg_a,seg_b,seg_c,seg_d,seg_e,seg_f,seg_g", f.digits[0].pin);
    try std.testing.expectEqual(Active.high, f.digits[0].active);
    try std.testing.expectEqualStrings("R", f.screen.?.red);
    try std.testing.expectEqualStrings("key0", f.switches[0].name);
    try std.testing.expectEqual(0, f.buttons.len);
    try std.testing.expectEqual(17, f.locations.len);
}

test "a board that is known, and buttons with a resistor" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var text: std.Io.Writer.Allocating = .init(a);
    for (0..7) |i| try text.writer.print("NET \"seg<{d}>\" LOC = A{d};\n", .{ i, i });
    try text.writer.writeAll("NET \"an<1>\" LOC = B1;\nNET \"an<0>\" LOC = B0;\nNET clk LOC = C1;\nNET PB<0> LOC = C3;\nNET PB<0> PULLUP;\n");
    const pins = try pinfile.parse(a, .ucf, text.written());
    var problem: nl.Problem = .{};
    var o: Options = .{ .name = "x", .otherwise_mhz = 50, .known = &.{.{ .pins = "b0,b1", .first = .left }} };
    const made = try make(a, &pins, &o, &problem);
    const f = try board.parseFile(a, made.zon, &problem);
    try std.testing.expectEqualStrings("an[1]", f.digits[0].select.?);
    try std.testing.expectEqualStrings("B0,B1", try digitPins(a, &f));
    try std.testing.expectEqual(Active.low, f.buttons[0].active);
    for (made.reasons) |x| if (std.mem.eql(u8, x.port, "PB")) try std.testing.expectEqual(Why.file, x.why);
    o.high = "PB0";
    try std.testing.expectEqual(Active.high, (try board.parseFile(a, (try make(a, &pins, &o, &problem)).zon, &problem)).buttons[0].active);
}

test "the number in a name says where a part is" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const bit = [1]nl.Bit{undefined};
    const seven = bit ** 7;
    var ports: std.ArrayList(nl.Port) = .empty;
    try ports.append(a, .{ .name = "clk", .input = true, .bits = &bit });
    for ([_][]const u8{ "HEX5", "HEX3", "HEX10", "HEX0" }) |name| try ports.append(a, .{ .name = name, .input = false, .bits = &seven });
    for ([_][]const u8{ "led1_n", "ready", "led0_n" }) |name| try ports.append(a, .{ .name = name, .input = false, .bits = &bit });
    for ([_][]const u8{ "key1", "key0" }) |name| try ports.append(a, .{ .name = name, .input = true, .bits = &bit });
    const n: nl.Netlist = .{ .top = "x", .cells = &.{}, .names = &.{}, .signals = &.{}, .initial = &.{}, .ports = ports.items };
    var problem: nl.Problem = .{};
    const made = try makeFromDesign(a, &n, &.{"clk"}, &.{ .name = "x" }, &problem);
    const f = try board.parseFile(a, made.zon, &problem);
    for ([_][]const u8{ "HEX0", "HEX3", "HEX5", "HEX10" }, f.digits) |name, d| try std.testing.expectEqualStrings(name, d.name);
    for ([_][]const u8{ "led0_n", "ready", "led1_n" }, f.leds) |name, d| try std.testing.expectEqualStrings(name, d.name);
    try std.testing.expectEqualStrings("key0", f.buttons[0].name);
    const turned = try board.parseFile(a, try correct(a, made.zon, "", "", .left, null, &problem), &problem);
    try std.testing.expectEqualStrings("HEX10", turned.digits[0].name);
}

test "a board made for a design has a part for every port" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    const bit = [1]nl.Bit{undefined};
    const n: nl.Netlist = .{ .top = "x", .cells = &.{}, .names = &.{}, .signals = &.{}, .initial = &.{}, .ports = &.{
        .{ .name = "clk", .input = true, .bits = &bit },
        .{ .name = "turn_left", .input = true, .bits = &bit },
        .{ .name = "key_ready", .input = false, .bits = &bit },
        .{ .name = "data", .input = true, .bits = &(bit ** 8) },
        .{ .name = "hsync", .input = false, .bits = &bit },
    } };
    var problem: nl.Problem = .{};
    const made = try makeFromDesign(a, &n, &.{"clk"}, &.{ .name = "x" }, &problem);
    const f = try board.parseFile(a, made.zon, &problem);
    try std.testing.expectEqual(1, f.buttons.len);
    try std.testing.expectEqualStrings("turn_left", f.buttons[0].name);
    try std.testing.expectEqual(8, f.switches.len);
    try std.testing.expectEqual(2, f.leds.len);
}
