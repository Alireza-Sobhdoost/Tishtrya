// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! `tishtrya prove`: finds registers whose old value never matters.
//!
//!     for i in balls'range loop
//!         if balls(i).present then
//!             dx := x - balls(i).x;            -- always a new value first
//!             if dx >= 0 and dx < 16 then ...
//!
//! `dx` keeps its value between clocks, so it is a register.  But nothing ever sees the
//! old value.  We call such a register fleeting.  If its predicted value is wrong, the
//! piece of time that begins with it is right all the same.
//!
//! This is not a guess: Yosys proves it.  The logic that the register reaches is there
//! twice, with different old values.  Numbers that go into this logic from elsewhere can
//! have any value at all.  Two things must then always hold:
//!
//!   1. All other registers, memories and outputs get the same from both.
//!   2. The register itself either gets the same new value in both, or keeps its old
//!      value in both.  doubt.zig needs this to find out the value when somebody asks.
//!
//! What cannot be proven, or not in time, is treated like every other register.
const std = @import("std");
const Allocator = std.mem.Allocator;
const nl = @import("netlist.zig");
const Bit = nl.Bit;
const Cell = nl.Cell;

pub const usage =
    \\       tishtrya prove NETLIST.json
    \\
    \\Find registers whose old value never matters, and write that into the netlist.
    \\Pieces of time then need not predict them.  tishtrya netlist does this.
    \\
;

const none = std.math.maxInt(u32);
/// Seconds for one proof, and after which no other one begins.
const one_proof = "10";
const all_proofs = 20;
/// So many registers are tried at most.
const most = 64;

/// `yosys` is the program that does the proofs.
pub fn run(io: std.Io, arena: Allocator, path: []const u8, yosys: []const u8, environ: *const std.process.Environ.Map, problem: *nl.Problem) !void {
    const cwd = std.Io.Dir.cwd();
    const text = cwd.readFileAlloc(io, path, arena, .limited(1 << 32)) catch |e| {
        problem.text = try std.fmt.allocPrint(arena, "cannot read it: {s}", .{@errorName(e)});
        return error.BadNetlist;
    };
    const n = try nl.load(arena, text, problem);
    var p: Prover = try .init(io, arena, &n, try std.fmt.allocPrint(arena, "{s}.proof", .{path}));
    p.yosys = yosys;
    p.environ = try @import("tools.zig").surroundings(arena, environ, yosys);
    const found = try p.find();
    if (found.len == 0) return;
    var out: std.Io.Writer.Allocating = .init(arena);
    try out.writer.writeAll("{\n  \"" ++ nl.fleeting_key ++ "\": [");
    for (found, 0..) |i, k| try out.writer.print("{s}{f}", .{ if (k == 0) "" else ", ", std.json.fmt(n.cells[i].name, .{}) });
    try out.writer.writeAll("],");
    try out.writer.writeAll(text[std.mem.indexOfScalar(u8, text, '{').? + 1 ..]);
    try cwd.writeFile(io, .{ .sub_path = path, .data = out.written() });
}

