// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! `tishtrya netlist`: VHDL to the word-level netlist that Tishtrya loads.
//!
//!     GHDL reads the VHDL ──► Verilog ──► Yosys ──► NETLIST.json
//!
//! GHDL tries VHDL-2008 first, and VHDL-93 if that fails.  Everything here is done without
//! a shell, so it is the same on every system.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Dir = Io.Dir;
const Environ = std.process.Environ.Map;
const nl = @import("netlist.zig");
const tools = @import("tools.zig");
const unread = @import("unread.zig");
const reads = @import("data.zig");
const fleeting = @import("fleeting.zig");
const fail = @import("project.zig").fail;

pub const usage =
    \\       tishtrya netlist TOP OUT.json FILE.vhd...
    \\
    \\Turn VHDL into the netlist that the other commands take.  TOP is the entity that is
    \\the whole design; the files may be given in any order.  Needs GHDL and Yosys on PATH,
    \\or their paths in GHDL and YOSYS.  More options for GHDL go in GHDL_FLAGS.  Without a
    \\--std there, the files are read as VHDL-2008, and as VHDL-93 if that fails.
    \\
;

/// Whole adders, multipliers and memories are kept.  memory_collect leaves read registers
/// outside the memory, so the memory itself only has unclocked reads.  A register that
/// loads without a clock may feed itself, see loads.zig.  The second check finds those,
/// the first one all others.
const recipe =
    \\read_verilog top.v
    \\hierarchy -check -top "$TOP"
    \\proc -noopt
    \\flatten -noscopeinfo
    \\opt
    \\wreduce
    \\opt
    \\memory_collect
    \\opt_clean
    \\design -push-copy
    \\techmap -map cut.v
    \\check -assert
    \\design -pop
    \\check
    \\write_json out.json
    \\
;
const cut =
    \\module \$aldff (CLK, ALOAD, D, AD, Q);
    \\    parameter WIDTH = 1, CLK_POLARITY = 1, ALOAD_POLARITY = 1;
    \\    input CLK, ALOAD;
    \\    input [WIDTH-1:0] D, AD;
    \\    output [WIDTH-1:0] Q;
    \\    \$dff #(.WIDTH(WIDTH), .CLK_POLARITY(CLK_POLARITY)) r (.CLK(CLK), .D(D), .Q(Q));
    \\endmodule
    \\module \$aldffe (CLK, EN, ALOAD, D, AD, Q);
    \\    parameter WIDTH = 1, CLK_POLARITY = 1, EN_POLARITY = 1, ALOAD_POLARITY = 1;
    \\    input CLK, EN, ALOAD;
    \\    input [WIDTH-1:0] D, AD;
    \\    output [WIDTH-1:0] Q;
    \\    \$dff #(.WIDTH(WIDTH), .CLK_POLARITY(CLK_POLARITY)) r (.CLK(CLK), .D(D), .Q(Q));
    \\endmodule
    \\
;

/// A netlist that another recipe made is made again.
pub const edition = recipe ++ cut ++ "2";

pub fn run(io: Io, arena: Allocator, environ: *const Environ, args: []const [:0]const u8, problem: *nl.Problem) !void {
    var files: std.ArrayList([]const u8) = .empty;
    for (args[2..]) |f| try files.append(arena, f);
    const said = try make(io, arena, environ, &.{}, args[0], args[1], files.items, problem);
    if (said.len != 0) std.debug.print("{s}", .{said});
}

