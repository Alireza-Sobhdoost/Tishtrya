// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! `tishtrya run`: drives a design from the command line and writes its
//! outputs to a file, one line per clock.
const std = @import("std");
const system = @import("system.zig");
const nl = @import("netlist.zig");
const analysis = @import("analysis.zig");
const Engine = @import("engine.zig").Engine;
const compile = @import("compile.zig");
const cuts = @import("cuts.zig");
const Ahead = @import("ahead.zig").Ahead;
const gpu = @import("gpu.zig");
const board = @import("board.zig");
const screen = @import("screen.zig");
const png = @import("png.zig");
const predict = @import("predict.zig");
const learned = @import("learned.zig");
const pieces = @import("pieces.zig");
const Mode = @import("engine.zig").Mode;

pub const usage =
    \\       tishtrya run NETLIST.json CLOCKS [options]
    \\
    \\Run a design.  Clocks are counted from 0.  In every clock the inputs change
    \\first, then the outputs are written to the trace, then the clock rises.
    \\
    \\  --board FILE             use the clocks, reset and buttons of a board file
    \\  --pins FILE              which port of the design is which pin of the board;
    \\                           needed only if the names differ.  Takes the .qsf, .xdc, .ucf,
    \\                           .lpf or .pcf file of your project, or our own .zon
    \\  --press NAME             press a button or switch of the board
    \\  --press NAME@A-B         the same, only in clocks A to B
    \\  --clock NAME             input that is the clock; may be repeated
    \\                           (default: every input that clocks a register)
    \\  --set NAME=VALUE         give an input a value
    \\  --set NAME=VALUE@A-B     the same, only in clocks A to B; later options win
    \\  --random NAME            new pseudo-random value every clock (xorshift32)
    \\  --picture FILE.png       save the last picture of the screen
    \\  --pictures FOLDER        save every picture: 0001.png, 0002.png, ...
    \\  --trace FILE             write the outputs in hex, one line per clock
    \\  --outputs A,B,...        only these outputs, in this order
    \\  --skip N                 leave the first N clocks out of the trace
    \\  --mode MODE              everything: calculate all logic
    \\                           changed: only what changed (default)
    \\                           compiled: the same as machine code; needs the Zig
    \\                           compiler on PATH or in ZIG
    \\                           gpu: many pieces of time at once on a GPU of any
    \\                           make; also needs the Zig compiler
    \\  --gpu NAME               in gpu mode: which GPU, by a part of its name or its
    \\                           maker, see "tishtrya gpus" (default: TISHTRYA_GPU, or
    \\                           the first one there); cuda: an NVIDIA GPU through
    \\                           CUDA, with nvcc on PATH or in NVCC
    \\  --group N                steps per group in compiled mode
    \\  --threads N              how many pieces of time run at once in compiled mode
    \\                           (default: 2 less than the processor can, and none
    \\                           while that is not faster); 1 is none.  In gpu mode:
    \\                           the most pieces in a batch (default: what fits)
    \\  --piece N                clocks in one piece (default: 20000, in gpu mode 400)
    \\  --rewind N               test save and restore: go back every N clocks and
    \\                           run them again
    \\  --predict N              predict the state N clocks ahead, again and again, and
    \\                           show how often that was right
    \\
;

/// Gives some bits of an input a value.
pub const Change = struct { input: u32, mask: u64 = std.math.maxInt(u64), value: u64, first: u64 = 0, last: u64 = std.math.maxInt(u64) };

