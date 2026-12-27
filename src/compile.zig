// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Turns the logic of a design into machine code.
//!
//! The steps are put in depth-first order, so that steps that work on the same
//! result are neighbours, and that row is cut into groups.  Every cut is safe:
//! a step only ever needs earlier steps.  A group is one function.  It runs when
//! something it reads has changed, and values that only it uses never leave it.
//!
//! The functions are written as Zig code, built into a library by the Zig
//! compiler and kept in ~/.cache/tishtrya, so that a design is built only once.
//! Registers and memory writes become code too, see writeEdges().
//!
//! Many results are never used: a register that is not enabled ignores its
//! input.  Steps that only feed such inputs are "lazy".  Their groups are marked
//! as usual when something changes, but run only when a register or memory is
//! about to take the result.
const std = @import("std");
const system = @import("system.zig");
const Allocator = std.mem.Allocator;
const nl = @import("netlist.zig");
const cuts = @import("cuts.zig");
const gates = @import("gates.zig");
const engine = @import("engine.zig");
const Engine = engine.Engine;
const Operand = engine.Operand;
const Step = engine.Step;

const operations = @embedFile("operations.zig");

pub const Options = struct {
    /// The most steps in a group.  100 was fastest for Butterfly-Escape, see
    /// bench/README.md.
    group: u32 = 100,
    zig: []const u8 = "zig",
    /// Folder for the built designs.
    cache: []const u8,
    /// Do not say how long it took.
    quiet: bool = false,
};

const none = std.math.maxInt(u32);

/// From now on the engine runs the compiled code.  Without a record, all groups
/// get the same size.
pub fn apply(io: std.Io, arena: Allocator, e: *Engine, record: ?*const cuts.Record, o: *const Options, problem: *nl.Problem) !void {
    var c: Compiler = try .prepare(arena, e, record, o.group);
    try c.write();
    const path = try build(io, arena, c.out.written(), o, problem);

    var library = system.Library.open(path) catch return fail(arena, problem, "cannot open {s}", .{path});
    const groups = library.lookup([*]const engine.Group, "groups") orelse return fail(arena, problem, "{s} is damaged", .{path});

    const edges = library.lookup(engine.Edges, "edges") orelse return fail(arena, problem, "{s} is damaged", .{path});

    // The engine now wakes groups where it woke steps.
    const memories = try arena.dupe(engine.Memory, e.memories);
    for (memories) |*m| m.readers = try c.groupsOf(m.readers);
    e.memories = memories;
    e.users = c.group_users;
    e.groups = groups[0..c.eager_groups];
    e.group_sizes = c.group_sizes.items;
    e.active = try arena.alloc(u64, engine.wordsFor(c.group_sizes.items.len));
    @memset(e.active, 0);
    e.pending = try arena.alloc(u64, c.pending);
    @memset(e.pending, 0);
    e.lazy_steps = &e.pending[c.lazy_steps];
    e.edges = edges;
    e.mode = .compiled;
}

fn fail(arena: Allocator, problem: *nl.Problem, comptime fmt: []const u8, args: anytype) error{ OutOfMemory, BadNetlist } {
    problem.text = try std.fmt.allocPrint(arena, fmt, args);
    return error.BadNetlist;
}

/// Builds the library, unless an earlier run did.  Returns its path.
fn build(io: std.Io, arena: Allocator, source: []const u8, o: *const Options, problem: *nl.Problem) ![]const u8 {
    const flags = [_][]const u8{ "-dynamic", "-OReleaseFast", "-fstrip", "-mcpu=native" };
    var hash: std.crypto.hash.sha2.Sha256 = .init(.{});
    for ([_][]const u8{ source, operations, o.zig, @import("builtin").zig_version_string }) |s| {
        hash.update(s);
        hash.update("\x00");
    }
    for (flags) |f| hash.update(f);
    // The code is made for this very processor, and a home folder can be shared.
    const cpu = std.zig.system.resolveTargetQuery(io, .{}) catch @import("builtin").target;
    hash.update(cpu.cpu.model.name);
    hash.update(std.mem.asBytes(&cpu.cpu.features.ints));

    const folder = try std.fmt.allocPrint(arena, "{s}/{x}", .{ o.cache, hash.finalResult()[0..16] });
    const library = try std.fmt.allocPrint(arena, "{s}/design.so", .{folder});
    const cwd = std.Io.Dir.cwd();
    if (cwd.access(io, library, .{})) |_| return library else |_| {}

    // Another tishtrya may be building the same design: only the rename at the
    // end makes the library visible, and both would write the same thing.
    var random: [8]u8 = undefined;
    io.random(&random);
    const temporary = try std.fmt.allocPrint(arena, "{s}/{x}.so", .{ folder, &random });
    const design = try std.fmt.allocPrint(arena, "{s}/design.zig", .{folder});
    writeSources(io, arena, folder, design, source) catch |err|
        return fail(arena, problem, "cannot write to {s}: {s}", .{ folder, @errorName(err) });

    const start = std.Io.Clock.awake.now(io);
    const emit = try std.fmt.allocPrint(arena, "-femit-bin={s}", .{temporary});
    const result = std.process.run(arena, io, .{
        .argv = try std.mem.concat(arena, []const u8, &.{ &.{ o.zig, "build-lib", design, emit }, &flags }),
    }) catch |err| return fail(arena, problem, "cannot start the Zig compiler ({s}): {s}; choose its folder in the settings, or set ZIG to its path", .{ o.zig, @errorName(err) });
    if (result.term != .exited or result.term.exited != 0)
        return fail(arena, problem, "the Zig compiler failed on {s}:\n{s}", .{ design, result.stderr[0..@min(result.stderr.len, 2000)] });
    try cwd.rename(temporary, cwd, library, io);
    if (!o.quiet) std.debug.print("design compiled in {d:.1} s\n", .{@as(f64, @floatFromInt(start.untilNow(io, .awake).toNanoseconds())) / 1e9});
    return library;
}

