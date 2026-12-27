// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Runs a batch of pieces of time at once on a GPU, one on every GPU thread.
//!
//!   predict.zig    predicts where each piece of the batch starts
//!   the GPU        runs all pieces, records what comes out, and compares the start
//!                  of each piece with the end of the one before it
//!   here           only the pieces up to the first wrong start count
//!
//! As in pieces.zig, a wrong prediction costs time but never changes the result.
//!
//! The GPU never waits for the predictions: while one batch runs, the next is prepared.
//!
//!   the GPU   │ batch 1              │ batch 2              │ batch 3 ...
//!   here      │ prepare 2            │ fetch 1, prepare 3   │ fetch 2 ...
//!
//! If a start in batch 1 was wrong, what was prepared for batch 2 is thrown away.
//!
//! ahead.zig decides when to run which batch, and hands out the results.  Below this are two
//! ways to use a GPU, which are the same from here:
//!
//!   Vulkan   shader.zig writes the design, vulkan.zig runs it.  Needs only the driver.
//!   CUDA     cuda.zig writes the design, cuda_driver.zig runs it.  Needs nvcc.
const std = @import("std");
const Allocator = std.mem.Allocator;
const compile = @import("compile.zig");
const cuda = @import("cuda.zig");
const cuda_driver = @import("cuda_driver.zig");
const shader = @import("shader.zig");
const vulkan = @import("vulkan.zig");
const layout = @import("layout.zig");
const cuts = @import("cuts.zig");
const engine = @import("engine.zig");
const nl = @import("netlist.zig");
const predict = @import("predict.zig");
const learned = @import("learned.zig");
const Run = @import("run.zig").Run;

pub const Pointer = u64;

const Change = extern struct { mask: u64, value: u64, first: u64, last: u64, input: u32, unused: u32 = 0 };

/// What the kernels need.  The same as Job in gpu/pieces.cu,
/// and shader.zig finds the numbers by their names here.
pub const Job = extern struct {
    values: Pointer = 0,
    starts: Pointer = 0,
    pending: Pointer = 0,
    levels: Pointer = 0,
    random: Pointer = 0,
    failed: Pointer = 0,
    state: Pointer = 0,
    base: Pointer = 0,
    given_places: Pointer = 0,
    given: Pointer = 0,
    changes: Pointer = 0,
    random_inputs: Pointer = 0,
    used_inputs: Pointer = 0,
    samples: Pointer = 0,
    text: Pointer = 0,
    answer: Pointer = 0,
    cancel: Pointer = 0,
    stop: Pointer = 0,
    first_clock: u64 = 0,
    length: u32 = 0,
    warm_up: u32 = first_warm_up,
    value_bytes: u32 = 0,
    pending_bytes: u32 = 0,
    state_count: u32 = 0,
    compared: u32 = 0,
    given_count: u32 = 0,
    change_count: u32 = 0,
    random_count: u32 = 0,
    used_count: u32 = 0,
    input_count: u32 = 0,
    count: u32 = 0,
};

/// Which states to fetch: those of pieces first, first + step, ..., but at most last.
pub const Copy = struct {
    first: u32,
    step: u32,
    last: u32,
    pieces: u32,
    /// How they began, not how they ended.
    starts: bool,
};

/// Which GPU to use, and how.
pub const Wish = struct {
    /// "cuda", or a part of the name of a GPU for Vulkan.  Without it, the fastest GPU that
    /// Vulkan knows.  CUDA is only used by name: it needs nvcc, and was a fifth slower.
    name: ?[]const u8 = null,
    nvcc: []const u8 = "nvcc",
};