pub const Options = struct {
    clocks: u64,
    board: ?[]const u8 = null,
    pins: ?[]const u8 = null,
    presses: std.ArrayList([]const u8) = .empty,
    clock_names: std.ArrayList([]const u8) = .empty,
    changes: std.ArrayList([]const u8) = .empty,
    random: std.ArrayList([]const u8) = .empty,
    trace: ?[]const u8 = null,
    picture: ?[]const u8 = null,
    pictures: ?[]const u8 = null,
    outputs: ?[]const u8 = null,
    skip: u64 = 0,
    mode: Mode = .changed,
    gpu: ?[]const u8 = null,
    /// The Zig compiler, if it is not the one on PATH or in $ZIG.
    zig: ?[]const u8 = null,
    rewind: u64 = 0,
    predict: u64 = 0,
    threads: ?u32 = null,
    piece: ?u64 = null,
    group: ?u32 = null,
};

/// Returns null if the arguments are wrong.
pub fn parse(arena: std.mem.Allocator, args: []const [:0]const u8) !?Options {
    if (args.len == 0) return null;
    return parseOptions(arena, std.fmt.parseInt(u64, args[0], 10) catch return null, args[1..]);
}

pub fn parseOptions(arena: std.mem.Allocator, clocks: u64, args: []const [:0]const u8) !?Options {
    var o: Options = .{ .clocks = clocks };
    var i: usize = 0;
    while (i + 1 < args.len) : (i += 2) {
        const value = args[i + 1];
        const Name = enum { @"--board", @"--pins", @"--press", @"--clock", @"--set", @"--random", @"--trace", @"--picture", @"--pictures", @"--outputs", @"--skip", @"--mode", @"--gpu", @"--rewind", @"--predict", @"--group", @"--threads", @"--piece" };
        switch (std.meta.stringToEnum(Name, args[i]) orelse return null) {
            .@"--board" => o.board = value,
            .@"--pins" => o.pins = value,
            .@"--press" => try o.presses.append(arena, value),
            .@"--clock" => try o.clock_names.append(arena, value),
            .@"--set" => try o.changes.append(arena, value),
            .@"--random" => try o.random.append(arena, value),
            .@"--trace" => o.trace = value,
            .@"--picture" => o.picture = value,
            .@"--pictures" => o.pictures = value,
            .@"--outputs" => o.outputs = value,
            .@"--skip" => o.skip = std.fmt.parseInt(u64, value, 10) catch return null,
            .@"--mode" => o.mode = std.meta.stringToEnum(Mode, value) orelse return null,
            .@"--gpu" => o.gpu = value,
            .@"--group" => o.group = @max(1, std.fmt.parseInt(u32, value, 10) catch return null),
            .@"--threads" => o.threads = std.fmt.parseInt(u32, value, 10) catch return null,
            .@"--piece" => o.piece = std.fmt.parseInt(u64, value, 10) catch return null,
            .@"--predict" => o.predict = std.fmt.parseInt(u64, value, 10) catch return null,
            .@"--rewind" => o.rewind = std.fmt.parseInt(u64, value, 10) catch return null,
        }
    }
    if (o.mode == .gpu and (o.rewind != 0 or o.predict != 0 or o.piece orelse 1 > 1 << 24)) return null;
    if (o.predict != 0 and (o.predict <= predict.warm_up or o.rewind != 0)) return null;
    if (o.board == null and (o.pins != null or o.presses.items.len != 0 or o.picture != null or o.pictures != null)) return null;
    return if (i == args.len) o else null;
}