/// Writes the netlist to `out` and returns the warnings, each a line "Warning: ...:" with
/// places under it.
pub fn make(io: Io, arena: Allocator, environ: *const Environ, chosen: *const tools.Chosen, top: []const u8, out: []const u8, files: []const []const u8, problem: *nl.Problem) ![]const u8 {
    // The programs run in a folder of their own, so all names must hold there too.
    const target = try absolute(io, arena, out);
    const work = try std.fmt.allocPrint(arena, "{s}.work", .{target});
    const cwd = Dir.cwd();
    // C:\ and / are there, and Zig refuses to make them.
    if (std.fs.path.dirname(target)) |d| if (std.fs.path.dirname(d) != null) try cwd.createDirPath(io, d);
    try cwd.deleteTree(io, work);
    defer cwd.deleteTree(io, work) catch {};
    const sources = try arena.alloc([]const u8, files.len);
    for (sources, files) |*to, from| {
        to.* = try absolute(io, arena, from);
        cwd.access(io, to.*, .{}) catch return fail(arena, problem, "there is no file {s}", .{from});
    }
    var j: Job = .{ .io = io, .arena = arena, .environ = environ, .work = work, .top = top, .data = try reads.find(io, arena, sources), .problem = problem };
    for ([_]tools.Tool{ .ghdl, .yosys }, [_]*[]const u8{ &j.ghdl, &j.yosys }) |t, to| to.* = chosen.where(io, arena, environ, t) orelse
        return fail(arena, problem, "{s} is not on PATH. Tishtrya needs GHDL and Yosys to read VHDL. If you have it, choose its folder in the settings, or with tishtrya settings --{s} FOLDER", .{ chosen.program(environ, t), @tagName(t) });

    var text: Io.Writer.Allocating = .init(arena);
    try j.ghdlPart(sources, environ.get("GHDL_FLAGS") orelse "", &text.writer);
    try j.yosysPart(&text.writer);
    var first = true;
    for (sources) |f| {
        const source = cwd.readFileAlloc(io, f, arena, .limited(1 << 26)) catch continue;
        for (try unread.find(arena, source)) |n| {
            if (first) try text.writer.writeAll("Warning: these get a value, but nothing reads them:\n");
            first = false;
            try text.writer.print("  {s}:{d}: \"{s}\"\n", .{ std.fs.path.basename(f), n.line, n.shown });
        }
    }
    const made = try std.fs.path.join(arena, &.{ j.work, "out.json" });
    try fleeting.run(io, arena, made, j.yosys, environ, problem);
    try cwd.rename(made, cwd, target, io);
    return text.written();
}