/// A design that is ready to run on the GPU.
pub const Gpu = struct {
    card: Card,
    /// So many pieces run at once.  More of them run in waves, and a wave that is not full
    /// takes as long as a full one.
    wave: u32,
    design: layout.Design,
    problem: *nl.Problem,
    arena: Allocator,

    const Card = union(enum) { cuda: *cuda_driver.Cuda, vulkan: *vulkan.Vulkan };

    /// `r` must have its `plain` engine.
    pub fn open(io: std.Io, arena: Allocator, r: *const Run, record: *const cuts.Record, o: *const compile.Options, wish: *const Wish, problem: *nl.Problem) !*Gpu {
        const g = try arena.create(Gpu);
        const wanted: layout.Wanted = .{
            .clocks = r.clocks,
            .outputs = r.outputs,
            .screen = if (r.board) |*b| if (b.screen) |*s| s else null else null,
        };
        if (std.ascii.eqlIgnoreCase(wish.name orelse "", "cuda")) {
            const design = try cuda.write(arena, &r.plain.?, record, group_size, &wanted);
            const x: *cuda_driver.Cuda = try .open(io, arena, wish.nvcc, design.code, o, problem);
            g.* = .{ .card = .{ .cuda = x }, .wave = x.wave, .design = design, .problem = problem, .arena = arena };
        } else {
            const x: *vulkan.Vulkan = try .open(arena, wish.name, problem);
            const design = try shader.write(Job, arena, &r.plain.?, record, group_size, &wanted, x.reach);
            try x.load(io, o.cache, o.quiet, design.code);
            g.* = .{ .card = .{ .vulkan = x }, .wave = x.wave, .design = design, .problem = problem, .arena = arena };
        }
        return g;
    }

    pub fn name(g: *const Gpu) []const u8 {
        return switch (g.card) {
            .cuda => "the NVIDIA GPU with CUDA",
            .vulkan => |x| x.name,
        };
    }

    /// Pieces for long runs: only full waves.
    pub fn manyPieces(g: *const Gpu) u32 {
        return @max(1, most_pieces / g.wave) * @min(g.wave, most_pieces);
    }

    pub fn close(g: *Gpu) void {
        switch (g.card) {
            inline else => |x| x.close(),
        }
    }
    /// Every thread that uses the GPU must call this first.
    pub fn use(g: *const Gpu) !void {
        if (g.card == .cuda) try g.card.cuda.use();
    }
    fn allocate(g: *const Gpu, size: usize) !Pointer {
        return switch (g.card) {
            inline else => |x| x.allocate(size),
        };
    }
    fn free(g: *const Gpu, p: Pointer) !void {
        return switch (g.card) {
            inline else => |x| x.free(p),
        };
    }
    fn freeMemory(g: *const Gpu) !usize {
        return switch (g.card) {
            inline else => |x| x.freeMemory(),
        };
    }
    /// The most bytes that the values of all pieces may take.
    fn largest(g: *const Gpu) usize {
        return switch (g.card) {
            .cuda => std.math.maxInt(usize),
            // shader.zig counts with 32 bits.
            .vulkan => |x| if (x.reach == .numbers) x.most_bound else std.math.maxInt(u32),
        };
    }
    fn hostMemory(g: *const Gpu, words: usize) ![]u32 {
        return @ptrCast(switch (g.card) {
            inline else => |x| try x.hostMemory(words * 4),
        });
    }
    /// One word that the computer writes and a running program sees soon.
    fn flag(g: *const Gpu) !*std.atomic.Value(u32) {
        return @ptrCast(@alignCast(switch (g.card) {
            inline else => |x| try x.flag(),
        }));
    }
    fn addressOf(g: *const Gpu, p: [*]u8) !Pointer {
        return switch (g.card) {
            inline else => |x| x.addressOf(p),
        };
    }
    fn upload(g: *const Gpu, to: Pointer, from: []const u8) !void {
        return switch (g.card) {
            inline else => |x| x.upload(to, from),
        };
    }
    fn download(g: *const Gpu, to: []u8, from: Pointer) !void {
        return switch (g.card) {
            inline else => |x| x.download(to, from),
        };
    }
    fn clear(g: *const Gpu, p: Pointer, size: usize) !void {
        return switch (g.card) {
            inline else => |x| x.clear(p, size),
        };
    }
    fn launch(g: *const Gpu, job: *const Job) !void {
        return switch (g.card) {
            inline else => |x| x.launch(job),
        };
    }
    fn copy(g: *const Gpu, job: *const Job, threads: usize, what: Copy) !void {
        return switch (g.card) {
            inline else => |x| x.copy(job, threads, what),
        };
    }
    fn wait(g: *const Gpu) !void {
        return switch (g.card) {
            inline else => |x| x.wait(),
        };
    }
    fn finished(g: *const Gpu) !bool {
        return switch (g.card) {
            inline else => |x| x.finished(),
        };
    }
};

pub const most_pieces = 16384;

/// The most steps in a group.  A GPU keeps more values in registers than a processor,
/// so larger groups are faster than there.
const group_size = 400;