fn writeSources(io: std.Io, arena: Allocator, folder: []const u8, design: []const u8, source: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, folder);
    try writeWhole(io, arena, design, source);
    try writeWhole(io, arena, try std.fmt.allocPrint(arena, "{s}/operations.zig", .{folder}), operations);
}

/// Writes a file that others may be reading: they see all of it or the one before.
pub fn writeWhole(io: std.Io, arena: Allocator, path: []const u8, data: []const u8) !void {
    const cwd = std.Io.Dir.cwd();
    var random: [8]u8 = undefined;
    io.random(&random);
    const temporary = try std.fmt.allocPrint(arena, "{s}.{x}", .{ path, &random });
    try cwd.writeFile(io, .{ .sub_path = temporary, .data = data });
    try cwd.rename(temporary, cwd, path, io);
}

pub const Compiler = struct {
    arena: Allocator,
    e: *const Engine,
    out: std.Io.Writer.Allocating,

    /// For every word of the value array: the value it belongs to.
    values: []Value = &.{},
    /// Steps in the order in which the code runs them.  Steps that nothing
    /// needs are left out.
    order: std.ArrayList(u32) = .empty,
    /// The group of every step.
    group_of: []u32 = &.{},
    group_sizes: std.ArrayList(u32) = .empty,
    /// Groups that read each slot.
    group_users: [][]const u32 = &.{},
    scopes: u32 = 0,
    /// Pending words in use.
    pending: u32,
    /// Pending word that counts the lazy steps, for the statistics.
    lazy_steps: u32 = 0,
    banks: std.ArrayList(Bank) = .empty,
    /// Conditions that keep whole rows of banks from being calculated, see gates.zig.
    gates: []const gates.Gate = &.{},
    /// Where a new group must start in `order`.
    cuts: std.ArrayList(usize) = .empty,
    /// Steps and groups before this are always calculated, the rest is lazy.
    eager_steps: usize = 0,
    eager_groups: u32 = 0,
    /// The first lazy ones, up to here, are the conditions behind gates.  These groups end
    /// with a whole word of active bits, like the eager ones.
    condition_steps: usize = 0,
    condition_groups: u32 = 0,

    const Value = struct {
        first: u32 = none,
        width: u32 = 0,
        /// The step that calculates it, if any.
        step: u32 = none,
        /// A register, memory, clock or output of the design reads it.
        kept: bool = false,
        /// Last block of code in which it got a name.
        named_in: u32 = 0,
    };

    /// The simple parts of conditions, to be watched for a record.
    pub fn simpleParts(arena: Allocator, e: *const Engine) ![]const engine.Level {
        var c: Compiler = .{ .arena = arena, .e = e, .out = .init(arena), .pending = 0 };
        try c.findValues();
        try c.makeBanks();
        return gates.watch(&c);
    }

    /// Everything but the code itself.  cuda.zig uses this too.
    pub fn prepare(arena: Allocator, e: *const Engine, record: ?*const cuts.Record, most: u32) !Compiler {
        var c: Compiler = .{ .arena = arena, .e = e, .out = .init(arena), .pending = @intCast(e.pending.len) };
        try c.findValues();
        try c.makeBanks();
        try gates.find(&c, record);
        try c.sortSteps();
        try c.makeGroups(most, if (record) |r| try c.chooseCuts(r, most) else null);
        return c;
    }

    fn findValues(c: *Compiler) !void {
        const e = c.e;
        c.values = try c.arena.alloc(Value, e.values.len);
        @memset(c.values, .{});
        for (e.inputs) |*p| c.addValue(p.word, p.value.width, none);
        for (e.registers) |*r| c.addValue(r.q, r.d.width, none);
        for (e.frozen) |f| c.addValue(f.q, f.width, none);
        for (e.steps, 0..) |*s, i| c.addValue(s.y, s.y_width, @intCast(i));
    }

    fn addValue(c: *Compiler, first: u32, width: u32, step: u32) void {
        for (c.values[first..][0..engine.wordsFor(width)]) |*v| v.* = .{ .first = first, .width = width, .step = step };
    }

    pub fn valueOf(c: *Compiler, p: *const Operand.Piece) *Value {
        return &c.values[c.values[p.word].first];
    }

    /// Registers that always act together (same clock, enable and resets), or one
    /// write port of a memory.
    pub const Bank = struct {
        clock: u32,
        rising: bool,
        registers: std.ArrayList(u32) = .empty,
        write: ?u32 = null,
        /// Zig code that tells whether it takes its inputs.
        due: []const u8 = "",
        /// Pending word that remembers it.
        due_word: u32 = 0,
        /// Its number in `gates`.  Banks with the same one are next to each other.
        gate: u32 = none,
    };

    /// The banks of one clock edge that have the same gate, or none.
    pub const Row = struct { gate: ?*const gates.Gate, banks: []Bank, first: usize };

    pub fn rows(c: *const Compiler, clock: usize, rising: bool) ![]const Row {
        var list: std.ArrayList(Row) = .empty;
        const all = c.banks.items;
        var from: usize = 0;
        while (from < all.len) {
            var to = from + 1;
            while (to < all.len and all[to].gate == all[from].gate and all[to].clock == all[from].clock and all[to].rising == all[from].rising) to += 1;
            if (all[from].clock == clock and all[from].rising == rising)
                try list.append(c.arena, .{ .gate = if (all[from].gate == none) null else &c.gates[all[from].gate], .banks = all[from..to], .first = from });
            from = to;
        }
        return list.items;
    }

    fn makeBanks(c: *Compiler) !void {
        const e = c.e;
        c.lazy_steps = c.newPending(1);
        for (e.clocks, 0..) |*k, clock| for ([_]bool{ true, false }, [_]*const engine.Clock.Users{ &k.rising, &k.falling }) |rising, users| {
            var banks: std.StringArrayHashMapUnmanaged(Bank) = .empty;
            for (users.registers) |i| {
                const due = try c.dueText(&e.registers[i]);
                const bank = try banks.getOrPut(c.arena, due);
                if (!bank.found_existing) bank.value_ptr.* = .{ .clock = @intCast(clock), .rising = rising, .due = due, .due_word = c.newPending(1) };
                try bank.value_ptr.registers.append(c.arena, i);
            }
            try c.banks.appendSlice(c.arena, banks.values());
            for (users.writes) |i| try c.banks.append(c.arena, .{ .clock = @intCast(clock), .rising = rising, .write = i });
        };
    }

    fn dueText(c: *Compiler, r: *const engine.Register) ![]const u8 {
        var text: std.Io.Writer.Allocating = .init(c.arena);
        const w = &text.writer;
        if (r.async_reset) |*l| try c.writeLevel(w, l, false) else try w.writeAll("true");
        try w.writeAll(" and (");
        if (r.enable) |*l| try c.writeLevel(w, l, true) else try w.writeAll("true");
        if (r.sync_reset) |*l| if (!r.enable_first) {
            try w.writeAll(" or ");
            try c.writeLevel(w, l, true);
        };
        try w.writeAll(")");
        return text.written();
    }

    fn sortSteps(c: *Compiler) !void {
        const e = c.e;
        const seen = try c.arena.alloc(bool, e.steps.len);
        @memset(seen, false);
        // Always needed: whatever decides if and when something happens.
        for (e.clocks) |*k| try c.keep(&k.from, seen);
        for (e.registers) |*r| for ([_]?engine.Level{ r.sync_reset, r.async_reset }) |level| if (level) |l| try c.keep(&l.from, seen);
        for (c.banks.items) |*b| if (b.gate == none and b.write == null) if (e.registers[b.registers.items[0]].enable) |*l| try c.keep(&l.from, seen);
        for (c.gates) |*g| for (g.parts) |*l| try c.keep(&l.from, seen);
        for (e.registers) |*r| if (r.load) |*o| try c.keep(o, seen);
        for (e.writes) |*w| try c.keep(&w.enable, seen);
        for (e.outputs) |*p| try c.keep(&p.value, seen);
        c.eager_steps = c.order.items.len;
        // Then the conditions behind each gate, needed only while it is open.
        for (c.gates, 0..) |_, gate| {
            try c.cuts.append(c.arena, c.order.items.len);
            for (c.banks.items) |*b| if (b.gate == gate) try c.keep(&e.registers[b.registers.items[0]].enable.?.from, seen);
        }
        c.condition_steps = c.order.items.len;
        for (c.banks.items) |*b| {
            try c.cuts.append(c.arena, c.order.items.len);
            for (b.registers.items) |i| try c.keep(&e.registers[i].d, seen);
            if (b.write) |i| for ([_]*const Operand{ &e.writes[i].address, &e.writes[i].data }) |o| try c.keep(o, seen);
        }
    }

    pub const Masks = std.AutoArrayHashMapUnmanaged(u32, u64);

    /// The lazy groups that must be up to date before this bank reads.
    pub fn needs(c: *Compiler, b: *const Bank) !Masks {
        var stack: std.ArrayList(u32) = .empty;
        for (b.registers.items) |i| try c.pushSteps(&stack, &c.e.registers[i].d);
        if (b.write) |i| for ([_]*const Operand{ &c.e.writes[i].address, &c.e.writes[i].data }) |o| try c.pushSteps(&stack, o);
        return c.groupsBehind(&stack);
    }

    /// The same before anybody asks which banks behind an open gate take their inputs.
    pub fn conditionNeeds(c: *Compiler, banks: []const Bank) !Masks {
        var stack: std.ArrayList(u32) = .empty;
        for (banks) |*b| try c.pushSteps(&stack, &c.e.registers[b.registers.items[0]].enable.?.from);
        return c.groupsBehind(&stack);
    }

    fn groupsBehind(c: *Compiler, stack: *std.ArrayList(u32)) !Masks {
        const e = c.e;
        const seen = try c.arena.alloc(bool, e.steps.len);
        defer c.arena.free(seen);
        @memset(seen, false);
        var masks: Masks = .empty;
        while (stack.pop()) |step| {
            const group = c.group_of[step];
            // whatever an eager step needs is eager too
            if (seen[step] or group < c.eager_groups) continue;
            seen[step] = true;
            const mask = try masks.getOrPutValue(c.arena, group / 64, 0);
            mask.value_ptr.* |= @as(u64, 1) << @intCast(group % 64);
            var operands: Operands = .{ .step = &e.steps[step] };
            while (operands.next()) |o| try c.pushSteps(stack, o);
        }
        // Lower groups first: they can wake higher ones.
        const Sort = struct {
            keys: []const u32,
            pub fn lessThan(s: @This(), a: usize, b_: usize) bool {
                return s.keys[a] < s.keys[b_];
            }
        };
        masks.sort(Sort{ .keys = masks.keys() });
        return masks;
    }

    pub fn pushSteps(c: *Compiler, stack: *std.ArrayList(u32), o: *const Operand) !void {
        for (o.pieces) |*p| {
            const step = c.valueOf(p).step;
            if (step != none) try stack.append(c.arena, step);
        }
    }

    /// Adds every step this operand needs, each one after what it needs itself.
    fn keep(c: *Compiler, o: *const Operand, seen: []bool) !void {
        const Visit = struct { step: u32, done: bool };
        var stack: std.ArrayList(Visit) = .empty;
        for (o.pieces) |*p| {
            const v = c.valueOf(p);
            v.kept = true;
            if (v.step != none) try stack.append(c.arena, .{ .step = v.step, .done = false });
        }
        while (stack.pop()) |visit| {
            if (visit.done) {
                try c.order.append(c.arena, visit.step);
                continue;
            }
            if (seen[visit.step]) continue;
            seen[visit.step] = true;
            try stack.append(c.arena, .{ .step = visit.step, .done = true });
            var operands: Operands = .{ .step = &c.e.steps[visit.step] };
            while (operands.next()) |input| for (input.pieces) |*p| {
                const from = c.valueOf(p).step;
                if (from != none and !seen[from]) try stack.append(c.arena, .{ .step = from, .done = false });
            };
        }
    }

    pub const Operands = struct {
        step: *const Step,
        i: usize = 0,

        pub fn next(o: *Operands) ?*const Operand {
            defer o.i += 1;
            return switch (o.i) {
                0 => &o.step.a,
                1 => &o.step.b,
                2 => &o.step.s,
                else => if (o.i - 3 < o.step.choices.len) &o.step.choices[o.i - 3] else null,
            };
        }
    };

    /// Finds the best places to cut.  Returns for every place in `order` whether a
    /// group begins there.
    fn chooseCuts(c: *Compiler, record: *const cuts.Record, most: u32) ![]const bool {
        const e = c.e;
        const n = c.order.items.len;
        const place = try c.arena.alloc(u32, e.steps.len);
        @memset(place, none);
        for (c.order.items, 0..) |step, i| place[step] = @intCast(i);
        const last_use = try c.arena.alloc(u32, n);
        @memset(last_use, 0);
        const reads = try c.arena.alloc([]const u32, n);
        for (c.order.items, 0..) |step, i| {
            var keys: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
            var operands: Operands = .{ .step = &e.steps[step] };
            while (operands.next()) |o| for (o.pieces) |*p| {
                const v = c.valueOf(p);
                try keys.put(c.arena, if (v.step == none) @intCast(n + v.first) else place[v.step], {});
                if (v.step != none) last_use[place[v.step]] = @intCast(i);
            };
            reads[i] = keys.keys();
        }
        const kept = struct {
            fn f(cc: *Compiler, o: *const Operand, places: []const u32, uses: []u32) void {
                for (o.pieces) |*p| {
                    const v = cc.valueOf(p);
                    if (v.step != none) uses[places[v.step]] = cuts.Row.outside;
                }
            }
        }.f;
        for (e.clocks) |*k| kept(c, &k.from, place, last_use);
        for (e.registers) |*r| {
            kept(c, &r.d, place, last_use);
            if (r.load) |*o| kept(c, o, place, last_use);
            for ([_]?engine.Level{ r.enable, r.sync_reset, r.async_reset }) |level| if (level) |l| kept(c, &l.from, place, last_use);
        }
        for (e.writes) |*w| for ([_]*const Operand{ &w.enable, &w.address, &w.data }) |o| kept(c, o, place, last_use);
        for (e.outputs) |*p| kept(c, &p.value, place, last_use);
        const must = try c.arena.alloc(bool, n);
        @memset(must, false);
        for ([_]usize{ c.eager_steps, c.condition_steps }) |i| if (i < n) {
            must[i] = true;
        };
        for (c.cuts.items) |i| if (i < n) {
            must[i] = true;
        };
        return cuts.choose(c.arena, &.{ .steps = c.order.items, .reads = reads, .keys = n + e.values.len, .last_use = last_use, .must = must }, record, most);
    }

    fn makeGroups(c: *Compiler, size: u32, begins: ?[]const bool) !void {
        c.group_of = try c.arena.alloc(u32, c.e.steps.len);
        @memset(c.group_of, none);
        var cut: usize = 0;
        var room: u32 = 0;
        for (c.order.items, 0..) |step, i| {
            if (i == c.eager_steps) c.eager_groups = try c.fillWord();
            if (i == c.condition_steps) {
                _ = try c.fillWord();
                c.condition_groups = @intCast(c.group_sizes.items.len);
            }
            while (cut < c.cuts.items.len and c.cuts.items[cut] <= i) : (cut += 1) room = 0;
            if (if (begins) |b| b[i] or i == 0 else room == 0) {
                try c.group_sizes.append(c.arena, 0);
                room = size;
            }
            room -|= 1;
            c.group_of[step] = @intCast(c.group_sizes.items.len - 1);
            c.group_sizes.items[c.group_sizes.items.len - 1] += 1;
        }
        if (c.eager_steps == c.order.items.len) c.eager_groups = try c.fillWord();
        if (c.condition_steps == c.order.items.len) {
            _ = try c.fillWord();
            c.condition_groups = @intCast(c.group_sizes.items.len);
        }
        c.group_users = try c.arena.alloc([]const u32, c.e.users.len);
        for (c.group_users, c.e.users) |*to, from| to.* = try c.groupsOf(from);
    }

    /// Eager groups, conditions behind gates and the rest start in new words of active bits,
    /// so that each kind can be left alone.  The groups in between are empty.  Returns how
    /// many there were before.
    fn fillWord(c: *Compiler) !u32 {
        const count: u32 = @intCast(c.group_sizes.items.len);
        while (c.group_sizes.items.len % 64 != 0) try c.group_sizes.append(c.arena, 0);
        return count;
    }

    pub fn groupsOf(c: *Compiler, steps: []const u32) ![]u32 {
        var groups: std.AutoArrayHashMapUnmanaged(u32, void) = .empty;
        for (steps) |s| if (c.group_of[s] != none) try groups.put(c.arena, c.group_of[s], {});
        return groups.keys();
    }

    // Writing the code

    fn write(c: *Compiler) !void {
        const w = &c.out.writer;
        try w.writeAll(
            \\// Written by tishtrya.
            \\const op = @import("operations.zig");
            \\const Group = fn (noalias [*]u64, noalias [*]u64) callconv(.c) void;
            \\
        );
        var at: usize = 0;
        for (c.group_sizes.items, 0..) |size, group| {
            if (size == 0) continue;
            const scope = c.newScope();
            try w.print("fn g{d}(noalias v: [*]u64, noalias active: [*]u64) callconv(.c) void {{\n    @setEvalBranchQuota(1000000);\n", .{group});
            var wakes = false;
            for (c.order.items[at..][0..size]) |step| wakes = try c.writeStep(step, @intCast(group), scope) or wakes;
            if (!wakes) try w.writeAll("    _ = active;\n");
            try w.writeAll("}\n");
            at += size;
        }
        // The null is there because an array without anything cannot be exported.
        try w.print("export const groups = [{d}]?*const Group{{", .{c.group_sizes.items.len + 1});
        for (c.group_sizes.items, 0..) |size, group| if (size == 0) try w.writeAll(" null,") else try w.print(" g{d},", .{group});
        try w.writeAll(" null };\nconst sizes = [_]u32{");
        for (c.group_sizes.items) |size| try w.print(" {d},", .{size});
        try w.print(
            \\ 0 }};
            \\/// Brings the lazy groups in `mask` up to date.
            \\fn demand(v: [*]u64, pending: [*]u64, active: [*]u64, word: usize, mask: u64) void {{
            \\    while (active[word] & mask != 0) {{
            \\        const i = @ctz(active[word] & mask);
            \\        active[word] &= ~(@as(u64, 1) << @intCast(i));
            \\        pending[{d}] += sizes[word * 64 + i];
            \\        groups[word * 64 + i].?(v, active);
            \\    }}
            \\}}
            \\
        , .{c.lazy_steps});
        try c.writeEdges();
    }

    pub fn newScope(c: *Compiler) u32 {
        c.scopes += 1;
        return c.scopes;
    }

    /// Gives a name to every value this operand needs that has none yet in
    /// this scope or the one around it.
    fn nameValues(c: *Compiler, o: *const Operand, scope: u32, outer: u32) !void {
        for (o.pieces) |*p| {
            const v = c.valueOf(p);
            if (v.named_in == scope or v.named_in == outer) continue;
            v.named_in = scope;
            try c.out.writer.print("    const x{d} = op.load({d}, v, {d});\n", .{ v.first, v.width, v.first });
        }
    }

    /// Returns whether it can wake another group.
    fn writeStep(c: *Compiler, index: u32, group: u32, scope: u32) !bool {
        const w = &c.out.writer;
        const s = &c.e.steps[index];
        var operands: Operands = .{ .step = s };
        while (operands.next()) |o| try c.nameValues(o, scope, scope);

        try w.print("    const x{d}: u{d} = ", .{ s.y, s.y_width });
        if (s.memory != engine.no_memory) {
            const m = &c.e.memories[s.memory];
            try w.print("op.memory({d}, v, {d}, {d}, {d}, ", .{ m.width, m.base, m.size, m.offset });
            try c.writeOperand(w, &s.a);
            try w.writeAll(")");
        } else if (s.kind == .mux or s.kind == .pmux) {
            for (s.choices, 0..) |*choice, i| {
                try w.writeAll("if (op.bit(");
                try c.writeOperand(w, &s.s);
                try w.print(", {d})) ", .{i});
                try c.writeOperand(w, choice);
                try w.writeAll(" else ");
            }
            try c.writeOperand(w, &s.a);
        } else if (s.kind == .reduce_and and s.a.width == 0) {
            try w.writeAll("1");
        } else {
            try w.print("op.run(.@\"{s}\", {d}, {}, {}, ", .{ @tagName(s.kind), s.y_width, s.signed, s.signed_amount });
            try c.writeOperand(w, &s.a);
            try w.writeAll(", ");
            try c.writeOperand(w, &s.b);
            try w.writeAll(")");
        }
        try w.writeAll(";\n");

        const value = &c.values[s.y];
        value.named_in = scope;
        const users = c.group_users[c.e.slot_of_step[index]];
        var wakes = false;
        for (users) |g| wakes = wakes or g != group;
        if (!wakes) {
            if (value.kept) try w.print("    _ = op.store({d}, v, {d}, x{d});\n", .{ s.y_width, s.y, s.y });
            return false;
        }
        try w.print("    if (op.store({d}, v, {d}, x{d})) {{", .{ s.y_width, s.y, s.y });
        try c.writeWakes(users, group);
        try w.writeAll(" }\n");
        return true;
    }

    fn writeWakes(c: *Compiler, groups: []const u32, except: u32) !void {
        var masks: std.AutoArrayHashMapUnmanaged(u32, u64) = .empty;
        for (groups) |g| if (g != except) {
            const mask = try masks.getOrPutValue(c.arena, g / 64, 0);
            mask.value_ptr.* |= @as(u64, 1) << @intCast(g % 64);
        };
        for (masks.keys(), masks.values()) |word, mask| try c.out.writer.print(" active[{d}] |= 0x{x};", .{ word, mask });
    }

    /// An operand without bits is written as one 0 bit.
    pub fn writeOperand(c: *Compiler, w: *std.Io.Writer, o: *const Operand) !void {
        const width = @max(1, o.width);
        try w.writeAll("(");
        if (width > 64 and o.pieces.len > 8) {
            // Joined at the full width, a number of a few hundred single bits
            // often takes the Zig compiler more than 10 GB.
            try w.print("op.join({d}, .{{", .{width});
            for (o.constant, 0..) |constant, word| {
                if (word != 0) try w.writeAll(", ");
                for (o.pieces) |*p| if (p.to_word == word) {
                    const v = c.valueOf(p);
                    try w.print("op.part(64, {d}, {d}, x{d}, {d}) | ", .{ p.to_shift, @popCount(p.mask), v.first, (p.word - v.first) * 64 + p.shift });
                };
                try w.print("0x{x}", .{constant});
            }
            try w.writeAll(" }))");
            return;
        }
        var i: usize = 0;
        while (i < o.pieces.len) {
            // Pieces end at every 64 bits; join those that continue each other.
            const p = &o.pieces[i];
            const v = c.valueOf(p);
            const from = (p.word - v.first) * 64 + p.shift;
            const to = p.to_word * 64 + p.to_shift;
            var length: u32 = @popCount(p.mask);
            i += 1;
            while (i < o.pieces.len) : (i += 1) {
                const q = &o.pieces[i];
                if (c.valueOf(q) != v or (q.word - v.first) * 64 + q.shift != from + length or
                    q.to_word * 64 + q.to_shift != to + length) break;
                length += @popCount(q.mask);
            }
            if (length == width and length == v.width) {
                try w.print("x{d})", .{v.first});
                return;
            }
            try w.print("op.part({d}, {d}, {d}, x{d}, {d}) | ", .{ width, to, length, v.first, from });
        }
        try w.print("@as(u{d}, ", .{width});
        try writeNumber(w, o.constant);
        try w.writeAll("))");
    }

    fn writeNumber(w: *std.Io.Writer, words: []const u64) !void {
        try w.writeAll("0x0");
        var i = words.len;
        while (i > 0) {
            i -= 1;
            try w.print("{x:0>16}", .{words[i]});
        }
    }

    // Registers and memories

    /// Writes Engine.clockEdges() for this design.  First everything reads its
    /// inputs into the pending words, only then the values change.
    fn writeEdges(c: *Compiler) !void {
        const w = &c.out.writer;
        const e = c.e;
        var moves: std.Io.Writer.Allocating = .init(c.arena);
        var commits: std.Io.Writer.Allocating = .init(c.arena);
        for (e.clocks, 0..) |*k, i| {
            for ([_][]const u8{ "rising", "falling" }, [_]*const engine.Clock.Users{ &k.rising, &k.falling }) |name, users| {
                if (users.registers.len == 0 and users.writes.len == 0) continue;
                try c.writeBanks(name, i, users == &k.rising);
                try moves.writer.print("    if ({s}{d}) read_{s}{d}(v, pending, active);\n", .{ name, i, name, i });
                try commits.writer.print("    if ({s}{d}) changed = write_{s}{d}(v, pending, active) or changed;\n", .{ name, i, name, i });
            }
        }
        const resets = try c.writeResets();

        try w.writeAll(
            \\export fn edges(noalias v: [*]u64, noalias pending: [*]u64, noalias active: [*]u64) callconv(.c) bool {
            \\
        );
        const scope = c.newScope();
        for (e.clocks, 0..) |*k, i| {
            try c.nameValues(&k.from, scope, scope);
            try w.print("    const clock{d}: u64 = ", .{i});
            try c.writeOperand(w, &k.from);
            try w.print(";\n    const moved{d} = clock{d} != v[{d}];\n    _ = &moved{d};\n    v[{d}] = clock{d};\n", .{ i, i, k.previous, i, k.previous, i });
            for ([_][]const u8{ "rising", "falling" }, [_]*const engine.Clock.Users{ &k.rising, &k.falling }, [_][]const u8{ "!=", "==" }) |name, users, sign| {
                if (users.registers.len == 0 and users.writes.len == 0) continue;
                try w.print("    const {s}{d} = moved{d} and clock{d} {s} 0;\n", .{ name, i, i, i, sign });
            }
        }
        for (resets, 0..) |r, i| {
            try c.nameValues(&e.registers[r.registers.items[0]].async_reset.?.from, scope, scope);
            try w.print("    const reset{d} = {s};\n", .{ i, r.condition });
        }
        try w.writeAll(moves.written());
        // Before anything changes.
        for (resets, 0..) |*r, i| if (r.loads) try w.print("    if (reset{d}) read_reset{d}(v, pending);\n", .{ i, i });
        try w.print("    var changed = false;\n{s}", .{commits.written()});
        for (0..resets.len) |i| try w.print("    if (reset{d}) changed = write_reset{d}(v, pending, active) or changed;\n", .{ i, i });
        try w.writeAll("    _ = .{ &changed, v, pending, active };\n    return changed;\n}\n");
    }

    fn writeBanks(c: *Compiler, name: []const u8, clock: usize, rising: bool) !void {
        const w = &c.out.writer;
        const all = try c.rows(clock, rising);
        const quota = "    @setEvalBranchQuota(1000000);\n";
        const values = "(noalias v: [*]u64, noalias pending: [*]u64, noalias active: [*]u64)";
        for (all) |*row| if (row.gate) |g| {
            try w.print("noinline fn read_gate{d}{s} void {{\n{s}", .{ g.word, values, quota });
            try c.writeDemand(try c.conditionNeeds(row.banks));
            for (row.banks) |*bank| try c.writeRead(bank);
            try w.print("    _ = .{{ v, pending, active }};\n}}\nnoinline fn write_gate{d}{s} bool {{\n{s}    var changed = false;\n", .{ g.word, values, quota });
            for (row.banks) |*bank| try c.writeWrite(bank);
            try w.writeAll("    _ = .{ &changed, pending, active };\n    return changed;\n}\n");
        };

        try w.print("fn read_{s}{d}{s} void {{\n{s}", .{ name, clock, values, quota });
        for (all) |*row| {
            const g = row.gate orelse {
                for (row.banks) |*bank| try c.writeRead(bank);
                continue;
            };
            const scope = c.newScope();
            try w.writeAll("    {\n");
            for (g.parts) |*l| try c.nameValues(&l.from, scope, scope);
            if (g.reset) |*l| try c.nameValues(&l.from, scope, scope);
            try w.writeAll("    const open = (");
            for (g.parts, 0..) |*l, i| {
                if (i != 0) try w.writeAll(" and ");
                try c.writeLevel(w, l, true);
            }
            try w.writeAll(")");
            if (g.reset) |*l| {
                try w.writeAll(" or ");
                try c.writeLevel(w, l, true);
            }
            try w.print(";\n    pending[{d}] = @intFromBool(open);\n    if (open) read_gate{d}(v, pending, active);\n    }}\n", .{ g.word, g.word });
        }
        try w.print("    _ = .{{ v, pending, active }};\n}}\n\nfn write_{s}{d}{s} bool {{\n{s}    var changed = false;\n", .{ name, clock, values, quota });
        for (all) |*row| if (row.gate) |g|
            try w.print("    if (pending[{d}] != 0) changed = write_gate{d}(v, pending, active) or changed;\n", .{ g.word, g.word })
        else for (row.banks) |*bank| try c.writeWrite(bank);
        try w.writeAll("    _ = .{ &changed, pending, active };\n    return changed;\n}\n");
    }

    /// Code by which a bank takes its inputs, if it is due.
    fn writeRead(c: *Compiler, bank: *const Bank) !void {
        const w = &c.out.writer;
        const e = c.e;
        const outer = c.newScope();
        const inner = c.newScope();
        try w.writeAll("    {\n");
        if (bank.write) |i| {
            const p = &e.writes[i];
            try c.nameValues(&p.enable, outer, outer);
            try w.print("    const enable: u{d} = ", .{p.data.width});
            try c.writeOperand(w, &p.enable);
            try w.print(";\n    _ = op.store({d}, pending, {d}, enable);\n    if (enable != 0) {{\n", .{ p.data.width, p.pending + 1 + engine.wordsFor(p.data.width) });
            try c.writeDemand(try c.needs(bank));
            try c.nameValues(&p.address, inner, outer);
            try c.nameValues(&p.data, inner, outer);
            try w.print("    pending[{d}] = ", .{p.pending});
            try c.writeOperand(w, &p.address);
            try w.print(";\n    _ = op.store({d}, pending, {d}, ", .{ p.data.width, p.pending + 1 });
            try c.writeOperand(w, &p.data);
            try w.writeAll(");\n    }\n    }\n");
            return;
        }
        const first = &e.registers[bank.registers.items[0]];
        for ([_]?engine.Level{ first.async_reset, first.enable, if (first.enable_first) null else first.sync_reset }) |level|
            if (level) |*l| try c.nameValues(&l.from, outer, outer);
        try w.print("    const due = {s};\n    pending[{d}] = @intFromBool(due);\n    if (due) {{\n", .{ bank.due, bank.due_word });
        try c.writeDemand(try c.needs(bank));
        for (bank.registers.items) |i| {
            const r = &e.registers[i];
            try c.nameValues(&r.d, inner, outer);
            if (r.sync_reset) |*l| try c.nameValues(&l.from, inner, outer);
            try w.print("    _ = op.store({d}, pending, {d}, ", .{ r.d.width, r.pending });
            if (r.sync_reset) |*l| {
                try w.writeAll("if (");
                try c.writeLevel(w, l, true);
                try w.writeAll(") ");
                try writeNumber(w, r.reset_value);
                try w.writeAll(" else ");
            }
            try c.writeOperand(w, &r.d);
            try w.writeAll(");\n");
        }
        try w.writeAll("    }\n    }\n");
    }

    /// Code by which it changes.
    fn writeWrite(c: *Compiler, bank: *const Bank) !void {
        const w = &c.out.writer;
        const e = c.e;
        if (bank.write) |i| {
            const p = &e.writes[i];
            const m = &e.memories[p.memory];
            const words = engine.wordsFor(m.width);
            try w.print("    if (op.write({d}, v, {d}, {d}, {d}, pending[{d}], op.load({d}, pending, {d}), op.load({d}, pending, {d}))) {{ changed = true;", .{
                m.width, m.base,        m.size,  m.offset,              p.pending,
                m.width, p.pending + 1, m.width, p.pending + 1 + words,
            });
            try c.writeWakes(try c.groupsOf(m.readers), none);
            try w.writeAll(" }\n");
            return;
        }
        try w.print("    if (pending[{d}] != 0) {{\n", .{bank.due_word});
        for (bank.registers.items) |i| {
            const r = &e.registers[i];
            try w.print("    if (op.store({d}, v, {d}, op.load({d}, pending, {d}))) {{ changed = true;", .{ r.d.width, r.q, r.d.width, r.pending });
            try c.writeWakes(c.group_users[r.slot], none);
            try w.writeAll(" }\n");
        }
        try w.writeAll("    }\n");
    }

    fn writeDemand(c: *Compiler, masks: Masks) !void {
        for (masks.keys(), masks.values()) |word, mask| try c.out.writer.print("    demand(v, pending, active, {d}, 0x{x});\n", .{ word, mask });
    }

    const Reset = struct { condition: []const u8, loads: bool = false, registers: std.ArrayList(u32) = .empty };

    /// One function for every signal that resets registers without a clock.
    fn writeResets(c: *Compiler) ![]const Reset {
        const w = &c.out.writer;
        var resets: std.StringArrayHashMapUnmanaged(Reset) = .empty;
        for (c.e.async_registers) |i| {
            var text: std.Io.Writer.Allocating = .init(c.arena);
            try c.writeLevel(&text.writer, &c.e.registers[i].async_reset.?, true);
            const reset = try resets.getOrPutValue(c.arena, text.written(), .{ .condition = text.written() });
            try reset.value_ptr.registers.append(c.arena, i);
            if (c.e.registers[i].load != null) reset.value_ptr.loads = true;
        }
        for (resets.values(), 0..) |*reset, number| {
            if (reset.loads) {
                try w.print("fn read_reset{d}(noalias v: [*]u64, noalias pending: [*]u64) void {{\n    @setEvalBranchQuota(1000000);\n", .{number});
                const scope = c.newScope();
                for (reset.registers.items) |i| if (c.e.registers[i].load) |*o| {
                    try c.nameValues(o, scope, scope);
                    try w.print("    _ = op.store({d}, pending, {d}, ", .{ o.width, c.e.registers[i].pending });
                    try c.writeOperand(w, o);
                    try w.writeAll(");\n");
                };
                try w.writeAll("    _ = .{ v, pending };\n}\n");
            }
            try w.print("fn write_reset{d}(noalias v: [*]u64, noalias pending: [*]const u64, noalias active: [*]u64) bool {{\n    @setEvalBranchQuota(1000000);\n    var changed = false;\n", .{number});
            for (reset.registers.items) |i| {
                const r = &c.e.registers[i];
                try w.print("    if (op.store({d}, v, {d}, ", .{ r.d.width, r.q });
                if (r.load != null) try w.print("op.load({d}, pending, {d})", .{ r.d.width, r.pending }) else try writeNumber(w, r.reset_value);
                try w.writeAll(")) { changed = true;");
                try c.writeWakes(c.group_users[r.slot], none);
                try w.writeAll(" }\n");
            }
            try w.writeAll("    _ = .{ &changed, pending, active };\n    return changed;\n}\n");
        }
        return resets.values();
    }

    /// Whether the signal is at its active level, or, without `active`, not.
    fn writeLevel(c: *Compiler, w: *std.Io.Writer, l: *const engine.Level, active: bool) !void {
        try c.writeOperand(w, &l.from);
        try w.writeAll(if (l.active_high == active) " != 0" else " == 0");
    }

    pub fn newPending(c: *Compiler, words: u32) u32 {
        defer c.pending += words;
        return c.pending;
    }
};