pub const Run = struct {
    engine: Engine,
    /// The engine as it was before it was compiled, and how it was.
    plain: ?Engine = null,
    compiled: ?compile.Options = null,
    /// The file with what was learned about this design, see learned.zig.
    learned: ?[]const u8 = null,
    /// Of every register: whether others wait for it.
    feedback: []const bool = &.{},
    /// How many pieces of time to run at once.  Less than 2: none.
    threads: u32 = 1,
    piece: u64 = 0,
    /// The most pieces in a batch on the GPU.
    batch: u32 = 0,
    always_pieces: bool = false,
    gpu: ?*gpu.Gpu = null,
    board: ?board.Board,
    clocks: []const u32,
    changes: []const Change,
    random: []const u32,
    outputs: []const u32,
    /// The value that each input should have.
    levels: []u64,
    /// The inputs that `random` and `changes` use.
    used: []const u32,
    buffer: []u64,
    skip: u64,
    random_value: u32 = 1,

    /// A second run of the same design, for another thread.
    pub fn clone(r: *const Run, arena: std.mem.Allocator) !Run {
        var c = r.*;
        c.engine = try r.engine.clone(arena);
        c.levels = try arena.dupe(u64, r.levels);
        c.buffer = try arena.dupe(u64, r.buffer);
        return c;
    }

    /// Runs one clock.  Writes its line to `out` and shows it to `monitor`, unless
    /// they are null.  Returns true if the monitor has a new picture.
    pub fn clock(r: *Run, number: u64, out: ?*std.Io.Writer, monitor: ?*screen.Monitor) !bool {
        return r.clockWith(screen.Monitor, number, out, monitor);
    }

    /// The same with anything that has the tick() of a monitor, or a look() that gets the
    /// engine.
    pub fn clockWith(r: *Run, comptime Watcher: type, number: u64, out: ?*std.Io.Writer, monitor: ?*Watcher) !bool {
        const e = &r.engine;
        for (r.random) |input| r.levels[input] = r.random_value;
        for (r.changes) |c| if (number >= c.first and number <= c.last) {
            r.levels[c.input] = (r.levels[c.input] & ~c.mask) | (c.value & c.mask);
        };
        for (r.used) |input| e.set(input, r.levels[input]);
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
        const new_picture = if (@hasDecl(Watcher, "look"))
            (if (monitor) |m| m.look(e) else false)
        else if (monitor) |m| m.tick(screen.Cable{ .engine = e, .pins = &r.board.?.screen.? }) else false;
        for (r.clocks) |c| e.set(c, 1);
        try e.settle();
        r.random_value ^= r.random_value << 13;
        r.random_value ^= r.random_value >> 17;
        r.random_value ^= r.random_value << 5;
        return new_picture;
    }
};

/// Runs the first clocks of the design, one step at a time, to see which steps
/// change together.  `r` itself does not move.
pub fn recordStart(arena: std.mem.Allocator, r: *const Run) !cuts.Record {
    var copy = try r.clone(arena);
    var record: cuts.Record = try .init(arena, r.engine.steps.len);
    copy.engine.record = &record;
    const parts = try compile.Compiler.simpleParts(arena, &r.engine);
    const held = try arena.alloc(u32, parts.len);
    @memset(held, 0);
    record.held = held;
    for (0..record.moments()) |number| {
        record.moment = number;
        // The real run will find the same mistake and explain it.
        _ = copy.clock(number, null, null) catch break;
        for (parts, held) |*l, *n| n.* += @intFromBool(copy.engine.isActive(l));
    }
    return record;
}

/// Makes a design ready to run, with its board and its machine code.
pub fn load(io: std.Io, arena: std.mem.Allocator, environ: *const std.process.Environ.Map, n: *const nl.Netlist, a: *const analysis.Analysis, o: *const Options, problem: *nl.Problem) !Run {
    var r = try prepare(io, arena, n, a, o, problem);
    r.plain = r.engine;
    // The engine has its registers in the order of the nodes.
    var feedback: std.ArrayList(bool) = .empty;
    for (a.nodes) |node| if (node.role == .register) try feedback.append(arena, node.part == .feedback);
    r.feedback = feedback.items;
    if (o.mode == .compiled or o.mode == .gpu) {
        const home = system.home(environ);
        var options: compile.Options = .{ .cache = if (environ.get("XDG_CACHE_HOME")) |d|
            try std.fmt.allocPrint(arena, "{s}/tishtrya", .{d})
        else
            try std.fmt.allocPrint(arena, "{s}/.cache/tishtrya", .{home}) };
        if (o.zig orelse environ.get("ZIG")) |zig| options.zig = zig;
        if (o.group) |g| options.group = g;
        var scratch: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
        defer scratch.deinit();
        const record = try recordStart(scratch.allocator(), &r);
        try compile.apply(io, arena, &r.engine, &record, &options, problem);
        r.compiled = options;
        r.learned = try learned.pathOf(arena, options.cache, &r.plain.?);
        if (o.mode == .gpu) r.gpu = try .open(io, arena, &r, &record, &options, &.{ .name = o.gpu orelse environ.get("TISHTRYA_GPU"), .nvcc = environ.get("NVCC") orelse "nvcc" }, problem);
        // One thread predicts, and one takes over the pieces.
        const processors: u32 = @intCast(std.Thread.getCpuCount() catch 1);
        r.threads = @min(256, o.threads orelse processors -| 2);
        r.piece = o.piece orelse if (o.mode == .gpu) 400 else 20_000;
        r.batch = o.threads orelse if (r.gpu) |g| g.manyPieces() else 0;
        r.always_pieces = o.threads != null;
    }
    return r;
}

