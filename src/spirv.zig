// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Writes SPIR-V, the language in which every Vulkan driver takes its programs.  Only what
//! shader.zig needs: 32-bit numbers, memory by address, and structured control flow.
//! https://registry.khronos.org/SPIR-V/specs/unified1/SPIRV.html
//!
//! A module is a list of 32-bit words.  Everything has a number, its id, which stands for a
//! type, a constant, a variable or the result of one instruction.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Id = u32;

/// The instructions by their numbers.
pub const Op = enum(u16) {
    MemoryModel = 14,
    EntryPoint = 15,
    ExecutionMode = 16,
    Capability = 17,
    TypeVoid = 19,
    TypeBool = 20,
    TypeInt = 21,
    TypeVector = 23,
    TypeRuntimeArray = 29,
    TypeStruct = 30,
    TypePointer = 32,
    TypeFunction = 33,
    ConstantTrue = 41,
    ConstantFalse = 42,
    Constant = 43,
    Function = 54,
    FunctionEnd = 56,
    FunctionCall = 57,
    Variable = 59,
    Load = 61,
    Store = 62,
    AccessChain = 65,
    Decorate = 71,
    MemberDecorate = 72,
    CompositeConstruct = 80,
    CompositeExtract = 81,
    UConvert = 113,
    Bitcast = 124,
    IAdd = 128,
    ISub = 130,
    IMul = 132,
    UDiv = 134,
    UMod = 137,
    IAddCarry = 149,
    ISubBorrow = 150,
    UMulExtended = 151,
    LogicalOr = 166,
    LogicalAnd = 167,
    LogicalNot = 168,
    Select = 169,
    IEqual = 170,
    INotEqual = 171,
    ULessThan = 176,
    SLessThan = 177,
    ShiftRightLogical = 194,
    ShiftRightArithmetic = 195,
    ShiftLeftLogical = 196,
    BitwiseOr = 197,
    BitwiseXor = 198,
    BitwiseAnd = 199,
    Not = 200,
    BitFieldSExtract = 202,
    BitCount = 205,
    AtomicLoad = 227,
    AtomicStore = 228,
    LoopMerge = 246,
    SelectionMerge = 247,
    Label = 248,
    Branch = 249,
    BranchConditional = 250,
    Return = 253,
};

const Class = enum(u32) { input = 1, private = 6, function = 7, push = 9, bound = 12, physical = 5349 };

