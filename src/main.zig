// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! tishtrya: command line.
//!   tishtrya report NETLIST.json
//!   tishtrya import PINFILE BOARD.zon [options]
//!   tishtrya board NETLIST.json BOARD.zon [PINS]
//!   tishtrya run NETLIST.json CLOCKS [options]
//!   tishtrya serve NETLIST.json [options]
//!   tishtrya unread FILE.vhd...
//!   tishtrya prove NETLIST.json
//!   tishtrya netlist TOP OUT.json FILE.vhd...
//!   tishtrya gpus
//!   tishtrya host
//!   tishtrya update
//!   tishtrya open|press|run|waves|...    see words.zig
const std = @import("std");
const netlist = @import("netlist.zig");
const analysis = @import("analysis.zig");
const run = @import("run.zig");
const serve = @import("serve.zig");
const board = @import("board.zig");
const import = @import("import.zig");
const unread = @import("unread.zig");
const synthesis = @import("synthesis.zig");
const fleeting = @import("fleeting.zig");
const client = @import("client.zig");
const host = @import("host.zig");
const words = @import("words.zig");
const mcp = @import("mcp.zig");
const skills = @import("skills.zig");
const update = @import("update.zig");
const vulkan = @import("vulkan.zig");
const Engine = @import("engine.zig").Engine;

/// What most people need.
const short = "usage: tishtrya COMMAND ...\n\n" ++ words.usage ++
    \\
    \\For AI agents: tishtrya mcp (the board as an MCP server), tishtrya skills (guides).
    \\To get the newest version: tishtrya update, or with --check only look for it.
    \\"tishtrya help files" shows the commands that work with files, without an open board.
    \\
;

const usage =
    \\usage: tishtrya report NETLIST.json
    \\
    \\Check a netlist made by tishtrya netlist and show how its work could be
    \\divided between CPU and GPU.
    \\
    \\       tishtrya gpus
    \\
    \\Show the GPUs that can run designs with --mode gpu.
    \\
    \\       tishtrya board NETLIST.json BOARD.zon [PINS]
    \\
    \\Connect a design to a board and show what is connected to what.
    \\
    \\
++ import.usage ++
    \\
++ run.usage ++
    \\
++ serve.usage ++
    \\
++ synthesis.usage ++
    \\
++ unread.usage ++
    \\
++ fleeting.usage ++
    \\
++ host.usage ++
    \\
++ mcp.usage ++
    \\
++ skills.usage ++
    \\
++ update.usage;

const Command = enum { report, board, run, serve, import, unread, prove, netlist };