pub fn run(io: std.Io, arena: std.mem.Allocator, environ: *const std.process.Environ.Map, n: *const nl.Netlist, a: *const analysis.Analysis, o: *const Options, problem: *nl.Problem) !void {
    var r = try load(io, arena, environ, n, a, o, problem);
    defer if (r.gpu) |g| g.close();
    const saved = try arena.alloc(u64, r.engine.values.len);
    const saved_levels = try arena.alloc(u64, r.levels.len);

    var buffer: [1 << 16]u8 = undefined;
    var file: ?std.Io.File = null;
    if (o.trace) |path| file = std.Io.Dir.cwd().createFile(io, path, .{}) catch |e|
        return fail(arena, problem, "cannot write {s}: {s}", .{ path, @errorName(e) });
    defer if (file) |f| f.close(io);
    var writer = if (file) |f| f.writer(io, &buffer) else null;
    const out: ?*std.Io.Writer = if (writer) |*w| &w.interface else null;

    var monitor: ?screen.Monitor = null;
    if (o.picture != null or o.pictures != null) {
        if (r.board.?.screen == null) return fail(arena, problem, "the design uses no screen of this board", .{});
        monitor = try .init(arena);
    }
    if (o.pictures) |path| std.Io.Dir.cwd().createDirPath(io, path) catch |e|
        return fail(arena, problem, "cannot make the folder {s}: {s}", .{ path, @errorName(e) });

    var guesses: ?Guesses = if (o.predict != 0) try .init(io, arena, n, a, &r, problem) else null;

    const start = std.Io.Clock.awake.now(io);
    var number: u64 = 0;
    const many: ?*pieces.Pieces = if (r.gpu == null and r.threads > 1 and o.rewind == 0 and guesses == null) try .create(io, &r, r.threads, r.piece) else null;
    defer if (many) |p| p.destroy();
    const batches: ?*Ahead = if (r.gpu != null)
        try .create(io, &r, r.batch, @intCast(r.piece), .{ .text = out != null, .samples = monitor != null })
    else
        null;
    defer if (batches) |b| b.destroy();
    var saver: PictureSaver = .{ .io = io, .arena = arena, .folder = o.pictures, .monitor = if (monitor) |*m| m else null, .problem = problem };
    const goal: pieces.Goal = .{ .limit = o.clocks, .out = out, .monitor = saver.monitor, .context = &saver, .on_picture = PictureSaver.save };
    if (many) |p| while (number < o.clocks) {
        number = try p.next(&r, number, &goal);
    };
    if (batches) |b| while (number < o.clocks) {
        number = try b.next(&r, number, &goal);
    };
    while (number < o.clocks) {
        const last = @min(o.clocks, if (guesses) |*g|
            number + if (g.watch != null) predict.Watch.clocks else o.predict
        else if (o.rewind != 0) number + o.rewind else o.clocks);
        if (guesses) |*g| try g.before(&r, number, last - number);
        if (o.rewind != 0) {
            // Run ahead without writing, then go back and do it for real.
            r.engine.save(saved);
            @memcpy(saved_levels, r.levels);
            const random_value = r.random_value;
            for (number..last) |i| _ = try r.clock(i, null, null);
            r.engine.restore(saved);
            @memcpy(r.levels, saved_levels);
            r.random_value = random_value;
        }
        while (number < last) : (number += 1) {
            const new_picture = try r.clock(number, out, if (monitor) |*m| m else null);
            if (new_picture) try PictureSaver.save(&saver);
            if (guesses) |*g| if (g.watch) |*w| w.look(&r.engine);
        }
        if (guesses) |*g| try g.after(&r);
    }
    if (out) |w| try w.flush();
    const seconds = @as(f64, @floatFromInt(start.untilNow(io, .awake).toNanoseconds())) / 1e9;
    const clocks: f64 = @floatFromInt(o.clocks);
    std.debug.print("{d} clocks in {d:.2} s: {d:.0} clocks per second", .{ o.clocks, seconds, clocks / seconds });
    // The GPU does not count its steps.
    if (batches == null) std.debug.print(", {d:.0} of {d} steps per clock", .{ @as(f64, @floatFromInt(r.engine.steps_done)) / @max(1, clocks), r.engine.steps.len });
    std.debug.print("\n", .{});
    if (guesses) |*g| g.report(o.predict);
    if (many) |p| if (p.statistics.pieces != 0) std.debug.print("{d} pieces of {d} clocks on {d} threads, {d} wrong predictions\n", .{
        p.statistics.pieces, p.length, r.threads, p.statistics.wrong,
    });
    if (batches) |b| {
        const x = &b.batches.statistics;
        std.debug.print("GPU: {d} pieces in {d} batches, {d} wrong predictions. {d:.2} s predicting, {d:.2} s on the GPU, {d:.2} s taking the results\n", .{
            x.pieces, x.batches, x.wrong, inSeconds(x.predict), inSeconds(x.gpu), inSeconds(b.taking),
        });
    }
    const m = if (monitor) |*m| m else return;
    if (m.pictures == 0) {
        if (o.picture != null) return fail(arena, problem, "no complete picture yet. The first one ends after about {d} clocks", .{
            // It starts at the first vsync, which can be a whole frame away.
            2 * r.board.?.hz / 59,
        });
        std.debug.print("no complete picture yet\n", .{});
        return;
    }
    if (o.picture) |path| try savePicture(io, arena, path, m, problem);
    std.debug.print("{d} pictures of {d} x {d}, {d:.1} per second on the board\n", .{
        m.pictures, screen.width, screen.height, @as(f64, @floatFromInt(r.board.?.hz)) / @as(f64, @floatFromInt(m.frame_clocks)),
    });
    if (!m.isStandard()) std.debug.print("warning: {d} lines per picture instead of 525. Only 640 x 480 works for now\n", .{m.lines});
    if (m.isMoved()) std.debug.print("note: the picture starts at column {d}, line {d} after the syncs; {d} and {d} are standard\n", .{ m.x0, m.y0, screen.standard_x, m.expected_y });
}