const Prover = struct {
    io: std.Io,
    yosys: []const u8 = "yosys",
    environ: ?*const std.process.Environ.Map = null,
    arena: Allocator,
    n: *const nl.Netlist,
    /// Where the question for Yosys goes.
    path: []const u8,
    /// The cells that read each net.
    users: []std.ArrayList(u32),
    /// The cell that makes each net, or none.
    driver: []u32,
    in_port: []bool,

    fn init(io: std.Io, arena: Allocator, n: *const nl.Netlist, path: []const u8) !Prover {
        const users = try arena.alloc(std.ArrayList(u32), n.names.len);
        @memset(users, .empty);
        const driver = try arena.alloc(u32, n.names.len);
        @memset(driver, none);
        for (n.cells, 0..) |*c, i| for (c.pins) |p| if (p.output) for (p.bits) |b| if (!b.isConst()) {
            driver[@intFromEnum(b)] = @intCast(i);
        };
        for (n.cells, 0..) |*c, i| for (c.pins) |p| if (!p.output) for (p.bits) |b| if (!b.isConst()) {
            const list = &users[@intFromEnum(b)];
            if (list.items.len == 0 or list.items[list.items.len - 1] != i) try list.append(arena, @intCast(i));
        };
        const in_port = try arena.alloc(bool, n.names.len);
        @memset(in_port, false);
        for (n.ports) |p| if (!p.input) for (p.bits) |b| if (!b.isConst()) {
            in_port[@intFromEnum(b)] = true;
        };
        return .{ .io = io, .arena = arena, .n = n, .path = path, .users = users, .driver = driver, .in_port = in_port };
    }

    /// Each register is proven alone.  Then it also holds for all of them together: change
    /// the old values one after the other, and nothing else changes in any of these steps.
    fn find(p: *Prover) ![]const u32 {
        var candidates: std.ArrayList(u32) = .empty;
        for (p.n.cells, 0..) |*c, i| if (p.isCandidate(c)) try candidates.append(p.arena, @intCast(i));
        const some = candidates.items[0..@min(most, candidates.items.len)];
        const proven = try p.arena.alloc(bool, some.len);
        @memset(proven, false);
        var work: Work = .{ .p = p, .candidates = some, .proven = proven, .start = std.Io.Clock.awake.now(p.io) };
        const processors = std.Thread.getCpuCount() catch 1;
        var threads: [8]std.Thread = undefined;
        var count: usize = 0;
        while (count < @min(threads.len, processors / 2, some.len -| 1)) : (count += 1)
            threads[count] = std.Thread.spawn(.{}, Work.run, .{&work}) catch break;
        work.run();
        for (threads[0..count]) |t| t.join();
        var found: std.ArrayList(u32) = .empty;
        for (some, proven) |i, yes| if (yes) try found.append(p.arena, i);
        return found.items;
    }

    const Work = struct {
        p: *const Prover,
        candidates: []const u32,
        proven: []bool,
        start: std.Io.Timestamp,
        next: std.atomic.Value(usize) = .init(0),

        fn run(w: *Work) void {
            while (w.start.untilNow(w.p.io, .awake).toNanoseconds() < all_proofs * std.time.ns_per_s) {
                const i = w.next.fetchAdd(1, .monotonic);
                if (i >= w.candidates.len) return;
                w.proven[i] = w.p.isProven(w.candidates[i]) catch false;
            }
        }
    };

    /// Only a register whose readers can all choose something else instead.  For any
    /// other one the proof would fail anyway.
    fn isCandidate(p: *const Prover, c: *const Cell) bool {
        switch (c.kind) {
            .dff, .dffe, .adff, .adffe, .sdff, .sdffe, .sdffce => {},
            else => return false,
        }
        var read = false;
        for (c.pin("Q")) |b| {
            if (p.in_port[@intFromEnum(b)]) return false;
            for (p.users[@intFromEnum(b)].items) |i| {
                const user = &p.n.cells[i];
                if (user.kind != .mux and user.kind != .pmux) return false;
                if (std.mem.indexOfScalar(Bit, user.pin("S"), b) != null) return false;
                read = true;
            }
        }
        return read;
    }

    fn isProven(p: *const Prover, register: u32) !bool {
        var scratch: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
        defer scratch.deinit();
        const arena = scratch.allocator();
        var q: Question = .{ .arena = arena, .p = p, .next = @intCast(p.n.names.len), .copy_of = try arena.alloc(u32, p.n.names.len) };
        const text = try q.write(register) orelse return false;
        const cwd = std.Io.Dir.cwd();
        const path = try std.fmt.allocPrint(arena, "{s}{d}", .{ p.path, register });
        try cwd.writeFile(p.io, .{ .sub_path = path, .data = text });
        defer cwd.deleteFile(p.io, path) catch {};
        // Without its folder: a space in there would end the name for Yosys.
        const script = try std.fmt.allocPrint(arena, "read_json {s}; opt_clean; memory_map; opt -full; sat -verify -prove ok 1 -timeout " ++ one_proof ++ " proof", .{std.fs.path.basename(path)});
        const result = std.process.run(arena, p.io, .{ .argv = &.{ p.yosys, "-q", "-p", script }, .environ_map = p.environ, .cwd = if (std.fs.path.dirname(path)) |d| .{ .path = d } else .inherit }) catch return false;
        return result.term == .exited and result.term.exited == 0;
    }
};