fn showGpus(io: std.Io, arena: std.mem.Allocator) !void {
    var text: std.Io.Writer.Allocating = .init(arena);
    const w = &text.writer;
    const all = try vulkan.list(arena);
    for (all) |*x| try w.print("{s}{s}\n", .{ x.name, if (!x.usable) ": its driver is too old" else switch (x.kind) {
        .integrated => ": part of the processor",
        .cpu => ": no GPU, the processor does its work; only used when you name it",
        else => "",
    } });
    if (all.len == 0) try w.writeAll("No GPU with a Vulkan driver found.\n");
    try std.Io.File.stdout().writeStreamingAll(io, text.written());
}

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    var problem: netlist.Problem = .{};
    if (args.len == 1 or std.mem.eql(u8, args[1], "help") or std.mem.eql(u8, args[1], "--help")) {
        try std.Io.File.stdout().writeStreamingAll(init.io, if (args.len > 2) usage else short);
        return 0;
    }
    if (std.mem.eql(u8, args[1], "version") or std.mem.eql(u8, args[1], "--version")) {
        try std.Io.File.stdout().writeStreamingAll(init.io, "Tishtrya " ++ @import("system.zig").version ++ "\n");
        return 0;
    }
    @import("tools.zig").useOwn(init.io, arena, init.environ_map);
    if (std.mem.eql(u8, args[1], "host")) {
        try client.runHost(init.io, std.heap.smp_allocator, arena, init.environ_map);
        return 0;
    }
    if (std.mem.eql(u8, args[1], "mcp")) {
        try mcp.run(init.io, std.heap.smp_allocator, init.environ_map, args[2..]);
        return 0;
    }
    if (std.mem.eql(u8, args[1], "gpus")) {
        try showGpus(init.io, arena);
        return 0;
    }
    if (std.mem.eql(u8, args[1], "skills")) return skills.run(init.io, arena, init.environ_map, args[2..]);
    if (std.mem.eql(u8, args[1], "update")) return update.run(init.io, arena, init.environ_map, args[2..], &problem) catch |e| {
        if (e != error.BadNetlist) return e;
        std.debug.print("tishtrya: {s}\n", .{problem.text});
        return 1;
    };
    if (isForOpenBoard(args)) return client.run(init.io, arena, init.environ_map, @ptrCast(args[1..]), &problem) catch |e| {
        if (e != error.BadNetlist) return e;
        std.debug.print("tishtrya: {s}\n", .{problem.text});
        return 1;
    };
    if (std.meta.stringToEnum(Command, args[1]) == null) {
        const near = words.nearest(args[1]);
        std.debug.print("tishtrya: there is no command {s}. {s}{s}{s}\"tishtrya help\" shows all\n", .{ args[1], if (near != null) "Did you mean " else "", near orelse "", if (near != null) "? " else "" });
        return 1;
    }
    const command = if (args.len < 3) null else std.meta.stringToEnum(Command, args[1]);
    if (command == .unread) {
        try unread.run(init.io, arena, args[2..]);
        return 0;
    }
    if (command == .netlist and args.len >= 5) {
        synthesis.run(init.io, arena, init.environ_map, args[2..], &problem) catch |e| {
            if (e != error.BadNetlist) return e;
            std.debug.print("{s}\n", .{problem.text});
            return 1;
        };
        return 0;
    }
    if (command == .prove) {
        fleeting.run(init.io, arena, args[2], init.environ_map.get("YOSYS") orelse "yosys", init.environ_map, &problem) catch |e| {
            if (e != error.BadNetlist) return e;
            std.debug.print("tishtrya: {s}: {s}\n", .{ args[2], problem.text });
            return 1;
        };
        return 0;
    }
    if (command == .import) {
        const understood = import.run(init.io, arena, args[2..], &problem) catch |e| {
            if (e != error.BadNetlist) return e;
            std.debug.print("tishtrya: {s}\n", .{problem.text});
            return 1;
        };
        if (understood) return 0;
        std.debug.print("{s}", .{usage});
        return 2;
    }
    const options = switch (command orelse .report) {
        .run => try run.parse(arena, args[3..]),
        .serve => try serve.parse(arena, args[3..]),
        else => null,
    };
    if (command == null or (command == .report and args.len != 3) or (command == .board and args.len != 4 and args.len != 5) or ((command == .run or command == .serve) and options == null)) {
        std.debug.print("{s}", .{usage});
        return 2;
    }
    const path = args[2];
    const text = std.Io.Dir.cwd().readFileAlloc(init.io, path, arena, .limited(1 << 32)) catch |e| {
        std.debug.print("tishtrya: cannot read {s}: {s}\n", .{ path, @errorName(e) });
        return 1;
    };
    execute(init.io, arena, init.environ_map, text, command.?, if (options) |*o| o else null, if (command == .board) args[3..] else null, &problem) catch |e| {
        if (e == error.Unstable) problem.text = "the design never settles: a register keeps triggering itself";
        if (e != error.BadNetlist and e != error.Unstable) return e;
        std.debug.print("tishtrya: {s}: {s}\n", .{ path, problem.text });
        return 1;
    };
    return 0;
}

/// "run" and "board" mean two things: with a netlist they work with files.
fn isForOpenBoard(args: []const [:0]const u8) bool {
    if (!words.isVerb(args[1])) return false;
    const file = args.len > 2 and (std.mem.endsWith(u8, args[2], ".json") or args.len > 3 and std.mem.endsWith(u8, args[3], ".zon"));
    if (std.mem.eql(u8, args[1], "run") and args.len > 3 and args[2].len != 0 and !std.ascii.isDigit(args[2][0])) return false;
    return !((std.mem.eql(u8, args[1], "run") or std.mem.eql(u8, args[1], "board")) and file and !std.mem.eql(u8, args[2], "add"));
}