fn inSeconds(nanoseconds: i96) f64 {
    return @as(f64, @floatFromInt(nanoseconds)) / 1e9;
}

const PictureSaver = struct {
    io: std.Io,
    arena: std.mem.Allocator,
    folder: ?[]const u8,
    monitor: ?*screen.Monitor,
    problem: *nl.Problem,

    fn save(context: ?*anyopaque) anyerror!void {
        const s: *PictureSaver = @ptrCast(@alignCast(context.?));
        const folder = s.folder orelse return;
        const path = try std.fmt.allocPrint(s.arena, "{s}/{d:0>4}.png", .{ folder, s.monitor.?.pictures });
        try savePicture(s.io, s.arena, path, s.monitor.?, s.problem);
    }
};

/// Predicts, lets the real design run, and compares.
const Guesses = struct {
    io: std.Io,
    p: predict.Predictor,
    piece: Run,
    names: []const []const u8,
    /// Until it is known which registers to predict.
    watch: ?predict.Watch,
    made: bool = false,
    right: u64 = 0,
    total: u64 = 0,
    clocks: u64 = 0,
    nanoseconds: i96 = 0,
    /// The last prediction alone.  The first ones include learning.
    last: i96 = 0,

    fn init(io: std.Io, arena: std.mem.Allocator, n: *const nl.Netlist, a: *const analysis.Analysis, r: *const Run, problem: *nl.Problem) !Guesses {
        var names: std.ArrayList([]const u8) = .empty;
        for (a.nodes) |node| if (node.role == .register) {
            try names.append(arena, n.nameOf(n.cells[node.cell].pin("Q")[0]));
        };
        return .{
            .io = io,
            .p = try .init(io, arena, r, r.compiled, problem),
            .piece = try r.clone(arena),
            .names = names.items,
            .watch = try .init(arena, r, r.feedback),
        };
    }

    fn before(g: *Guesses, r: *const Run, clock: u64, clocks: u64) !void {
        g.made = false;
        if (g.watch != null or clocks <= predict.warm_up) return;
        try g.p.build(r);
        g.p.start(r, clock);
        const start = std.Io.Clock.awake.now(g.io);
        g.made = true;
        const goal = clock + clocks - predict.warm_up;
        while (g.p.clock < goal) g.p.advance(goal) catch return;
        g.last = start.untilNow(g.io, .awake).toNanoseconds();
        g.nanoseconds += g.last;
        g.clocks += clocks - predict.warm_up;
        g.p.write(r.engine.values, &g.piece);
        // A state that can never happen may not settle.  That is a wrong guess too.
        for (g.p.clock..clock + clocks) |i| _ = g.piece.clock(i, null, null) catch return;
    }

    fn after(g: *Guesses, r: *const Run) !void {
        if (g.watch) |*w| {
            w.finish(&g.p);
            g.watch = null;
        }
        if (!g.made) return;
        g.total += 1;
        g.right += @intFromBool(g.p.check(r.engine.values, g.piece.engine.values));
    }

    fn report(g: *const Guesses, ahead: u64) void {
        std.debug.print("{d} of {d} predictions right, {d} clocks ahead. {d} of {d} registers predicted, {d:.1} million clocks per second\n", .{
            g.right,                                                                                   g.total, ahead, g.p.count(), g.names.len,
            @as(f64, @floatFromInt(g.clocks)) * 1e3 / @max(1, @as(f64, @floatFromInt(g.nanoseconds))),
        });
        std.debug.print("the last prediction took {d:.1} microseconds\n", .{@as(f64, @floatFromInt(g.last)) / 1e3});
        if (g.p.formulas) |f| f.report(g.names, g.p.runners);
        for (g.names, g.p.misses, g.p.runners) |name, misses, runs| if (misses != 0)
            std.debug.print("  wrong {d} times: {s}{s}\n", .{ misses, name, if (runs) ", now predicted" else "" });
    }
};