const Job = struct {
    io: Io,
    arena: Allocator,
    environ: *const Environ,
    work: []const u8,
    top: []const u8,
    /// What the design reads while it is built
    data: []const reads.Data,
    problem: *nl.Problem,
    ghdl: []const u8 = "",
    yosys: []const u8 = "",

    const Said = struct { ok: bool, out: []const u8, log: []const u8 };

    fn start(j: *Job, argv: []const []const u8) !Said {
        const r = std.process.run(j.arena, j.io, .{ .argv = argv, .cwd = .{ .path = j.work }, .environ_map = try tools.surroundings(j.arena, j.environ, argv[0]), .stderr_limit = .limited(1 << 28), .stdout_limit = .limited(1 << 30) }) catch |e|
            return fail(j.arena, j.problem, "cannot start {s}: {s}", .{ argv[0], @errorName(e) });
        return .{ .ok = r.term == .exited and r.term.exited == 0, .out = r.stdout, .log = r.stderr };
    }

    fn write(j: *Job, name: []const u8, data: []const u8) !void {
        try Dir.cwd().writeFile(j.io, .{ .sub_path = try std.fs.path.join(j.arena, &.{ j.work, name }), .data = data });
    }

    /// Lets GHDL check the files that the design needs, each one after those it uses.
    /// "ghdl -m" does this too, but then it builds a program, and for that it needs a C
    /// compiler.  "ghdl --elab-order" only tells the order, and is silent about files that
    /// are not in its own folder, so it gets copies.
    fn analyze(j: *Job, flags: []const []const u8, files: []const []const u8) !Said {
        const a = j.arena;
        const home = j.work;
        defer j.work = home;
        j.work = try std.fs.path.join(a, &.{ home, "order" });
        try Dir.cwd().createDirPath(j.io, j.work);
        const copies = try a.alloc([]const u8, files.len);
        for (copies, files, 0..) |*name, f, i| {
            name.* = try std.fmt.allocPrint(a, "tishtrya-copy-{d}.vhd", .{i});
            try Dir.cwd().copyFile(f, Dir.cwd(), try std.fs.path.join(a, &.{ j.work, name.* }), j.io, .{});
        }
        var order = try j.start(try std.mem.concat(a, []const u8, &.{ &.{ j.ghdl, "-i" }, flags, copies }));
        if (order.ok) order = try j.start(try std.mem.concat(a, []const u8, &.{ &.{ j.ghdl, "--elab-order" }, flags, &.{j.top} }));
        if (!order.ok) {
            for (copies, files) |name, f| order.log = try std.mem.replaceOwned(u8, a, order.log, name, f);
            return order;
        }
        var sorted: std.ArrayList([]const u8) = .empty;
        var lines = std.mem.tokenizeAny(u8, order.out, "\r\n");
        while (lines.next()) |line| for (copies, files) |name, f| {
            if (std.mem.eql(u8, line, name)) try sorted.append(a, f);
        };
        j.work = home;
        return j.start(try std.mem.concat(a, []const u8, &.{ &.{ j.ghdl, "-a" }, flags, sorted.items }));
    }

    /// VHDL to top.v
    fn ghdlPart(j: *Job, files: []const []const u8, more: []const u8, w: *Io.Writer) !void {
        const a = j.arena;
        // Many projects use the old packages of Synopsys (std_logic_unsigned, ...).
        var extra: std.ArrayList([]const u8) = .empty;
        try extra.appendSlice(a, &.{ "-fsynopsys", "-fexplicit" });
        var standards: []const []const u8 = &.{ "--std=08", "--std=93c" };
        var words = std.mem.tokenizeAny(u8, more, " \t\n");
        while (words.next()) |x| {
            if (std.mem.startsWith(u8, x, "--std=")) standards = &.{x} else try extra.append(a, x);
        }
        var why: ?[]const u8 = null;
        const base = j.work;
        const flags = for (standards) |standard| {
            j.work = try std.fs.path.join(a, &.{ base, standard["--std=".len..] });
            try Dir.cwd().createDirPath(j.io, j.work);
            try reads.bring(j.io, a, j.data, j.work);
            const flags = try std.mem.concat(a, []const u8, &.{ &.{standard}, extra.items });
            const checked = try j.analyze(flags, files);
            if (checked.ok) break flags;
            // What is wrong in both is explained with the first one.
            if (why == null) why = try std.mem.concat(a, u8, &.{ checked.log, checked.out });
        } else return fail(a, j.problem, "{s}", .{try errors(a, why.?)});

        const synth: []const []const u8 = &.{ j.ghdl, "--synth" };
        const end: []const []const u8 = &.{ "--out=verilog", j.top };
        var said = try j.start(try std.mem.concat(a, []const u8, &.{ synth, flags, end }));
        if (!said.ok) {
            if (std.mem.indexOf(u8, said.log, "cannot open file") != null) return fail(a, j.problem,
                \\{s}
                \\The file must lie in the folder of this VHDL file, or in one of the 3 folders above.
            , .{try errors(a, said.log)});
            if (std.mem.indexOf(u8, said.log, "INTEGER_ABSOLUTE") != null) return fail(a, j.problem,
                \\This GHDL is too old: it cannot synthesize abs().
                \\  used: {s}, {s}
                \\It needs one from 2026-12-25 or later. Choose its folder in the settings, or with
                \\tishtrya settings --ghdl FOLDER, or put it first on PATH.
            , .{ j.ghdl, tools.version(j.io, a, j.environ, j.ghdl, .ghdl) });
            // The tools of the FPGA makers accept these, so designs that work contain them.
            const latches = try latchesIn(a, said.log);
            said = try j.start(try std.mem.concat(a, []const u8, &.{ synth, &.{"--latches"}, flags, end }));
            if (!said.ok) return fail(a, j.problem, "{s}", .{try errors(a, said.log)});
            try w.print("Warning: these keep their old value in some cases (latches). Usually that is a mistake:\n{s}", .{latches});
        }
        try j.write("top.v", said.out);
    }

    /// top.v to out.json
    fn yosysPart(j: *Job, w: *Io.Writer) !void {
        const a = j.arena;
        try j.write("cut.v", cut);
        try j.write("run.ys", try std.mem.replaceOwned(u8, a, recipe, "\"$TOP\"", j.top));
        const said = try j.start(&.{ j.yosys, "-q", "-s", "run.ys" });
        const log = try std.mem.concat(a, u8, &.{ said.out, said.log });
        const loops = try loopsIn(a, log);
        if (!said.ok) {
            if (loops) |lines| return fail(a, j.problem,
                \\This logic feeds itself without waiting for a clock, so it never settles.
                \\On a real board nobody can say what it does. It is in one of these lines:
                \\{s}
            , .{std.mem.trimEnd(u8, lines, "\n")});
            return fail(a, j.problem, "{s}", .{std.mem.trim(u8, log, "\r\n ")});
        }
        if (loops) |lines| try w.print(
            \\Warning: a register feeds itself without waiting for a clock. On a real board it runs
            \\freely, like a random number. Here it makes one step per clock of the board:
            \\{s}
        , .{lines});
    }
};

fn absolute(io: Io, arena: Allocator, path: []const u8) ![]const u8 {
    if (std.fs.path.isAbsolute(path)) return path;
    return std.fs.path.resolve(arena, &.{ try std.process.currentPathAlloc(io, arena), path });
}