fn execute(io: std.Io, arena: std.mem.Allocator, environ: *const std.process.Environ.Map, text: []const u8, command: Command, options: ?*const run.Options, board_files: ?[]const [:0]const u8, problem: *netlist.Problem) !void {
    const n = try netlist.load(arena, text, problem);
    const a = try analysis.analyse(arena, &n, problem);
    if (command == .serve) return serve.serve(io, arena, environ, &n, &a, options.?, problem);
    if (options) |o| return run.run(io, arena, environ, &n, &a, o, problem);
    if (board_files) |files| {
        const e = try Engine.init(arena, &n, &a, .changed, problem);
        const b = try board.read(io, arena, files[0], if (files.len > 1) files[1] else null, &e, problem);
        var buffer: [4096]u8 = undefined;
        var file = std.Io.File.stdout().writer(io, &buffer);
        try board.print(&file.interface, &b, &e);
        return file.interface.flush();
    }
    try report(io, &n, &a);
}

fn report(io: std.Io, n: *const netlist.Netlist, a: *const analysis.Analysis) !void {
    var buffer: [4096]u8 = undefined;
    var file = std.Io.File.stdout().writer(io, &buffer);
    const out = &file.interface;

    try out.print("{s}: {d} cells, {d} logic levels\n", .{ n.top, n.cells.len, a.depth });
    for (a.clocks) |c| try out.print("  clock {s}: {d} registers and memories{s}\n", .{
        c.name, c.registers, if (c.from_input) "" else ", made by logic",
    });

    const fb = a.parts.getPtrConst(.feedback);
    const ff = a.parts.getPtrConst(.feed_forward);
    try out.print("\n  {s:<26}{s:>12}{s:>14}\n", .{ "", "feedback", "feed-forward" });
    try row(out, "steps per clock", fb.steps, ff.steps);
    try row(out, "LUTs (high estimate)", fb.luts, ff.luts);
    try row(out, "DSP blocks (estimate)", fb.dsps, ff.dsps);
    try row(out, "register bits", fb.register_bits, ff.register_bits);
    try row(out, "RAM bits", fb.ram_bits, ff.ram_bits);
    try row(out, "ROM bits", fb.rom_bits, ff.rom_bits);
    try row(out, "depth (levels)", fb.levels.len, ff.levels.len);
    try row(out, "width, widest level", fb.widest(), ff.widest());
    try out.print("  {s:<26}{d:>12.1}{d:>14.1}\n", .{ "width, average", fb.average(), ff.average() });
    try out.print("  {s:<26}{s:>12}{s:>14}\n", .{ "slack", "1 clock", "no limit" });

    try out.print("\n  Feedback to feed-forward: {d} bits per clock\n", .{a.crossing_bits});
    const shown = @min(a.crossing.len, 12);
    for (a.crossing[0..shown]) |s| try out.print("    {d:>6}  {s}\n", .{ s.bits, if (s.name.len == 0) "(no name)" else s.name });
    if (shown < a.crossing.len) try out.print("            and {d} more signals\n", .{a.crossing.len - shown});

    try out.print("\n  {s:<16}{s:>6}{s:>8}{s:>22}{s:>8}\n", .{ "output", "bits", "depth", "feed-forward LUTs", "DSPs" });
    for (a.outputs) |o| try out.print("  {s:<16}{d:>6}{d:>8}{d:>22}{d:>8}\n", .{
        o.name, o.bits, o.depth, o.feed_forward.luts, o.feed_forward.dsps,
    });
    try out.flush();
}

fn row(out: *std.Io.Writer, name: []const u8, feedback: u64, feed_forward: u64) !void {
    try out.print("  {s:<26}{d:>12}{d:>14}\n", .{ name, feedback, feed_forward });
}

test {
    _ = netlist;
    _ = analysis;
    _ = run;
    _ = serve;
    _ = board;
    _ = import;
    _ = unread;
    _ = synthesis;
    _ = @import("player.zig");
    _ = @import("memory.zig");
    _ = @import("regex.zig");
    _ = @import("predict.zig");
    _ = @import("pieces.zig");
    _ = @import("formulas.zig");
    _ = @import("screen.zig");
    _ = @import("pinfile.zig");
    _ = @import("operations.zig");
    _ = @import("cuts.zig");
    _ = @import("vhdl.zig");
    _ = @import("advice.zig");
    _ = @import("template.zig");
    _ = words;
    std.testing.refAllDecls(update.Updater);
    _ = update;
    std.testing.refAllDecls(client);
    std.testing.refAllDecls(host.Host);
    _ = @import("project.zig");
    std.testing.refAllDecls(@import("project.zig").Place);
    std.testing.refAllDecls(@import("project.zig").Project);
}