pub fn savePicture(io: std.Io, arena: std.mem.Allocator, path: []const u8, m: *const screen.Monitor, problem: *nl.Problem) !void {
    const gpa = std.heap.smp_allocator;
    const data = try png.encodeRgb(gpa, m.picture, screen.width, screen.height, 6);
    defer gpa.free(data);
    std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = data }) catch |e|
        return fail(arena, problem, "cannot write {s}: {s}", .{ path, @errorName(e) });
}

fn fail(arena: std.mem.Allocator, problem: *nl.Problem, comptime fmt: []const u8, args: anytype) error{ OutOfMemory, BadNetlist } {
    problem.text = try std.fmt.allocPrint(arena, fmt, args);
    return error.BadNetlist;
}

fn prepare(io: std.Io, arena: std.mem.Allocator, n: *const nl.Netlist, a: *const analysis.Analysis, o: *const Options, problem: *nl.Problem) !Run {
    const e = try Engine.init(arena, n, a, if (o.mode == .compiled or o.mode == .gpu) .changed else o.mode, problem);

    const b: ?board.Board = if (o.board) |path| try board.read(io, arena, path, o.pins, &e, problem) else null;

    var clocks: std.ArrayList(u32) = .empty;
    for (o.clock_names.items) |name| try clocks.append(arena, e.findInput(name) orelse
        return fail(arena, problem, "no input called {s}", .{name}));
    if (o.clock_names.items.len == 0) if (b) |x| try clocks.appendSlice(arena, x.clocks) else for (a.clocks) |c| if (c.from_input) if (e.findInput(c.name)) |i| try clocks.append(arena, i);

    var random: std.ArrayList(u32) = .empty;
    for (o.random.items) |name| try random.append(arena, e.findInput(name) orelse
        return fail(arena, problem, "no input called {s}", .{name}));

    var changes: std.ArrayList(Change) = .empty;
    if (b) |*x| {
        for ([_][]const board.Part{ x.buttons, x.switches }) |list|
            for (list) |*p| try changes.append(arena, .{ .input = p.pin.port, .mask = p.pin.mask(), .value = p.bits(false) });
        if (x.reset) |*p| {
            try changes.append(arena, .{ .input = p.pin.port, .mask = p.pin.mask(), .value = p.bits(false) });
            if (x.reset_clocks != 0) try changes.append(arena, .{ .input = p.pin.port, .mask = p.pin.mask(), .value = p.bits(true), .last = x.reset_clocks - 1 });
        }
        for (o.presses.items) |text| {
            const at = std.mem.indexOfScalar(u8, text, '@') orelse text.len;
            const p = x.findControl(text[0..at]) orelse
                return fail(arena, problem, "the board has no button or switch called {s} that the design uses", .{text[0..at]});
            var c: Change = .{ .input = p.pin.port, .mask = p.pin.mask(), .value = p.bits(true) };
            if (at != text.len and !parseTime(text[at + 1 ..], &c))
                return fail(arena, problem, "cannot understand --press {s}", .{text});
            try changes.append(arena, c);
        }
    }
    for (o.changes.items) |text| try changes.append(arena, parseChange(&e, text) orelse
        return fail(arena, problem, "cannot understand --set {s}", .{text}));

    var outputs: std.ArrayList(u32) = .empty;
    if (o.outputs) |list| {
        var names = std.mem.splitScalar(u8, list, ',');
        while (names.next()) |name| try outputs.append(arena, e.findOutput(name) orelse
            return fail(arena, problem, "no output called {s}", .{name}));
    } else for (0..e.outputs.len) |i| try outputs.append(arena, @intCast(i));

    var used: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
    for (random.items) |i| try used.put(arena, i, {});
    for (changes.items) |c| try used.put(arena, c.input, {});
    const levels = try arena.alloc(u64, e.inputs.len);
    @memset(levels, 0);

    var widest: usize = 64;
    for (e.outputs) |p| widest = @max(widest, p.value.width);
    return .{
        .engine = e,
        .board = b,
        .clocks = clocks.items,
        .changes = changes.items,
        .random = random.items,
        .outputs = outputs.items,
        .levels = levels,
        .used = used.keys(),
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
    if (at) |i| if (!parseTime(text[i + 1 ..], &c)) return null;
    return c;
}

/// FIRST-LAST
fn parseTime(text: []const u8, c: *Change) bool {
    const dash = std.mem.indexOfScalar(u8, text, '-') orelse return false;
    c.first = std.fmt.parseInt(u64, text[0..dash], 10) catch return false;
    c.last = std.fmt.parseInt(u64, text[dash + 1 ..], 10) catch return false;
    return c.first <= c.last;
}