pub fn fail(arena: Allocator, problem: *nl.Problem, comptime fmt: []const u8, args: anytype) error{ OutOfMemory, BadNetlist } {
    problem.text = try std.fmt.allocPrint(arena, fmt, args);
    return error.BadNetlist;
}

/// What came out of a batch.
pub const Batch = struct {
    first_clock: u64 = 0,
    /// Clocks in a piece
    length: u32 = 0,
    /// Pieces that count.  0: the design does not settle here, or the batch was cancelled.
    good: u32 = 0,
    /// The state is kept after every `step` pieces, and after the last one.
    step: u32 = 0,
    states: []u64,
    samples: []u32,
    text: []u32,

    pub fn end(b: *const Batch) u64 {
        return b.first_clock + @as(u64, b.good) * b.length;
    }
};

/// So many states are kept of a batch.
const most_states = 128;
/// Clocks that every piece runs before it counts.  Doubled when that is not enough.
const first_warm_up = 16;
/// The most bytes that a batch records.  They go through the computer's memory.
const most_recorded = 1 << 27;

pub const Batches = struct {
    io: std.Io,
    gpu: *Gpu,
    arena: std.heap.ArenaAllocator,
    predictor: predict.Predictor,
    /// The state where the next batch starts.
    front: Run,
    clock: u64 = 0,
    /// The most pieces in a batch, and clocks in a piece
    count: u32,
    length: u32,
    /// What two batches in a row cannot share: one runs while the other is prepared.
    sets: [2]Job,
    turn: u1 = 0,
    running: ?Prepared = null,
    prepared: ?Prepared = null,
    /// Nanoseconds that the GPU needed for the last batch, or 0 if not known.
    lap: i96 = 0,
    warm_up: u32 = first_warm_up,
    least_warm_up: u32 = first_warm_up,
    /// Batches in a row in which no prediction was right, and batches since the warm-up
    /// changed in which some were.
    none_right: u32 = 0,
    all_right: u32 = 0,
    shortened: bool = false,
    builder: ?Builder = null,
    /// Memory for the next small copy and the one in use, in turns.
    spare: [2]std.heap.ArenaAllocator,
    spares: usize = 0,
    /// Set it to make the GPU give up the batch.
    cancel: std.atomic.Value(u32) = .init(0),
    /// The same for the GPU.  Reading it here could be slow.
    flag: *std.atomic.Value(u32),
    /// What is different at the start of each piece: words of the value array.
    given_words: std.ArrayList(u32) = .empty,
    given_room: usize = 0,
    given: []u64,
    levels: []u64,
    random: []u32,
    failed: []u32,
    base: []u64,
    /// The start that was predicted wrongly, for learning
    wrong: []u64,
    statistics: Statistics = .{},

    /// Makes the next small copy, while the old one is still used.
    const Builder = struct {
        predictor: predict.Predictor,
        run: Run,
        clock: u64,
        thread: std.Thread,
        problem: nl.Problem = .{},
        done: std.atomic.Value(bool) = .init(false),
        failed: bool = false,

        /// Clocks to learn formulas from.  Enough for a picture or two.
        const practice = 1 << 21;

        fn work(x: *Builder) void {
            x.make() catch {
                x.failed = true;
            };
            x.done.store(true, .release);
        }

        fn make(x: *Builder) !void {
            try x.predictor.build(&x.run);
            try x.predictor.practise(&x.run, x.clock, practice);
        }
    };

    /// A batch whose starts are on the GPU.
    const Prepared = struct { first_clock: u64, length: u32, pieces: u32, wanted: u32, set: u1, launched: i96 = 0 };

    pub const Statistics = struct { batches: u64 = 0, pieces: u64 = 0, wrong: u64 = 0, predict: i96 = 0, gpu: i96 = 0 };
    pub const Record = struct { text: bool, samples: bool };

    /// `r` must stay where it is.
    pub fn create(io: std.Io, g: *Gpu, r: *const Run, wanted: u32, length: u32, record: Record) !*Batches {
        const gpa = std.heap.smp_allocator;
        const b = try gpa.create(Batches);
        errdefer gpa.destroy(b);
        b.arena = .init(gpa);
        errdefer b.arena.deinit();
        const arena = b.arena.allocator();
        const d = &g.design;
        const inputs: u32 = @intCast(r.levels.len);
        try g.use();

        // As many as fit.  A bundle of 32 shares a block of memory.
        const clocks = @max(length, 1);
        const free = try g.freeMemory();
        const recorded: usize = @as(usize, clocks) * 4 * (@as(usize, if (record.text) d.text_words else 0) + @intFromBool(record.samples));
        const each: usize = 2 * (@as(usize, d.value_bytes) + 8 * (inputs + d.words.len) + recorded) + d.pending_bytes + 64;
        const largest = g.largest() / @max(d.value_bytes, d.pending_bytes, 1);
        const room = @min(largest, free / 10 * 8 / each, if (recorded == 0) std.math.maxInt(usize) else most_recorded / recorded);
        const count: u32 = @intCast(@min(wanted, room) / 32 * 32);
        if (count == 0) return fail(g.arena, g.problem, "this design with pieces of {d} clocks does not fit in the memory of the GPU", .{clocks});
        const n: usize = count;

        const flag = try g.flag();
        b.* = .{
            .io = io,
            .gpu = g,
            .arena = b.arena,
            .predictor = undefined,
            .front = undefined,
            .count = count,
            .length = clocks,
            .sets = undefined,
            .flag = flag,
            .spare = .{ .init(gpa), .init(gpa) },
            .given = &.{},
            .levels = undefined,
            .random = undefined,
            .failed = undefined,
            .base = undefined,
            .wrong = undefined,
        };
        // Only now: the lines above copy the arena.
        b.levels = try arena.alloc(u64, n * inputs);
        b.random = try arena.alloc(u32, n);
        b.failed = try arena.alloc(u32, n);
        b.base = try arena.alloc(u64, d.words.len);
        b.wrong = try arena.alloc(u64, r.engine.values.len);
        b.flag.* = .init(0);
        b.front = try r.clone(arena);
        b.predictor = try .init(io, arena, r, r.compiled, g.problem);
        errdefer b.predictor.deinit();
        if (r.learned) |path| learned.load(io, path, &b.predictor);

        const changes = try arena.alloc(Change, r.changes.len);
        for (changes, r.changes) |*to, from| to.* = .{ .mask = from.mask, .value = from.value, .first = from.first, .last = from.last, .input = from.input };
        const job: Job = .{
            .values = try g.allocate(n * d.value_bytes),
            .starts = try g.allocate(n * d.value_bytes),
            .pending = try g.allocate(n * d.pending_bytes),
            .failed = try g.allocate(n * 4),
            .state = try b.table(std.mem.sliceAsBytes(d.places)),
            .base = try g.allocate(d.words.len * 8),
            .changes = try b.table(std.mem.sliceAsBytes(changes)),
            .random_inputs = try b.table(std.mem.sliceAsBytes(r.random)),
            .used_inputs = try b.table(std.mem.sliceAsBytes(r.used)),
            .answer = try g.allocate(b.stateSize() * most_states * 8),
            .stop = try g.allocate(4),
            .value_bytes = d.value_bytes,
            .pending_bytes = d.pending_bytes,
            .state_count = @intCast(d.words.len),
            .compared = d.compared,
            .change_count = @intCast(changes.len),
            .random_count = @intCast(r.random.len),
            .used_count = @intCast(r.used.len),
            .input_count = inputs,
        };
        for (&b.sets) |*x| {
            x.* = job;
            x.cancel = try g.addressOf(@ptrCast(flag));
            x.levels = try g.allocate(n * inputs * 8);
            x.random = try g.allocate(n * 4);
            if (record.samples) x.samples = try g.allocate(n * clocks * 4);
            if (record.text) x.text = try g.allocate(n * clocks * d.text_words * 4);
        }
        try g.clear(job.pending, n * d.pending_bytes);
        return b;
    }

    /// The memory on the GPU goes away with the Gpu.
    pub fn destroy(b: *Batches) void {
        if (b.builder) |*x| {
            x.thread.join();
            x.predictor.deinit();
        }
        if (b.front.learned) |path| learned.save(b.io, path, &b.predictor);
        b.predictor.deinit();
        for (&b.spare) |*x| x.deinit();
        b.arena.deinit();
        std.heap.smp_allocator.destroy(b);
    }

    /// Room for the results of one batch
    pub fn newBatch(b: *const Batches, arena: Allocator) !Batch {
        const clocks = @as(usize, b.count) * b.length;
        return .{
            .states = try arena.alloc(u64, b.stateSize() * most_states),
            .samples = if (b.sets[0].samples != 0) try b.gpu.hostMemory(clocks) else &.{},
            .text = if (b.sets[0].text != 0) try b.gpu.hostMemory(clocks * b.gpu.design.text_words) else &.{},
        };
    }

    fn table(b: *Batches, bytes: []const u8) !Pointer {
        const p = try b.gpu.allocate(bytes.len);
        try b.gpu.upload(p, bytes);
        return p;
    }

    /// Words of a kept state: the design, the levels of the inputs, the random value.
    fn stateSize(b: *const Batches) usize {
        return b.gpu.design.words.len + b.front.levels.len + 1;
    }

    fn time(b: *const Batches) i96 {
        return std.Io.Clock.awake.now(b.io).toNanoseconds();
    }

    /// Whether a batch runs on the GPU, or has run and was not finished.
    pub fn busy(b: *const Batches) bool {
        return b.running != null;
    }

    /// Where the running batch ends if every start is right.
    pub fn end(b: *const Batches) u64 {
        const x = b.running orelse return b.clock;
        return x.first_clock + @as(u64, x.pieces) * x.length;
    }

    /// Starts a batch from `front`.  Not while another one is running.
    pub fn begin(b: *Batches, count: u32, length: u32) !void {
        const before = b.time();
        const p = &b.predictor;
        if (p.copy == null) {
            try p.build(&b.front);
            try p.practise(&b.front, b.clock, Builder.practice);
            try b.chooseGiven();
            p.last();
        } else if (p.outdated) try b.renew();
        p.start(&b.front, b.clock);
        const next = try b.predictStarts(b.clock, count, length, b.turn);
        b.statistics.predict += b.time() - before;
        try b.launch(next orelse return);
    }

    /// Predicts the batch after the running one meanwhile, as if every start of the
    /// running one were right.  Then finish() can start it at once.
    pub fn prepare(b: *Batches, count: u32, length: u32) !void {
        if (b.running == null or b.prepared != null) return;
        // A new small copy must begin in a real state.
        if (b.predictor.outdated) {
            const x = if (b.builder) |*x| x else return;
            if (x.done.load(.acquire)) return;
        }
        const before = b.time();
        defer b.statistics.predict += b.time() - before;
        b.prepared = try b.predictStarts(b.end(), count, length, b.turn);
    }

    /// Waits for the running batch, and moves `front` to the end of the pieces that
    /// count.  If those are all, the prepared batch starts before the results are fetched.
    pub fn finish(b: *Batches, to: *Batch) !void {
        const g = b.gpu;
        to.good = 0;
        const x = b.running orelse return;
        to.first_clock = x.first_clock;
        to.length = x.length;
        // Only then it is known how long the GPU needed.
        const waited = !try g.finished();
        try g.wait();
        b.statistics.gpu += b.time() - x.launched;
        b.lap = if (waited) b.time() - x.launched else 0;
        const next = b.prepared;
        b.running = null;
        b.prepared = null;
        if (b.cancel.load(.monotonic) != 0) return;
        const job = &b.sets[x.set];
        try g.download(std.mem.sliceAsBytes(b.failed[0..x.pieces]), job.failed);
        var good = x.pieces;
        for (b.failed[0..x.pieces], 0..) |f, n| if (f != 0) {
            good = @intCast(n);
            break;
        };
        if (good == 0) return;
        to.step = (good + most_states - 1) / most_states;
        try b.fetch(job, to.states, to.step - 1, to.step, good - 1, (good + to.step - 1) / to.step, false);
        if (good < x.pieces and b.failed[good] & 1 == 0) try b.learn(job, to, good);
        if (x.pieces > 1) b.chooseWarmUp(good);
        b.apply(to, good, &b.front);
        b.clock = x.first_clock + @as(u64, good) * x.length;
        b.statistics.batches += 1;
        b.statistics.pieces += good;
        if (good < x.wanted) b.statistics.wrong += 1;
        if (b.statistics.batches % 16 == 0) b.predictor.forgive();
        if (good == x.pieces) if (next) |n| try b.launch(n);

        const lanes = std.mem.alignForward(usize, good, 32) * x.length;
        if (job.samples != 0) try g.download(std.mem.sliceAsBytes(to.samples[0..lanes]), job.samples);
        if (job.text != 0) try g.download(std.mem.sliceAsBytes(to.text[0 .. lanes * g.design.text_words]), job.text);
        to.good = good;
    }

    /// Makes the running batch and all later ones useless, or no longer.  Any thread may
    /// call it.
    pub fn giveUp(b: *Batches, on: bool) void {
        b.cancel.store(@intFromBool(on), .monotonic);
        b.flag.store(@intFromBool(on), .monotonic);
    }

    /// Throws away the running batch and the prepared one.  After giveUp(), the GPU
    /// stops soon.
    pub fn abandon(b: *Batches) !void {
        if (b.running != null) try b.gpu.wait();
        b.running = null;
        b.prepared = null;
    }

    /// If not even one start is right, long pipelines may need more clocks to fill.  But
    /// it can also be that something new happened in the design just then.  So a shorter
    /// warm-up gets another chance later.
    fn chooseWarmUp(b: *Batches, good: u32) void {
        if (good > 1) {
            b.none_right = 0;
            b.shortened = false;
            b.all_right += 1;
            if (b.all_right < 8 or b.warm_up <= b.least_warm_up) return;
            b.warm_up /= 2;
            b.shortened = true;
            b.all_right = 0;
            return;
        }
        b.none_right += 1;
        if (b.none_right < 2) return;
        b.none_right = 0;
        if (b.warm_up >= predict.warm_up) return;
        // Right after it became shorter: that was the reason.
        if (b.shortened) b.least_warm_up = b.warm_up * 2;
        b.shortened = false;
        b.all_right = 0;
        b.warm_up *= 2;
    }

    /// Brings `r` to the state after so many pieces: a multiple of `step`, or all.
    pub fn apply(b: *const Batches, from: *const Batch, pieces: u32, r: *Run) void {
        const words = b.gpu.design.words;
        const state = from.states[(pieces - 1) / from.step * b.stateSize() ..][0..b.stateSize()];
        for (words, state[0..words.len]) |word, value| r.engine.values[word] = value;
        @memcpy(r.levels, state[words.len..][0..r.levels.len]);
        r.random_value = @intCast(state[state.len - 1]);
        r.engine.wakeAll();
    }

    /// Predicts the starts of a batch and sends them to the GPU.  The small copy must be
    /// at `first_clock` or a little before.  Returns null if there is no start at all, or
    /// if the running batch is done long before.
    fn predictStarts(b: *Batches, first_clock: u64, count: u32, length: u32, set: u1) !?Prepared {
        const p = &b.predictor;
        const job = &b.sets[set];
        const small = &p.copy.?;
        const width = b.given_words.items.len;
        const inputs = job.input_count;
        var pieces: u32 = 0;
        // One more than needed: so close, the small copy can go on learning in the next batch.
        predicting: for (0..count + 1) |n| {
            const at = first_clock + n * length;
            const goal = if (n == 0) at else at -| b.warm_up;
            // A state that can never happen may not settle.
            while (p.clock < goal) {
                if (b.cancel.load(.monotonic) != 0) return null;
                p.advance(goal) catch break :predicting;
                if (n == 0 and b.running != null and p.clock < goal and try b.gpu.finished()) return null;
            }
            if (n == count) break;
            // While new formulas are learned, this can take longer than the running batch.
            // Its results are more urgent.
            if (b.running != null and n % 256 == 0 and n < count / 2 and try b.gpu.finished()) return null;
            for (b.given[n * width ..][0..width], b.given_words.items) |*to, word| to.* = small.engine.values[word];
            for (small.levels, 0..) |level, i| b.levels[(n / 32 * inputs + i) * 32 + n % 32] = level;
            b.random[n] = small.random_value;
            pieces += 1;
        }
        if (pieces == 0) return null;
        const g = b.gpu;
        try g.upload(job.given, std.mem.sliceAsBytes(b.given[0 .. pieces * width]));
        try g.upload(job.levels, std.mem.sliceAsBytes(b.levels[0 .. std.mem.alignForward(usize, pieces, 32) * inputs]));
        try g.upload(job.random, std.mem.sliceAsBytes(b.random[0..pieces]));
        job.first_clock = first_clock;
        job.length = length;
        job.warm_up = b.warm_up;
        job.count = pieces;
        return .{ .first_clock = first_clock, .length = length, .pieces = pieces, .wanted = count, .set = set };
    }

    /// Changes to a small copy with all runners, as soon as there is one.
    fn renew(b: *Batches) !void {
        const p = &b.predictor;
        if (b.builder == null) {
            // Of the two, one still belongs to the small copy in use.
            const spare = &b.spare[b.spares % 2];
            _ = spare.reset(.retain_capacity);
            const arena = spare.allocator();
            b.builder = .{
                .predictor = undefined,
                .run = try b.front.clone(arena),
                .clock = b.clock,
                .thread = undefined,
            };
            const x = &b.builder.?;
            x.predictor = try .init(b.io, arena, &b.front, b.front.compiled, &x.problem);
            @memcpy(x.predictor.runners, p.runners);
            x.thread = try std.Thread.spawn(.{}, Builder.work, .{x});
            return;
        }
        const x = &b.builder.?;
        if (!x.done.load(.acquire)) return;
        x.thread.join();
        defer b.builder = null;
        if (x.failed) {
            // Perhaps it did not settle.  It is tried again with the next runner.
            x.predictor.deinit();
            p.outdated = false;
            return;
        }
        @memcpy(x.predictor.misses, p.misses);
        @memcpy(x.predictor.recent, p.recent);
        x.predictor.last();
        // Others may have been found meanwhile.
        for (p.runners, 0..) |runs, i| {
            if (runs) x.predictor.addRunner(i);
        }
        x.predictor.problem = b.gpu.problem;
        p.deinit();
        b.predictor = x.predictor;
        b.spares += 1;
        try b.chooseGiven();
    }

    /// The registers that the small copy predicts, and the clocks.  Not while a batch runs.
    fn chooseGiven(b: *Batches) !void {
        const arena = b.arena.allocator();
        const g = b.gpu;
        const e = &b.predictor.copy.?.engine;
        b.given_words.clearRetainingCapacity();
        for (e.registers) |*x| for (0..engine.wordsFor(x.d.width)) |i| try b.given_words.append(arena, x.q + @as(u32, @intCast(i)));
        for (e.clocks) |*k| try b.given_words.append(arena, k.previous);
        const width = b.given_words.items.len;
        if (width > b.given_room) {
            for (&b.sets) |*x| {
                if (b.given_room != 0) for ([_]Pointer{ x.given, x.given_places }) |p| try g.free(p);
                x.given = try g.allocate(width * b.count * 8);
                x.given_places = try g.allocate(width * @sizeOf(layout.Place));
            }
            b.given = try arena.alloc(u64, width * b.count);
            b.given_room = width;
        }
        const places = try std.heap.smp_allocator.alloc(layout.Place, width);
        defer std.heap.smp_allocator.free(places);
        for (places, b.given_words.items) |*place, word|
            place.* = g.design.places[std.mem.indexOfScalar(u32, g.design.words, word).?];
        for (&b.sets) |*x| {
            try g.upload(x.given_places, std.mem.sliceAsBytes(places));
            x.given_count = @intCast(width);
        }
    }

    /// Starts a batch.  Its first piece begins in the state of `front`.
    fn launch(b: *Batches, x: Prepared) !void {
        const g = b.gpu;
        const job = &b.sets[x.set];
        for (b.base, g.design.words) |*to, word| to.* = b.front.engine.values[word];
        try g.upload(job.base, std.mem.sliceAsBytes(b.base));
        b.running = x;
        b.running.?.launched = b.time();
        b.turn = x.set ^ 1;
        try g.launch(job);
    }

    /// Fetches the states of pieces first, first + step, ..., but at most last.
    fn fetch(b: *Batches, job: *const Job, to: []u64, first: u32, step: u32, last: u32, pieces: u32, start: bool) !void {
        const words = pieces * b.stateSize();
        try b.gpu.copy(job, @min(1 << 14, words), .{ .first = first, .step = step, .last = last, .pieces = pieces, .starts = start });
        try b.gpu.wait();
        try b.gpu.download(std.mem.sliceAsBytes(to[0..words]), job.answer);
    }

    /// Piece `n` began in a wrong state.
    fn learn(b: *Batches, job: *const Job, batch: *const Batch, n: u32) !void {
        const d = &b.gpu.design;
        const start = b.wrong;
        const state = try std.heap.smp_allocator.alloc(u64, b.stateSize());
        defer std.heap.smp_allocator.free(state);
        try b.fetch(job, state, n, 0, n, 1, true);
        @memcpy(start, b.front.engine.values);
        for (d.words[0..d.compared], state[0..d.compared]) |word, value| start[word] = value;
        b.apply(batch, n, &b.front);
        _ = b.predictor.check(b.front.engine.values, start);
    }
};
