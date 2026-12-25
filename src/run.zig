//! `tishtrya run`: drives a design from the command line and writes its
//! outputs to a file, one line per clock.
const std = @import("std");
const nl = @import("netlist.zig");
const analysis = @import("analysis.zig");
const Engine = @import("engine.zig").Engine;
const compile = @import("compile.zig");
const Mode = @import("engine.zig").Mode;

pub const usage =
    \\       tishtrya run NETLIST.json CLOCKS [options]
    \\
    \\Run a design.  Clocks are counted from 0.  In every clock the inputs change
    \\first, then the outputs are written to the trace, then the clock rises.
    \\
    \\  --clock NAME             input that is the clock; may be repeated
    \\                           (default: every input that clocks a register)
    \\  --set NAME=VALUE         give an input a value
    \\  --set NAME=VALUE@A-B     the same, only in clocks A to B; later options win
    \\  --random NAME            new pseudo-random value every clock (xorshift32)
    \\  --trace FILE             write the outputs in hex, one line per clock
    \\  --outputs A,B,...        only these outputs, in this order
    \\  --skip N                 leave the first N clocks out of the trace
    \\  --mode MODE              everything: calculate all logic
    \\                           changed: only what changed (default)
    \\                           compiled: the same as machine code; needs the Zig
    \\                           compiler on PATH or in ZIG
    \\  --group N                steps per group in compiled mode
    \\  --rewind N               test save and restore: go back every N clocks and
    \\                           run them again
    \\
;

const Change = struct { input: u32, value: u64, first: u64 = 0, last: u64 = std.math.maxInt(u64) };

const Options = struct {
    clocks: u64,
    clock_names: std.ArrayList([]const u8) = .empty,
    changes: std.ArrayList([]const u8) = .empty,
    random: std.ArrayList([]const u8) = .empty,
    trace: ?[]const u8 = null,
    outputs: ?[]const u8 = null,
    skip: u64 = 0,
    mode: Mode = .changed,
    rewind: u64 = 0,
    group: ?u32 = null,
};

/// Returns null if the arguments are wrong.
pub fn parse(arena: std.mem.Allocator, args: []const [:0]const u8) !?Options {
    if (args.len == 0) return null;
    var o: Options = .{ .clocks = std.fmt.parseInt(u64, args[0], 10) catch return null };
    var i: usize = 1;
    while (i + 1 < args.len) : (i += 2) {
        const value = args[i + 1];
        const Name = enum { @"--clock", @"--set", @"--random", @"--trace", @"--outputs", @"--skip", @"--mode", @"--rewind", @"--group" };
        switch (std.meta.stringToEnum(Name, args[i]) orelse return null) {
            .@"--clock" => try o.clock_names.append(arena, value),
            .@"--set" => try o.changes.append(arena, value),
            .@"--random" => try o.random.append(arena, value),
            .@"--trace" => o.trace = value,
            .@"--outputs" => o.outputs = value,
            .@"--skip" => o.skip = std.fmt.parseInt(u64, value, 10) catch return null,
            .@"--mode" => o.mode = std.meta.stringToEnum(Mode, value) orelse return null,
            .@"--group" => o.group = @max(1, std.fmt.parseInt(u32, value, 10) catch return null),
            .@"--rewind" => o.rewind = std.fmt.parseInt(u64, value, 10) catch return null,
        }
    }
    return if (i == args.len) o else null;
}

const Run = struct {
    engine: Engine,
    clocks: []const u32,
    changes: []const Change,
    random: []const u32,
    outputs: []const u32,
    buffer: []u64,
    skip: u64,
    random_value: u32 = 1,

    /// Runs one clock and writes its line, unless `out` is null.
    fn clock(r: *Run, number: u64, out: ?*std.Io.Writer) !void {
        const e = &r.engine;
        for (r.random) |input| e.set(input, r.random_value);
        for (r.changes) |c| if (number >= c.first and number <= c.last) e.set(c.input, c.value);
        for (r.clocks) |c| e.set(c, 0);
        try e.settle();
        if (out) |w| if (number >= r.skip) {
            for (r.outputs, 0..) |o, i| {
                if (i != 0) try w.writeByte(' ');
                const words = e.getWide(o, r.buffer);
                var digit = (e.outputs[o].value.width + 3) / 4;
                while (digit > 0) {
                    digit -= 1;
                    try w.writeByte("0123456789ABCDEF"[@intCast(words[digit / 16] >> @intCast(digit % 16 * 4) & 15)]);
                }
            }
            try w.writeByte('\n');
        };
        for (r.clocks) |c| e.set(c, 1);
        try e.settle();
        r.random_value ^= r.random_value << 13;
        r.random_value ^= r.random_value >> 17;
        r.random_value ^= r.random_value << 5;
    }
};