/// The two copies as a netlist for Yosys.
const Question = struct {
    arena: Allocator,
    p: *const Prover,
    /// The next free net
    next: u32,
    /// For every net that the register reaches: the same net in the second copy.
    copy_of: []u32,
    cells: std.Io.Writer.Allocating = undefined,
    count: u32 = 0,
    read: std.ArrayList(Bit) = .empty,
    made: std.AutoHashMapUnmanaged(Bit, void) = .empty,

    /// Returns null if this logic cannot be asked about.
    fn write(q: *Question, register: u32) !?[]const u8 {
        const n = q.p.n;
        q.cells = .init(q.arena);
        @memset(q.copy_of, none);

        // 1. what the register reaches
        var todo: std.ArrayList(Bit) = .empty;
        for (n.cells[register].pin("Q")) |b| try q.double(b, &todo);
        const reached = try q.arena.alloc(bool, n.cells.len);
        @memset(reached, false);
        while (todo.pop()) |b| for (q.p.users[@intFromEnum(b)].items) |i| {
            const c = &n.cells[i];
            if (reached[i] or c.kind.isRegister()) continue;
            reached[i] = true;
            if (!isAskable(c)) return null;
            for (c.pins) |x| if (x.output) for (x.bits) |y| try q.double(y, &todo);
        };

        // 2. both copies of it
        for (n.cells, reached) |*c, r| if (r) {
            try q.logic(c, false);
            try q.logic(c, true);
        };

        // 3. what must be the same
        var one: std.ArrayList(Bit) = .empty;
        var two: std.ArrayList(Bit) = .empty;
        var holds: std.ArrayList(Bit) = .empty;
        for (n.ports) |x| if (!x.input) try q.compare(x.bits, &one, &two);
        for (n.cells, reached, 0..) |*c, r, i| {
            if (r) continue;
            for (c.pins) |x| {
                if (x.output) continue;
                if (i != register or !std.mem.eql(u8, x.name, "D")) {
                    try q.compare(x.bits, &one, &two);
                    continue;
                }
                const old = c.pin("Q");
                const same = try q.equal(x.bits, try q.second(x.bits));
                const kept = try q.binary("$and", try q.equal(x.bits, old), try q.equal(try q.second(x.bits), try q.second(old)));
                try holds.append(q.arena, try q.binary("$or", same, kept));
            }
        }
        if (one.items.len != 0) try holds.append(q.arena, try q.equal(one.items, two.items));
        const ok = q.new();
        try q.cell("$reduce_and", &.{ .{ .name = "A_SIGNED", .value = "0" }, .{ .name = "A_WIDTH", .value = try q.number(holds.items.len) }, .{ .name = "Y_WIDTH", .value = "1" } }, &.{
            .{ .name = "A", .output = false, .bits = holds.items },
            .{ .name = "Y", .output = true, .bits = &.{ok} },
        });

        // 4. the logic of single bits before it.  Without it, a signal and its opposite
        // could both be 1.  Its cells add to the list while it is read.
        var k: usize = 0;
        while (k < q.read.items.len) : (k += 1) {
            const b = q.read.items[k];
            if (q.made.contains(b) or @intFromEnum(b) >= n.names.len) continue;
            const i = q.p.driver[@intFromEnum(b)];
            if (i == none or n.cells[i].kind.isRegister()) continue;
            for (n.cells[i].pins) |x| {
                if (x.bits.len > 1) break;
            } else try q.logic(&n.cells[i], false);
        }

        var out: std.Io.Writer.Allocating = .init(q.arena);
        const w = &out.writer;
        try w.writeAll("{\"modules\":{\"proof\":{\"attributes\":{},\"ports\":{\"any\":{\"direction\":\"input\",\"bits\":[");
        var first = true;
        for (q.read.items) |b| {
            // Every net once
            if ((try q.made.getOrPut(q.arena, b)).found_existing) continue;
            if (!first) try w.writeByte(',');
            first = false;
            try w.print("{d}", .{@intFromEnum(b) + 2});
        }
        try w.print("]}},\"ok\":{{\"direction\":\"output\",\"bits\":[{d}]}}}},\"cells\":{{{s}}},\"netnames\":{{}}}}}}}}", .{ @intFromEnum(ok) + 2, q.cells.written() });
        return out.written();
    }

    /// Yosys must calculate what our engine calculates, also in cases that never happen.
    fn isAskable(c: *const Cell) bool {
        return switch (c.kind) {
            .div, .mod, .divfloor, .modfloor => false,
            .mem_v2 => c.param("WR_PORTS") == 0 and c.param("OFFSET") == 0 and c.param("ABITS") <= 12,
            else => true,
        };
    }

    fn double(q: *Question, b: Bit, todo: *std.ArrayList(Bit)) !void {
        if (b.isConst() or q.copy_of[@intFromEnum(b)] != none) return;
        q.copy_of[@intFromEnum(b)] = @intFromEnum(q.new());
        try todo.append(q.arena, b);
    }

    fn new(q: *Question) Bit {
        defer q.next += 1;
        return @enumFromInt(q.next);
    }

    /// The same nets in the second copy.
    fn second(q: *Question, bits: []const Bit) ![]const Bit {
        const to = try q.arena.dupe(Bit, bits);
        for (to) |*b| if (!b.isConst() and q.copy_of[@intFromEnum(b.*)] != none) {
            b.* = @enumFromInt(q.copy_of[@intFromEnum(b.*)]);
        };
        return to;
    }

    fn compare(q: *Question, bits: []const Bit, one: *std.ArrayList(Bit), two: *std.ArrayList(Bit)) !void {
        for (bits, try q.second(bits)) |a, b| if (a != b) {
            try one.append(q.arena, a);
            try two.append(q.arena, b);
        };
    }

    fn logic(q: *Question, c: *const Cell, copy: bool) !void {
        const pins = try q.arena.dupe(nl.Pin, c.pins);
        if (copy) for (pins) |*x| {
            x.bits = try q.second(x.bits);
        };
        const it: Cell = .{ .name = "", .kind = c.kind, .pins = pins, .params = c.params };
        switch (c.kind) {
            // Our engine takes the first select bit that is 1.
            .pmux => {
                const s = it.pin("S");
                const width = it.pin("A").len;
                var otherwise = it.pin("A");
                var i = s.len;
                while (i > 0) {
                    i -= 1;
                    const y = try q.arena.alloc(Bit, width);
                    for (y) |*b| b.* = q.new();
                    const to = if (i == 0) it.pin("Y") else y;
                    try q.cell("$mux", &.{.{ .name = "WIDTH", .value = try q.number(width) }}, &.{
                        .{ .name = "A", .output = false, .bits = otherwise },
                        .{ .name = "B", .output = false, .bits = it.pin("B")[i * width ..][0..width] },
                        .{ .name = "S", .output = false, .bits = s[i..][0..1] },
                        .{ .name = "Y", .output = true, .bits = to },
                    });
                    otherwise = to;
                }
            },
            // Outside, a memory gives 0.
            .mem_v2 => {
                const params = try q.arena.dupe(nl.Param, c.params);
                const size = @max(c.param("SIZE"), @as(u32, 1) << @intCast(c.param("ABITS")));
                for (params) |*x| {
                    if (std.mem.eql(u8, x.name, "MEMID")) x.value = try std.fmt.allocPrint(q.arena, "\\m{d}", .{q.count});
                    if (std.mem.eql(u8, x.name, "SIZE")) x.value = try q.number(size);
                    if (!std.mem.eql(u8, x.name, "INIT")) continue;
                    const contents = try q.arena.alloc(u8, size * c.param("WIDTH"));
                    @memset(contents, '0');
                    const known = @min(contents.len, x.value.len);
                    for (contents[contents.len - known ..], x.value[x.value.len - known ..]) |*to, from| to.* = if (from == '1') '1' else '0';
                    x.value = contents;
                }
                try q.cell("$mem_v2", params, pins);
            },
            .shiftx => try q.cell("$shift", c.params, pins),
            else => try q.cell(try std.fmt.allocPrint(q.arena, "${s}", .{@tagName(c.kind)}), c.params, pins),
        }
    }

    fn equal(q: *Question, a: []const Bit, b: []const Bit) !Bit {
        return q.compared("$eq", a, b);
    }

    fn binary(q: *Question, kind: []const u8, a: Bit, b: Bit) !Bit {
        return q.compared(kind, &.{a}, &.{b});
    }

    fn compared(q: *Question, kind: []const u8, a: []const Bit, b: []const Bit) !Bit {
        const y = q.new();
        try q.cell(kind, &.{
            .{ .name = "A_SIGNED", .value = "0" },
            .{ .name = "B_SIGNED", .value = "0" },
            .{ .name = "A_WIDTH", .value = try q.number(a.len) },
            .{ .name = "B_WIDTH", .value = try q.number(b.len) },
            .{ .name = "Y_WIDTH", .value = "1" },
        }, &.{
            .{ .name = "A", .output = false, .bits = a },
            .{ .name = "B", .output = false, .bits = b },
            .{ .name = "Y", .output = true, .bits = &.{y} },
        });
        return y;
    }

    fn cell(q: *Question, kind: []const u8, params: []const nl.Param, pins: []const nl.Pin) !void {
        const w = &q.cells.writer;
        try w.print("{s}\"$c{d}\":{{\"type\":\"{s}\",\"parameters\":{{", .{ if (q.count == 0) "" else ",", q.count, kind });
        q.count += 1;
        for (params, 0..) |x, i| try w.print("{s}\"{s}\":{f}", .{ if (i == 0) "" else ",", x.name, std.json.fmt(x.value, .{}) });
        try w.writeAll("},\"attributes\":{},\"port_directions\":{");
        for (pins, 0..) |x, i| try w.print("{s}\"{s}\":\"{s}\"", .{ if (i == 0) "" else ",", x.name, if (x.output) "output" else "input" });
        try w.writeAll("},\"connections\":{");
        for (pins, 0..) |x, i| {
            try w.print("{s}\"{s}\":[", .{ if (i == 0) "" else ",", x.name });
            for (x.bits, 0..) |b, k| {
                if (k != 0) try w.writeByte(',');
                // An unknown bit is 0 in our engine.  Net numbers 0 and 1 are not allowed.
                if (b.isConst()) try w.writeAll(if (b == .one) "\"1\"" else "\"0\"") else {
                    try w.print("{d}", .{@intFromEnum(b) + 2});
                    if (x.output) try q.made.put(q.arena, b, {}) else try q.read.append(q.arena, b);
                }
            }
            try w.writeByte(']');
        }
        try w.writeAll("}}");
    }

    /// Parameters are binary text.
    fn number(q: *Question, x: usize) ![]const u8 {
        return std.fmt.allocPrint(q.arena, "{b}", .{x});
    }
};