pub const Module = struct {
    arena: Allocator,
    last: Id = 0,
    entries: std.ArrayList(u32) = .empty,
    decorations: std.ArrayList(u32) = .empty,
    globals: std.ArrayList(u32) = .empty,
    functions: std.ArrayList(u32) = .empty,
    /// All variables outside functions.  Each entry point must name them.
    interface: std.ArrayList(Id) = .empty,
    numbers: std.AutoHashMapUnmanaged(u32, Id) = .empty,
    /// The other direction, to leave out instructions that change nothing.
    known: std.AutoHashMapUnmanaged(Id, u32) = .empty,

    // The function that is being written: its variables, what it begins with, the rest
    locals: std.ArrayList(u32) = .empty,
    prologue: std.ArrayList(u32) = .empty,
    body: std.ArrayList(u32) = .empty,
    /// Things that are loaded in the prologue, by the id of the variable.
    loaded: std.AutoHashMapUnmanaged(Id, Id) = .empty,

    void: Id = 0,
    bool: Id = 0,
    u32: Id = 0,
    pair: Id = 0, // two u32, as a struct
    vec2: Id = 0,
    no_arguments: Id = 0,
    true: Id = 0,
    false: Id = 0,
    /// Memory of the GPU as a list of u8, u16 or u32
    memory: [3]Id = undefined,
    element: [3]Id = undefined,
    types: [3]Id = undefined,
    /// The same for memory that has a fixed number, which many GPUs reach with less work
    holders: [3]Id = undefined,
    bound_element: [3]Id = undefined,
    bound: std.AutoHashMapUnmanaged(Id, void) = .empty,
    local_u32: Id = 0,
    private_u32: Id = 0,

    pub fn init(arena: Allocator) !Module {
        var m: Module = .{ .arena = arena };
        const g = &m.globals;
        m.void = try m.typed(.TypeVoid, &.{});
        m.bool = try m.typed(.TypeBool, &.{});
        m.u32 = try m.typed(.TypeInt, &.{ 32, 0 });
        m.vec2 = try m.typed(.TypeVector, &.{ m.u32, 2 });
        m.pair = try m.typed(.TypeStruct, &.{ m.u32, m.u32 });
        m.no_arguments = try m.typed(.TypeFunction, &.{m.void});
        m.true = m.new();
        try m.add(g, .ConstantTrue, &.{ m.bool, m.true });
        m.false = m.new();
        try m.add(g, .ConstantFalse, &.{ m.bool, m.false });
        m.types = .{ try m.typed(.TypeInt, &.{ 8, 0 }), try m.typed(.TypeInt, &.{ 16, 0 }), m.u32 };
        for (m.types, &m.memory, &m.element, &m.holders, &m.bound_element, 0..) |t, *memory, *element, *kept, *bound_element, i| {
            const list = try m.typed(.TypeRuntimeArray, &.{t});
            const holder = try m.typed(.TypeStruct, &.{list});
            try m.decorate(list, array_stride, &.{@as(u32, 1) << @intCast(i)});
            try m.decorate(holder, block, &.{});
            try m.add(&m.decorations, .MemberDecorate, &.{ holder, 0, offset, 0 });
            memory.* = try m.pointer(.physical, holder);
            element.* = try m.pointer(.physical, t);
            kept.* = holder;
            bound_element.* = try m.pointer(.bound, t);
        }
        m.local_u32 = try m.pointer(.function, m.u32);
        m.private_u32 = try m.pointer(.private, m.u32);
        return m;
    }

    // Decorations
    const block = 2;
    const aliased = 20;
    const binding = 33;
    const set = 34;
    const array_stride = 6;
    const built_in = 11;
    const offset = 35;
    const aliased_pointer = 5356;
    pub const workgroup_id = 26;
    pub const local_index = 29;

    pub fn new(m: *Module) Id {
        m.last += 1;
        return m.last;
    }

    fn add(m: *Module, to: *std.ArrayList(u32), op: Op, words: []const u32) !void {
        try to.append(m.arena, @as(u32, @intCast(words.len + 1)) << 16 | @intFromEnum(op));
        try to.appendSlice(m.arena, words);
    }
    fn typed(m: *Module, op: Op, words: []const u32) !Id {
        const id = m.new();
        try m.globals.append(m.arena, @as(u32, @intCast(words.len + 2)) << 16 | @intFromEnum(op));
        try m.globals.append(m.arena, id);
        try m.globals.appendSlice(m.arena, words);
        return id;
    }
    fn decorate(m: *Module, id: Id, what: u32, words: []const u32) !void {
        try m.decorations.append(m.arena, @as(u32, @intCast(words.len + 3)) << 16 | @intFromEnum(Op.Decorate));
        try m.decorations.appendSlice(m.arena, &.{ id, what });
        try m.decorations.appendSlice(m.arena, words);
    }
    fn pointer(m: *Module, class: Class, to: Id) !Id {
        return m.typed(.TypePointer, &.{ @intFromEnum(class), to });
    }

    /// A variable that every function can use, and that each piece has for itself.
    pub fn variable(m: *Module, class: enum { private, input, push }, kind: Id) !Id {
        const c: Class = switch (class) {
            .private => .private,
            .input => .input,
            .push => .push,
        };
        const t = if (c == .private and kind == m.u32) m.private_u32 else try m.pointer(c, kind);
        const id = m.new();
        try m.add(&m.globals, .Variable, &.{ t, id, @intFromEnum(c) });
        try m.interface.append(m.arena, id);
        return id;
    }
    pub fn builtIn(m: *Module, kind: Id, which: u32) !Id {
        const id = try m.variable(.input, kind);
        try m.decorate(id, built_in, &.{which});
        return id;
    }
    /// Numbers that come with the start of a kernel.
    pub fn pushed(m: *Module, comptime count: u32) !Id {
        const holder = try m.typed(.TypeStruct, &@as([count]u32, @splat(m.u32)));
        try m.decorate(holder, block, &.{});
        for (0..count) |i| try m.add(&m.decorations, .MemberDecorate, &.{ holder, @intCast(i), offset, @intCast(4 * i) });
        return m.variable(.push, holder);
    }
    pub fn pushPointer(m: *Module) !Id {
        return m.pointer(.push, m.u32);
    }
    pub fn vector3(m: *Module) !Id {
        return m.typed(.TypeVector, &.{ m.u32, 3 });
    }
    /// The memory with this number, as a list of u8 (0), u16 (1) or u32 (2).  Other numbers
    /// may be the same memory.
    pub fn bind(m: *Module, size: u2, number_: u32) !Id {
        const t = try m.pointer(.bound, m.holders[size]);
        const id = m.new();
        try m.add(&m.globals, .Variable, &.{ t, id, @intFromEnum(Class.bound) });
        try m.interface.append(m.arena, id);
        try m.decorate(id, set, &.{0});
        try m.decorate(id, binding, &.{number_});
        try m.decorate(id, aliased, &.{});
        try m.bound.put(m.arena, id, {});
        return id;
    }
    /// A variable that holds an address: of u8 (0), u16 (1) or u32 (2).
    pub fn address(m: *Module, size: u2) !Id {
        const id = try m.variable(.private, m.memory[size]);
        try m.decorate(id, aliased_pointer, &.{});
        return id;
    }

    pub fn number(m: *Module, x: u32) !Id {
        const entry = try m.numbers.getOrPut(m.arena, x);
        if (!entry.found_existing) {
            entry.value_ptr.* = m.new();
            try m.define(entry.value_ptr.*, x);
            try m.known.put(m.arena, entry.value_ptr.*, x);
        }
        return entry.value_ptr.*;
    }
    /// A constant that is only known later.  Call define() with an id from new().
    pub fn define(m: *Module, id: Id, x: u32) !void {
        // Constants come before the functions, wherever they are used.
        try m.add(&m.globals, .Constant, &.{ m.u32, id, x });
    }

    // Functions.  They have no arguments and give nothing back.

    pub fn begin(m: *Module) void {
        m.locals.clearRetainingCapacity();
        m.prologue.clearRetainingCapacity();
        m.body.clearRetainingCapacity();
        m.loaded.clearRetainingCapacity();
    }
    pub fn end(m: *Module, id: Id) !void {
        const f = &m.functions;
        try m.add(f, .Function, &.{ m.void, id, 0, m.no_arguments });
        try m.add(f, .Label, &.{m.new()});
        for ([_]*const std.ArrayList(u32){ &m.locals, &m.prologue, &m.body }) |part| try f.appendSlice(m.arena, part.items);
        try m.add(f, .Return, &.{});
        try m.add(f, .FunctionEnd, &.{});
    }
    /// The function `id` can be started from outside, with so many threads in a group.
    pub fn startable(m: *Module, id: Id, name: []const u8, group: u32) !void {
        const words = try m.arena.alloc(u32, name.len / 4 + 1);
        @memset(words, 0);
        @memcpy(std.mem.sliceAsBytes(words)[0..name.len], name);
        // Execution model 5 is a compute shader, mode 17 its size.
        try m.add(&m.entries, .EntryPoint, try std.mem.concat(m.arena, u32, &.{ &.{ 5, id }, words, m.interface.items }));
        try m.add(&m.decorations, .ExecutionMode, &.{ id, 17, group, 1, 1 });
    }

    pub fn write(m: *Module, op: Op, words: []const u32) !void {
        try m.add(&m.body, op, words);
    }
    pub fn get(m: *Module, op: Op, kind: Id, words: []const u32) !Id {
        const id = m.new();
        try m.body.append(m.arena, @as(u32, @intCast(words.len + 3)) << 16 | @intFromEnum(op));
        try m.body.appendSlice(m.arena, &.{ kind, id });
        try m.body.appendSlice(m.arena, words);
        return id;
    }
    pub fn call(m: *Module, function: Id) !void {
        _ = try m.get(.FunctionCall, m.void, &.{function});
    }
    pub fn local(m: *Module) !Id {
        const id = m.new();
        try m.add(&m.locals, .Variable, &.{ m.local_u32, id, @intFromEnum(Class.function) });
        return id;
    }
    pub fn load(m: *Module, from: Id) !Id {
        return m.get(.Load, m.u32, &.{from});
    }
    pub fn store(m: *Module, to: Id, value: Id) !void {
        try m.write(.Store, &.{ to, value });
    }
    /// The value that a variable has had since before this function.
    pub fn once(m: *Module, from: Id, kind: Id) !Id {
        const known = try m.loaded.getOrPut(m.arena, from);
        if (!known.found_existing) {
            known.value_ptr.* = m.new();
            try m.add(&m.prologue, .Load, &.{ kind, known.value_ptr.*, from });
        }
        return known.value_ptr.*;
    }

    // Arithmetic, all with 32 bits

    /// The number that a constant has.
    pub fn isNumber(m: *const Module, id: Id) ?u32 {
        return m.known.get(id);
    }

    pub fn u(m: *Module, op: Op, a: Id, b: Id) !Id {
        const x = m.isNumber(a);
        const y = m.isNumber(b);
        if (x != null and y != null) if (calculate(op, x.?, y.?)) |z| return m.number(z);
        switch (op) {
            .BitwiseOr, .IAdd, .BitwiseXor => {
                if (x == 0) return b;
                if (y == 0) return a;
            },
            .BitwiseAnd => {
                if (x == 0 or y == 0) return m.number(0);
                if (x == 0xffff_ffff) return b;
                if (y == 0xffff_ffff) return a;
            },
            .ShiftLeftLogical, .ShiftRightLogical, .ShiftRightArithmetic, .ISub => if (y == 0) return a,
            .IMul => {
                if (x == 0 or y == 0) return m.number(0);
                if (x == 1) return b;
                if (y == 1) return a;
            },
            else => {},
        }
        return m.get(op, m.u32, &.{ a, b });
    }
    fn calculate(op: Op, x: u32, y: u32) ?u32 {
        return switch (op) {
            .BitwiseOr => x | y,
            .BitwiseAnd => x & y,
            .BitwiseXor => x ^ y,
            .IAdd => x +% y,
            .ISub => x -% y,
            .IMul => x *% y,
            .ShiftLeftLogical => if (y < 32) x << @intCast(y) else null,
            .ShiftRightLogical => if (y < 32) x >> @intCast(y) else null,
            else => null,
        };
    }
    pub fn with(m: *Module, op: Op, a: Id, b: u32) !Id {
        return m.u(op, a, try m.number(b));
    }
    pub fn compare(m: *Module, op: Op, a: Id, b: Id) !Id {
        return m.get(op, m.bool, &.{ a, b });
    }
    pub fn choose(m: *Module, condition: Id, yes: Id, no: Id) !Id {
        if (yes == no) return yes;
        return m.get(.Select, m.u32, &.{ condition, yes, no });
    }
    pub fn both(m: *Module, a: Id, b: Id) !Id {
        if (a == m.true) return b;
        if (b == m.true) return a;
        return m.get(.LogicalAnd, m.bool, &.{ a, b });
    }
    pub fn either(m: *Module, a: Id, b: Id) !Id {
        if (a == m.false) return b;
        if (b == m.false) return a;
        return m.get(.LogicalOr, m.bool, &.{ a, b });
    }
    pub fn opposite(m: *Module, a: Id) !Id {
        return m.get(.LogicalNot, m.bool, &.{a});
    }
    pub fn isSet(m: *Module, a: Id) !Id {
        if (m.isNumber(a)) |x| return if (x != 0) m.true else m.false;
        return m.compare(.INotEqual, a, try m.number(0));
    }
    /// 1 or 0
    pub fn toNumber(m: *Module, condition: Id) !Id {
        return m.choose(condition, try m.number(1), try m.number(0));
    }
    /// Adds, subtracts or multiplies.  Returns the low word, and the carry or high word.
    pub fn wide(m: *Module, op: Op, a: Id, b: Id) ![2]Id {
        const x = try m.get(op, m.pair, &.{ a, b });
        return .{ try m.get(.CompositeExtract, m.u32, &.{ x, 0 }), try m.get(.CompositeExtract, m.u32, &.{ x, 1 }) };
    }

    // Memory of the GPU

    /// Reads element `index`.  `size` as for address() and bind(), and `base` from there.
    pub fn read(m: *Module, base: Id, size: u2, index: Id) !Id {
        const x = if (m.bound.contains(base))
            try m.get(.Load, m.types[size], &.{try m.get(.AccessChain, m.bound_element[size], &.{ base, try m.number(0), index })})
        else
            try m.get(.Load, m.types[size], &.{ try m.get(.AccessChain, m.element[size], &.{ base, try m.number(0), index }), 2, @as(u32, 1) << size });
        return if (size == 2) x else m.get(.UConvert, m.u32, &.{x});
    }
    pub fn change(m: *Module, base: Id, size: u2, index: Id, x: Id) !void {
        const bound = m.bound.contains(base);
        const at = try m.get(.AccessChain, if (bound) m.bound_element[size] else m.element[size], &.{ base, try m.number(0), index });
        const small = if (size == 2) x else try m.get(.UConvert, m.types[size], &.{x});
        if (bound) return m.store(at, small);
        try m.write(.Store, &.{ at, small, 2, @as(u32, 1) << size });
    }
    /// Other threads, or the computer, may change this word at any time.
    pub fn look(m: *Module, base: Id) !Id {
        const zero = try m.number(0);
        const at = try m.get(.AccessChain, m.element[2], &.{ base, zero, zero });
        return m.get(.AtomicLoad, m.u32, &.{ at, try m.number(1), zero }); // 1: for the whole GPU
    }
    pub fn announce(m: *Module, base: Id, x: Id) !void {
        const zero = try m.number(0);
        const at = try m.get(.AccessChain, m.element[2], &.{ base, zero, zero });
        try m.write(.AtomicStore, &.{ at, try m.number(1), zero, x });
    }
    pub fn toAddress(m: *Module, low: Id, high: Id, size: u2) !Id {
        return m.get(.Bitcast, m.memory[size], &.{try m.get(.CompositeConstruct, m.vec2, &.{ low, high })});
    }

    // Control flow

    pub const If = struct { after: Id, otherwise: Id = 0 };

    pub fn when(m: *Module, condition: Id) !If {
        const inside = m.new();
        const x: If = .{ .after = m.new() };
        try m.write(.SelectionMerge, &.{ x.after, 0 });
        try m.write(.BranchConditional, &.{ condition, inside, x.after });
        try m.write(.Label, &.{inside});
        return x;
    }
    pub fn whenElse(m: *Module, condition: Id) !If {
        const inside = m.new();
        const x: If = .{ .after = m.new(), .otherwise = m.new() };
        try m.write(.SelectionMerge, &.{ x.after, 0 });
        try m.write(.BranchConditional, &.{ condition, inside, x.otherwise });
        try m.write(.Label, &.{inside});
        return x;
    }
    pub fn orElse(m: *Module, x: If) !void {
        try m.write(.Branch, &.{x.after});
        try m.write(.Label, &.{x.otherwise});
    }
    pub fn done(m: *Module, x: If) !void {
        try m.write(.Branch, &.{x.after});
        try m.write(.Label, &.{x.after});
    }
    pub fn returnWhen(m: *Module, condition: Id) !void {
        const x = try m.when(condition);
        try m.write(.Return, &.{});
        try m.write(.Label, &.{x.after});
    }

    pub const Loop = struct { head: Id, next: Id, after: Id, counter: Id = 0 };

    /// Repeats until leaveWhen().
    pub fn repeat(m: *Module) !Loop {
        const l: Loop = .{ .head = m.new(), .next = m.new(), .after = m.new() };
        const inside = m.new();
        try m.write(.Branch, &.{l.head});
        try m.write(.Label, &.{l.head});
        try m.write(.LoopMerge, &.{ l.after, l.next, 0 });
        try m.write(.Branch, &.{inside});
        try m.write(.Label, &.{inside});
        return l;
    }
    /// Repeats for each number from `from` to `count` - 1.  The number is in `counter`.
    pub fn each(m: *Module, from: Id, count: Id) !Loop {
        const counter = try m.local();
        try m.store(counter, from);
        var l = try m.repeat();
        l.counter = counter;
        try m.leaveWhen(l, try m.opposite(try m.compare(.ULessThan, try m.load(counter), count)));
        return l;
    }
    pub fn leaveWhen(m: *Module, l: Loop, condition: Id) !void {
        const on = m.new();
        try m.write(.SelectionMerge, &.{ on, 0 });
        try m.write(.BranchConditional, &.{ condition, l.after, on });
        try m.write(.Label, &.{on});
    }
    pub fn endLoop(m: *Module, l: Loop) !void {
        try m.write(.Branch, &.{l.next});
        try m.write(.Label, &.{l.next});
        if (l.counter != 0) try m.store(l.counter, try m.with(.IAdd, try m.load(l.counter), 1));
        try m.write(.Branch, &.{l.head});
        try m.write(.Label, &.{l.after});
    }

    /// The whole module.
    pub fn finish(m: *Module) ![]const u32 {
        var head: std.ArrayList(u32) = .empty;
        // The magic number, version 1.5, no special tool, and the highest id
        try head.appendSlice(m.arena, &.{ 0x07230203, 0x00010500, 0, m.last + 1, 0 });
        // Shader, u8 and u16 as numbers and in memory, memory by address
        for ([_]u32{ 1, 39, 22, 4448, 4433, 5347 }) |c| try m.add(&head, .Capability, &.{c});
        try m.add(&head, .MemoryModel, &.{ 5348, 1 }); // PhysicalStorageBuffer64, GLSL450
        // The modes of the entry points must come before the decorations.
        var modes: std.ArrayList(u32) = .empty;
        var others: std.ArrayList(u32) = .empty;
        var i: usize = 0;
        const all = m.decorations.items;
        while (i < all.len) {
            const length = all[i] >> 16;
            const to = if (all[i] & 0xffff == @intFromEnum(Op.ExecutionMode)) &modes else &others;
            try to.appendSlice(m.arena, all[i..][0..length]);
            i += length;
        }
        return std.mem.concat(m.arena, u32, &.{ head.items, m.entries.items, modes.items, others.items, m.globals.items, m.functions.items });
    }
};