pub fn run(io: std.Io, arena: std.mem.Allocator, environ: *const std.process.Environ.Map, n: *const nl.Netlist, a: *const analysis.Analysis, o: *const Options, problem: *nl.Problem) !void {
    var r = try prepare(arena, n, a, o, problem);
    if (o.mode == .compiled) {
        const home = environ.get("HOME") orelse ".";
        var options: compile.Options = .{ .cache = if (environ.get("XDG_CACHE_HOME")) |d|
            try std.fmt.allocPrint(arena, "{s}/tishtrya", .{d})
        else
            try std.fmt.allocPrint(arena, "{s}/.cache/tishtrya", .{home}) };
        if (environ.get("ZIG")) |zig| options.zig = zig;
        if (o.group) |g| options.group = g;
        try compile.apply(io, arena, &r.engine, &options, problem);
    }
    const saved = try arena.alloc(u64, r.engine.values.len);

    var buffer: [1 << 16]u8 = undefined;
    var file: ?std.Io.File = null;
    if (o.trace) |path| file = std.Io.Dir.cwd().createFile(io, path, .{}) catch |e|
        return fail(arena, problem, "cannot write {s}: {s}", .{ path, @errorName(e) });
    defer if (file) |f| f.close(io);
    var writer = if (file) |f| f.writer(io, &buffer) else null;
    const out: ?*std.Io.Writer = if (writer) |*w| &w.interface else null;

    const start = std.Io.Clock.awake.now(io);
    var number: u64 = 0;
    while (number < o.clocks) {
        const last = if (o.rewind == 0) o.clocks else @min(o.clocks, number + o.rewind);
        if (o.rewind != 0) {
            // Run ahead without writing, then go back and do it for real.
            r.engine.save(saved);
            const random_value = r.random_value;
            for (number..last) |i| try r.clock(i, null);
            r.engine.restore(saved);
            r.random_value = random_value;
        }
        while (number < last) : (number += 1) try r.clock(number, out);
    }
    if (out) |w| try w.flush();
    const seconds = @as(f64, @floatFromInt(start.untilNow(io, .awake).toNanoseconds())) / 1e9;
    const clocks: f64 = @floatFromInt(o.clocks);
    std.debug.print("{d} clocks in {d:.2} s: {d:.0} clocks per second, {d:.0} of {d} steps per clock\n", .{
        o.clocks,           seconds,
        clocks / seconds,   @as(f64, @floatFromInt(r.engine.steps_done)) / @max(1, clocks),
        r.engine.steps.len,
    });
}

fn fail(arena: std.mem.Allocator, problem: *nl.Problem, comptime fmt: []const u8, args: anytype) error{ OutOfMemory, BadNetlist } {
    problem.text = try std.fmt.allocPrint(arena, fmt, args);
    return error.BadNetlist;
}

fn prepare(arena: std.mem.Allocator, n: *const nl.Netlist, a: *const analysis.Analysis, o: *const Options, problem: *nl.Problem) !Run {
    const e = try Engine.init(arena, n, a, if (o.mode == .compiled) .changed else o.mode, problem);

    var clocks: std.ArrayList(u32) = .empty;
    for (o.clock_names.items) |name| try clocks.append(arena, e.findInput(name) orelse
        return fail(arena, problem, "no input called {s}", .{name}));
    if (o.clock_names.items.len == 0) for (a.clocks) |c| if (c.from_input) if (e.findInput(c.name)) |i| try clocks.append(arena, i);

    var random: std.ArrayList(u32) = .empty;
    for (o.random.items) |name| try random.append(arena, e.findInput(name) orelse
        return fail(arena, problem, "no input called {s}", .{name}));

    var changes: std.ArrayList(Change) = .empty;
    for (o.changes.items) |text| try changes.append(arena, parseChange(&e, text) orelse
        return fail(arena, problem, "cannot understand --set {s}", .{text}));

    var outputs: std.ArrayList(u32) = .empty;
    if (o.outputs) |list| {
        var names = std.mem.splitScalar(u8, list, ',');
        while (names.next()) |name| try outputs.append(arena, e.findOutput(name) orelse
            return fail(arena, problem, "no output called {s}", .{name}));
    } else for (0..e.outputs.len) |i| try outputs.append(arena, @intCast(i));

    var widest: usize = 64;
    for (e.outputs) |p| widest = @max(widest, p.value.width);
    return .{
        .engine = e,
        .clocks = clocks.items,
        .changes = changes.items,
        .random = random.items,
        .outputs = outputs.items,
        .buffer = try arena.alloc(u64, widest / 64 + 1),
        .skip = o.skip,
    };
}

/// NAME=VALUE or NAME=VALUE@FIRST-LAST
fn parseChange(e: *const Engine, text: []const u8) ?Change {
    const equals = std.mem.indexOfScalar(u8, text, '=') orelse return null;
    const at = std.mem.indexOfScalar(u8, text, '@');
    var c: Change = .{
        .input = e.findInput(text[0..equals]) orelse return null,
        .value = std.fmt.parseInt(u64, text[equals + 1 .. at orelse text.len], 0) catch return null,
    };
    if (at) |i| {
        const dash = std.mem.indexOfScalarPos(u8, text, i, '-') orelse return null;
        c.first = std.fmt.parseInt(u64, text[i + 1 .. dash], 10) catch return null;
        c.last = std.fmt.parseInt(u64, text[dash + 1 ..], 10) catch return null;
    }
    return c;
}
