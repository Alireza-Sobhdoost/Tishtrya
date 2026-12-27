// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Keeps what was learned about a design for the next start: which registers must be
//! predicted (the runners of predict.zig).
//!
//! The list lies in the cache folder, in a file named after the logic of the design, so
//! a changed design begins afresh.  Registers are known by their place in the values of
//! the engine.
//!
//! A wrong list can only cost time: every prediction is compared with the real state.
//! So a list that is missing or damaged is no mistake.
const std = @import("std");
const Allocator = std.mem.Allocator;
const engine = @import("engine.zig");
const Predictor = @import("predict.zig").Predictor;

const title = "tishtrya runners 1\n";
/// With more runners the small copy is not small.
const most = 256;

/// `e` must not be compiled.
pub fn pathOf(arena: Allocator, cache: []const u8, e: *const engine.Engine) ![]const u8 {
    var hash: std.crypto.hash.sha2.Sha256 = .init(.{});
    for (e.registers) |*r| {
        hash.update(std.mem.asBytes(&[_]u32{ r.q, r.d.width, @intFromBool(r.fleeting) }));
        add(&hash, &r.d);
        if (r.load) |*o| add(&hash, o);
    }
    for (e.steps) |*s| {
        hash.update(@tagName(s.kind));
        hash.update(std.mem.asBytes(&[_]u32{ s.y, s.y_width }));
        for ([_]*const engine.Operand{ &s.a, &s.b, &s.s }) |o| add(&hash, o);
        for (s.choices) |*o| add(&hash, o);
    }
    return std.fmt.allocPrint(arena, "{s}/learned/{x}", .{ cache, hash.finalResult()[0..16] });
}

fn add(hash: *std.crypto.hash.sha2.Sha256, o: *const engine.Operand) void {
    hash.update(std.mem.sliceAsBytes(o.constant));
    for (o.pieces) |x| hash.update(std.mem.asBytes(&[_]u64{ x.word, x.shift, x.to_shift, x.to_word, x.mask }));
}

/// Adds the runners of earlier starts.
pub fn load(io: std.Io, path: []const u8, p: *Predictor) void {
    const gpa = std.heap.smp_allocator;
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(1 << 16)) catch return;
    defer gpa.free(text);
    if (!std.mem.startsWith(u8, text, title)) return;
    var lines = std.mem.tokenizeScalar(u8, text[title.len..], '\n');
    while (lines.next()) |line| {
        const place = std.fmt.parseInt(u32, line, 10) catch return;
        for (p.plain.registers, 0..) |*r, i| if (r.q == place) p.addRunner(i);
    }
}

/// Writes all runners down, if there are new ones.
pub fn save(io: std.Io, path: []const u8, p: *const Predictor) void {
    const count = p.count();
    if (count == 0 or count > most) return;
    // Only slower next time.
    write(io, path, p) catch {};
}

fn write(io: std.Io, path: []const u8, p: *const Predictor) !void {
    const gpa = std.heap.smp_allocator;
    var text: std.Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    try text.writer.writeAll(title);
    for (p.plain.registers, p.runners) |*r, runs| if (runs) try text.writer.print("{d}\n", .{r.q});

    const cwd = std.Io.Dir.cwd();
    if (cwd.readFileAlloc(io, path, gpa, .limited(1 << 16))) |old| {
        defer gpa.free(old);
        if (std.mem.eql(u8, old, text.written())) return;
    } else |_| {}
    // Another tishtrya may read it now, so it must appear at once.
    var random: [8]u8 = undefined;
    io.random(&random);
    const temporary = try std.fmt.allocPrint(gpa, "{s}.{x}", .{ path, &random });
    defer gpa.free(temporary);
    try cwd.createDirPath(io, std.fs.path.dirname(path).?);
    try cwd.writeFile(io, .{ .sub_path = temporary, .data = text.written() });
    errdefer cwd.deleteFile(io, temporary) catch {};
    try cwd.rename(temporary, cwd, path, io);
}

test "runners come back, and a damaged list does no harm" {
    const analysis = @import("analysis.zig");
    const nl = @import("netlist.zig");
    const run = @import("run.zig");
    const io = std.testing.io;
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var folder = std.testing.tmpDir(.{});
    defer folder.cleanup();
    const cache = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}", .{&folder.sub_path});

    var problem: nl.Problem = .{};
    var environ: std.process.Environ.Map = .init(arena);
    const n = try nl.load(arena, @import("serve.zig").test_design, &problem);
    const a = try analysis.analyse(arena, &n, &problem);
    var o: run.Options = .{ .clocks = 0 };
    try o.clock_names.append(arena, "clk");
    const r = try run.load(io, arena, &environ, &n, &a, &o, &problem);
    const path = try pathOf(arena, cache, &r.plain.?);

    var first: Predictor = try .init(io, arena, &r, null, &problem);
    defer first.deinit();
    load(io, path, &first); // there is none
    try std.testing.expectEqual(0, first.count());
    save(io, path, &first); // nothing to keep
    first.addRunner(0);
    save(io, path, &first);

    var second: Predictor = try .init(io, arena, &r, null, &problem);
    defer second.deinit();
    load(io, path, &second);
    try std.testing.expectEqualSlices(bool, first.runners, second.runners);

    for ([_][]const u8{ "", "something else", title ++ "x\n", title ++ "99999\n" }) |text| {
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = text });
        var third: Predictor = try .init(io, arena, &r, null, &problem);
        defer third.deinit();
        load(io, path, &third);
        try std.testing.expectEqual(0, third.count());
    }
}