/// Every error once, each with the two lines that show the place, and without the notes.
fn errors(arena: Allocator, log: []const u8) ![]const u8 {
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var text: Io.Writer.Allocating = .init(arena);
    var lines = std.mem.splitScalar(u8, log, '\n');
    var shown: u32 = 0;
    while (lines.next()) |whole| {
        const line = std.mem.trimEnd(u8, whole, "\r");
        if (std.mem.indexOf(u8, line, ":error:") != null) shown = 3;
        if (shown == 0) continue;
        shown -= 1;
        if ((try seen.getOrPut(arena, line)).found_existing) continue;
        try text.writer.print("{s}\n", .{line});
    }
    return std.mem.trim(u8, if (text.written().len != 0) text.written() else log, "\r\n");
}

/// "  file.vhd:12: "name"" for every one
fn latchesIn(arena: Allocator, log: []const u8) ![]const u8 {
    const words = ":error: latch infered for net ";
    var text: Io.Writer.Allocating = .init(arena);
    var lines = std.mem.splitScalar(u8, log, '\n');
    while (lines.next()) |line| {
        const at = std.mem.indexOf(u8, line, words) orelse continue;
        const place = line[0 .. std.mem.lastIndexOfScalar(u8, line[0..at], ':') orelse continue];
        const name = std.mem.trimStart(u8, line[at + words.len ..], "\"");
        const file = if (std.mem.lastIndexOfAny(u8, place, "/\\")) |i| place[i + 1 ..] else place;
        try text.writer.print("  {s}: \"{s}\"\n", .{ file, name[0 .. std.mem.indexOfScalar(u8, name, '"') orelse name.len] });
    }
    return text.written();
}

/// The lines of VHDL in the loops that Yosys found, the most frequent ones first.  Null
/// without a loop.  Only the names of the files: the full paths make it hard to read.
fn loopsIn(arena: Allocator, log: []const u8) !?[]const u8 {
    const rest = log[std.mem.indexOf(u8, log, "found logic loop") orelse return null ..];
    var found: std.StringArrayHashMapUnmanaged(usize) = .empty;
    var words = std.mem.tokenizeAny(u8, rest, "/\\| \t\r\n\"");
    while (words.next()) |word| {
        const dot = std.ascii.indexOfIgnoreCase(word, ".vhd") orelse continue;
        const colon = std.mem.indexOfScalarPos(u8, word, dot, ':') orelse continue;
        var end = colon + 1;
        while (end < word.len and std.ascii.isDigit(word[end])) end += 1;
        if (end == colon + 1) continue;
        const entry = try found.getOrPutValue(arena, word[0..end], 0);
        entry.value_ptr.* += 1;
    }
    const By = struct {
        counts: []const usize,
        pub fn lessThan(x: @This(), a: usize, b: usize) bool {
            return x.counts[a] > x.counts[b];
        }
    };
    found.sort(By{ .counts = found.values() });
    var text: Io.Writer.Allocating = .init(arena);
    for (found.keys(), 0..) |place, i| if (i < 8) try text.writer.print("  {s}\n", .{place});
    return text.written();
}

test "what GHDL and Yosys say, on every system" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    try std.testing.expectEqualStrings("a.vhd:1:2:error: x\n  code\n     ^\na.vhd:9:2:error: y", try errors(a, "note\r\na.vhd:1:2:error: x\r\n  code\r\n     ^\r\nmore\na.vhd:1:2:error: x\n  code\n     ^\na.vhd:9:2:error: y\n"));
    try std.testing.expectEqualStrings("only this", try errors(a, "only this\n"));
    try std.testing.expectEqualStrings("  a.vhd:12: \"q\"\n  b c.vhd:3: \"r\"\n", try latchesIn(a,
        \\/home/x/a.vhd:12:4:error: latch infered for net "q" (use --latches)
        \\C:\x y\b c.vhd:3:4:error: latch infered for net "r" (use --latches)
        \\/home/x/a.vhd:12:4:error: something else
    ));
    try std.testing.expectEqual(null, try loopsIn(a, "nothing /x/a.vhd:3"));
    try std.testing.expectEqualStrings("  b.vhd:7\n  a.vhd:3\n", (try loopsIn(a, "Warning: found logic loop in module top:\n  cell $x (/p/a.vhd:3.1-3.9|C:\\q\\b.vhd:7.2)\n  cell $y (/p/b.vhd:7.2)\n")).?);
}
