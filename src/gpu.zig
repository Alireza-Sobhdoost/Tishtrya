//! Runs a batch of pieces of time at once on an NVIDIA GPU, one on every GPU thread.
//!
//!   predict.zig    predicts where each piece of the batch starts
//!   the GPU        runs all pieces, records what comes out, and compares the start
//!                  of each piece with the end of the one before it
//!   here           only the pieces up to the first wrong start count
//!
//! As in pieces.zig, a wrong prediction costs time but never changes the result.
//! ahead.zig decides when to run which batch, and hands out the results.  The code for the design comes from cuda.zig and is built by nvcc, once.  The CUDA
//! driver is loaded when it is needed, so tishtrya also runs without one.
const std = @import("std");
const Allocator = std.mem.Allocator;
const compile = @import("compile.zig");
const cuda = @import("cuda.zig");
const cuts = @import("cuts.zig");
const engine = @import("engine.zig");
const nl = @import("netlist.zig");
const predict = @import("predict.zig");
const learned = @import("learned.zig");
const Run = @import("run.zig").Run;

const Handle = ?*anyopaque;
const Pointer = u64;

/// The functions of libcuda that are used here, by their names there.
const Driver = struct {
    cuInit: *const fn (c_uint) callconv(.c) c_int,
    cuDeviceGet: *const fn (*c_int, c_int) callconv(.c) c_int,
    cuDeviceGetAttribute: *const fn (*c_int, c_int, c_int) callconv(.c) c_int,
    cuGetErrorName: *const fn (c_int, *?[*:0]const u8) callconv(.c) c_int,
    cuCtxCreate_v2: *const fn (*Handle, c_uint, c_int) callconv(.c) c_int,
    cuCtxDestroy_v2: *const fn (Handle) callconv(.c) c_int,
    cuCtxSetCurrent: *const fn (Handle) callconv(.c) c_int,
    cuCtxSynchronize: *const fn () callconv(.c) c_int,
    cuModuleLoadData: *const fn (*Handle, [*]const u8) callconv(.c) c_int,
    cuModuleGetFunction: *const fn (*Handle, Handle, [*:0]const u8) callconv(.c) c_int,
    cuMemGetInfo_v2: *const fn (*usize, *usize) callconv(.c) c_int,
    cuMemAlloc_v2: *const fn (*Pointer, usize) callconv(.c) c_int,
    cuMemFree_v2: *const fn (Pointer) callconv(.c) c_int,
    cuMemHostAlloc: *const fn (*?*anyopaque, usize, c_uint) callconv(.c) c_int,
    cuMemHostGetDevicePointer_v2: *const fn (*Pointer, *anyopaque, c_uint) callconv(.c) c_int,
    cuMemcpyHtoD_v2: *const fn (Pointer, *const anyopaque, usize) callconv(.c) c_int,
    cuMemcpyDtoH_v2: *const fn (*anyopaque, Pointer, usize) callconv(.c) c_int,
    cuMemsetD8_v2: *const fn (Pointer, u8, usize) callconv(.c) c_int,
    cuFuncGetAttribute: *const fn (*c_int, c_int, Handle) callconv(.c) c_int,
    cuLaunchKernel: *const fn (Handle, c_uint, c_uint, c_uint, c_uint, c_uint, c_uint, c_uint, Handle, [*]const ?*const anyopaque, ?*anyopaque) callconv(.c) c_int,
};
const major_version = 75;
const minor_version = 76;
const multiprocessors = 16;
const most_threads = 39;
const most_registers = 82;
const used_registers = 4;
/// Sleep instead of spinning while the GPU works.
const blocking = 4;
/// Memory of the computer that the GPU can read.
const device_map = 2;

const Change = extern struct { mask: u64, value: u64, first: u64, last: u64, input: u32, unused: u32 = 0 };

/// What the kernels need.  The same as Job in gpu/pieces.cu.
const Job = extern struct {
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

/// A design that is ready to run on the GPU.
pub const Gpu = struct {
    driver: Driver,
    context: Handle,
    run_pieces: Handle,
    compare_pieces: Handle,
    copy_pieces: Handle,
    /// So many pieces fit on the GPU at once.  More of them run in waves, and a wave
    /// that is not full takes as long as a full one.
    wave: u32,
    design: cuda.Design,
    problem: *nl.Problem,
    arena: Allocator,

    /// `r` must have its `plain` engine.
    pub fn open(io: std.Io, arena: Allocator, r: *const Run, record: *const cuts.Record, o: *const compile.Options, nvcc: []const u8, problem: *nl.Problem) !*Gpu {
        const g = try arena.create(Gpu);
        g.problem = problem;
        g.arena = arena;
        var library = std.DynLib.open("libcuda.so.1") catch
            return fail(arena, problem, "--mode gpu needs an NVIDIA GPU and its driver: cannot open libcuda.so.1", .{});
        inline for (@typeInfo(Driver).@"struct".fields) |f| @field(g.driver, f.name) = library.lookup(f.type, f.name) orelse
            return fail(arena, problem, "the NVIDIA driver is too old: it has no {s}", .{f.name});
        const d = &g.driver;
        try g.check(d.cuInit(0));
        var device: c_int = 0;
        try g.check(d.cuDeviceGet(&device, 0));
        var major: c_int = 0;
        var minor: c_int = 0;
        try g.check(d.cuDeviceGetAttribute(&major, major_version, device));
        try g.check(d.cuDeviceGetAttribute(&minor, minor_version, device));

        g.design = try cuda.write(arena, &r.plain.?, record, group_size, &.{
            .clocks = r.clocks,
            .outputs = r.outputs,
            .screen = if (r.board) |*b| if (b.screen) |*s| s else null else null,
        });
        const arch = try std.fmt.allocPrint(arena, "-arch=sm_{d}{d}", .{ major, minor });
        const code = try build(io, arena, g.design.code, arch, nvcc, o, problem);

        try g.check(d.cuCtxCreate_v2(&g.context, blocking, device));
        var module: Handle = null;
        try g.check(d.cuModuleLoadData(&module, code.ptr));
        try g.check(d.cuModuleGetFunction(&g.run_pieces, module, "runPieces"));
        try g.check(d.cuModuleGetFunction(&g.compare_pieces, module, "comparePieces"));
        try g.check(d.cuModuleGetFunction(&g.copy_pieces, module, "copyPieces"));

        var units: c_int = 0;
        var threads: c_int = 0;
        var registers: c_int = 0;
        var used: c_int = 0;
        try g.check(d.cuDeviceGetAttribute(&units, multiprocessors, device));
        try g.check(d.cuDeviceGetAttribute(&threads, most_threads, device));
        try g.check(d.cuDeviceGetAttribute(&registers, most_registers, device));
        try g.check(d.cuFuncGetAttribute(&used, used_registers, g.run_pieces));
        const each: u32 = @intCast(@max(1, used));
        const blocks = @min(@as(u32, @intCast(threads)), @as(u32, @intCast(registers)) / std.mem.alignForward(u32, each, 8)) / block_size;
        g.wave = @as(u32, @intCast(units)) * @max(1, blocks) * block_size;
        return g;
    }

    /// Pieces for long runs: only full waves.
    pub fn manyPieces(g: *const Gpu) u32 {
        return @max(1, most_pieces / g.wave) * @min(g.wave, most_pieces);
    }

    pub fn close(g: *Gpu) void {
        _ = g.driver.cuCtxDestroy_v2(g.context);
    }

    /// Every thread that uses the GPU must call this first.
    pub fn use(g: *const Gpu) !void {
        try g.check(g.driver.cuCtxSetCurrent(g.context));
    }

    fn check(g: *const Gpu, result: c_int) !void {
        if (result == 0) return;
        var name: ?[*:0]const u8 = null;
        _ = g.driver.cuGetErrorName(result, &name);
        return fail(g.arena, g.problem, "the GPU reports {s}", .{if (name) |n| std.mem.span(n) else "an unknown error"});
    }

    fn allocate(g: *const Gpu, size: usize) !Pointer {
        var p: Pointer = 0;
        try g.check(g.driver.cuMemAlloc_v2(&p, @max(size, 8)));
        return p;
    }

    /// Memory of the computer to which the GPU can copy twice as fast.  It goes away
    /// with the Gpu.
    fn hostMemory(g: *const Gpu, words: usize) ![]u32 {
        var p: ?*anyopaque = null;
        try g.check(g.driver.cuMemHostAlloc(&p, words * 4, 0));
        return @as([*]u32, @ptrCast(@alignCast(p.?)))[0..words];
    }

    fn upload(g: *const Gpu, to: Pointer, from: []const u8) !void {
        if (from.len != 0) try g.check(g.driver.cuMemcpyHtoD_v2(to, from.ptr, from.len));
    }

    fn download(g: *const Gpu, to: []u8, from: Pointer) !void {
        if (to.len != 0) try g.check(g.driver.cuMemcpyDtoH_v2(to.ptr, from, to.len));
    }

    fn launch(g: *const Gpu, kernel: Handle, threads: usize, parameters: []const ?*const anyopaque) !void {
        const block: c_uint = @intCast(@min(threads, block_size));
        const blocks: c_uint = @intCast((threads + block - 1) / block);
        try g.check(g.driver.cuLaunchKernel(kernel, blocks, 1, 1, block, 1, 1, 0, null, parameters.ptr, null));
        try g.check(g.driver.cuCtxSynchronize());
    }
};

/// Threads that share a unit of the GPU.
const block_size = 128;
const most_pieces = 16384;

/// The most steps in a group.  A GPU keeps more values in registers than a processor,
/// so larger groups are faster than there.
const group_size = 400;

fn fail(arena: Allocator, problem: *nl.Problem, comptime fmt: []const u8, args: anytype) error{ OutOfMemory, BadNetlist } {
    problem.text = try std.fmt.allocPrint(arena, fmt, args);
    return error.BadNetlist;
}

/// Builds the code for the GPU, unless an earlier run did.
fn build(io: std.Io, arena: Allocator, source: []const u8, arch: []const u8, nvcc: []const u8, o: *const compile.Options, problem: *nl.Problem) ![]align(8) const u8 {
    const flags = [_][]const u8{ "-cubin", "-std=c++17", "-allow-unsupported-compiler", "-w", arch };
    var hash: std.crypto.hash.sha2.Sha256 = .init(.{});
    for ([_][]const u8{ source, nvcc } ++ flags) |s| {
        hash.update(s);
        hash.update("\x00");
    }
    const folder = try std.fmt.allocPrint(arena, "{s}/{x}", .{ o.cache, hash.finalResult()[0..16] });
    const path = try std.fmt.allocPrint(arena, "{s}/design.cubin", .{folder});
    const cwd = std.Io.Dir.cwd();
    const most: std.Io.Limit = .limited(1 << 30);
    if (cwd.readFileAllocOptions(io, path, arena, most, .@"8", null)) |code| return code else |_| {}

    // Only the rename at the end makes the result visible, see compile.zig.
    var random: [8]u8 = undefined;
    io.random(&random);
    const temporary = try std.fmt.allocPrint(arena, "{s}/{x}.cubin", .{ folder, &random });
    const design = try std.fmt.allocPrint(arena, "{s}/design.cu", .{folder});
    cwd.createDirPath(io, folder) catch |e| return fail(arena, problem, "cannot make the folder {s}: {s}", .{ folder, @errorName(e) });
    cwd.writeFile(io, .{ .sub_path = design, .data = source }) catch |e| return fail(arena, problem, "cannot write {s}: {s}", .{ design, @errorName(e) });
    const start = std.Io.Clock.awake.now(io);
    const result = std.process.run(arena, io, .{
        .argv = try std.mem.concat(arena, []const u8, &.{ &.{ nvcc, design, "-o", temporary }, &flags }),
    }) catch |e| return fail(arena, problem, "cannot start the CUDA compiler ({s}): {s}; set NVCC to its path", .{ nvcc, @errorName(e) });
    if (result.term != .exited or result.term.exited != 0)
        return fail(arena, problem, "the CUDA compiler failed on {s}:\n{s}", .{ design, result.stderr[0..@min(result.stderr.len, 2000)] });
    try cwd.rename(temporary, cwd, path, io);
    if (!o.quiet) std.debug.print("design compiled for the GPU in {d:.1} s\n", .{@as(f64, @floatFromInt(start.untilNow(io, .awake).toNanoseconds())) / 1e9});
    return cwd.readFileAllocOptions(io, path, arena, most, .@"8", null) catch |e| fail(arena, problem, "cannot read {s}: {s}", .{ path, @errorName(e) });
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
    job: Job,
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
    cancel: *std.atomic.Value(u32),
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
        var free: usize = 0;
        var total: usize = 0;
        try g.check(g.driver.cuMemGetInfo_v2(&free, &total));
        const recorded: usize = @as(usize, clocks) * 4 * (@as(usize, if (record.text) d.text_words else 0) + @intFromBool(record.samples));
        const each: usize = 2 * @as(usize, d.value_bytes) + d.pending_bytes + 8 * (inputs + d.words.len) + recorded + 64;
        const room = @min(free / 10 * 8 / each, if (recorded == 0) std.math.maxInt(usize) else most_recorded / recorded);
        const count: u32 = @intCast(@min(wanted, room) / 32 * 32);
        if (count == 0) return fail(g.arena, g.problem, "this design with pieces of {d} clocks does not fit in the memory of the GPU", .{clocks});
        const n: usize = count;

        var cancel: ?*anyopaque = null;
        try g.check(g.driver.cuMemHostAlloc(&cancel, 64, device_map));
        b.* = .{
            .io = io,
            .gpu = g,
            .arena = b.arena,
            .predictor = undefined,
            .front = undefined,
            .count = count,
            .length = clocks,
            .job = undefined,
            .cancel = @ptrCast(@alignCast(cancel.?)),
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
        b.cancel.* = .init(0);
        b.front = try r.clone(arena);
        b.predictor = try .init(io, arena, r, r.compiled, g.problem);
        errdefer b.predictor.deinit();
        if (r.learned) |path| learned.load(io, path, &b.predictor);

        const changes = try arena.alloc(Change, r.changes.len);
        for (changes, r.changes) |*to, from| to.* = .{ .mask = from.mask, .value = from.value, .first = from.first, .last = from.last, .input = from.input };
        b.job = .{
            .values = try g.allocate(n * d.value_bytes),
            .starts = try g.allocate(n * d.value_bytes),
            .pending = try g.allocate(n * d.pending_bytes),
            .levels = try g.allocate(n * inputs * 8),
            .random = try g.allocate(n * 4),
            .failed = try g.allocate(n * 4),
            .state = try b.table(std.mem.sliceAsBytes(d.places)),
            .base = try g.allocate(d.words.len * 8),
            .changes = try b.table(std.mem.sliceAsBytes(changes)),
            .random_inputs = try b.table(std.mem.sliceAsBytes(r.random)),
            .used_inputs = try b.table(std.mem.sliceAsBytes(r.used)),
            .samples = if (record.samples) try g.allocate(n * clocks * 4) else 0,
            .text = if (record.text) try g.allocate(n * clocks * d.text_words * 4) else 0,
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
        try g.check(g.driver.cuMemHostGetDevicePointer_v2(&b.job.cancel, cancel.?, 0));
        try g.check(g.driver.cuMemsetD8_v2(b.job.pending, 0, n * d.pending_bytes));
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
            .samples = if (b.job.samples != 0) try b.gpu.hostMemory(clocks) else &.{},
            .text = if (b.job.text != 0) try b.gpu.hostMemory(clocks * b.gpu.design.text_words) else &.{},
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

    /// Runs the clocks after `front`, and moves `front` to the end of those that count.
    pub fn compute(b: *Batches, count: u32, length: u32, to: *Batch) !void {
        const g = b.gpu;
        to.first_clock = b.clock;
        to.length = length;
        to.good = 0;
        b.job.length = length;
        const begin = b.time();
        const predicted = try b.predictStarts(count);
        if (predicted == 0) return;
        const middle = b.time();
        b.statistics.predict += middle - begin;
        try b.runPieces(predicted);
        if (b.cancel.load(.monotonic) != 0) return;
        var good = predicted;
        for (b.failed[0..predicted], 0..) |f, n| if (f != 0) {
            good = @intCast(n);
            break;
        };
        if (good != 0) {
            const lanes = std.mem.alignForward(usize, good, 32) * length;
            if (b.job.samples != 0) try g.download(std.mem.sliceAsBytes(to.samples[0..lanes]), b.job.samples);
            if (b.job.text != 0) try g.download(std.mem.sliceAsBytes(to.text[0 .. lanes * g.design.text_words]), b.job.text);
            to.step = (good + most_states - 1) / most_states;
            const states = (good + to.step - 1) / to.step;
            try b.fetch(to.states, to.step - 1, to.step, good - 1, states, false);
            if (good < predicted and b.failed[good] & 1 == 0) try b.learn(to, good);
            if (predicted > 1) b.chooseWarmUp(good);
            b.apply(to, good, &b.front);
            b.clock += @as(u64, good) * length;
            b.statistics.batches += 1;
            b.statistics.pieces += good;
            if (good < count) b.statistics.wrong += 1;
            if (b.statistics.batches % 16 == 0) b.predictor.forgive();
        }
        b.statistics.gpu += b.time() - middle;
        to.good = good;
    }

    /// If not even one start is right, long pipelines may need more clocks to fill.  But
    /// it can also be that something new happened in the design just then.  So a shorter
    /// warm-up gets another chance later.
    fn chooseWarmUp(b: *Batches, good: u32) void {
        if (good > 1) {
            b.none_right = 0;
            b.shortened = false;
            b.all_right += 1;
            if (b.all_right < 8 or b.job.warm_up <= b.least_warm_up) return;
            b.job.warm_up /= 2;
            b.shortened = true;
            b.all_right = 0;
            return;
        }
        b.none_right += 1;
        if (b.none_right < 2) return;
        b.none_right = 0;
        if (b.job.warm_up >= predict.warm_up) return;
        // Right after it became shorter: that was the reason.
        if (b.shortened) b.least_warm_up = b.job.warm_up * 2;
        b.shortened = false;
        b.all_right = 0;
        b.job.warm_up *= 2;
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

    /// Returns for how many pieces there is a start.
    fn predictStarts(b: *Batches, count: u32) !u32 {
        const p = &b.predictor;
        if (p.copy == null) {
            try p.build(&b.front);
            try p.practise(&b.front, b.clock, Builder.practice);
            try b.chooseGiven();
            p.last();
        } else if (p.outdated) try b.renew();
        p.start(&b.front, b.clock);
        const small = &p.copy.?;
        const width = b.given_words.items.len;
        const inputs = b.job.input_count;
        for (0..count + 1) |n| {
            // The first piece is not predicted.  One more than needed: so close, the
            // small copy can go on learning in the next batch.
            if (n != 0) {
                const goal = (b.clock + n * b.job.length) -| b.job.warm_up;
                // A state that can never happen may not settle.
                while (p.clock < goal) {
                    if (b.cancel.load(.monotonic) != 0) return 0;
                    p.advance(goal) catch return @intCast(n);
                }
            }
            if (n == count) break;
            for (b.given[n * width ..][0..width], b.given_words.items) |*to, word| to.* = small.engine.values[word];
            for (small.levels, 0..) |level, i| b.levels[(n / 32 * inputs + i) * 32 + n % 32] = level;
            b.random[n] = small.random_value;
        }
        return count;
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

    /// The registers that the small copy predicts, and the clocks.
    fn chooseGiven(b: *Batches) !void {
        const arena = b.arena.allocator();
        const g = b.gpu;
        const e = &b.predictor.copy.?.engine;
        b.given_words.clearRetainingCapacity();
        for (e.registers) |*x| for (0..engine.wordsFor(x.d.width)) |i| try b.given_words.append(arena, x.q + @as(u32, @intCast(i)));
        for (e.clocks) |*k| try b.given_words.append(arena, k.previous);
        const width = b.given_words.items.len;
        if (width > b.given_room) {
            if (b.given_room != 0) for ([_]Pointer{ b.job.given, b.job.given_places }) |p| try g.check(g.driver.cuMemFree_v2(p));
            b.job.given = try g.allocate(width * b.count * 8);
            b.job.given_places = try g.allocate(width * @sizeOf(cuda.Place));
            b.given = try arena.alloc(u64, width * b.count);
            b.given_room = width;
        }
        const places = try std.heap.smp_allocator.alloc(cuda.Place, width);
        defer std.heap.smp_allocator.free(places);
        for (places, b.given_words.items) |*place, word|
            place.* = g.design.places[std.mem.indexOfScalar(u32, g.design.words, word).?];
        try g.upload(b.job.given_places, std.mem.sliceAsBytes(places));
        b.job.given_count = @intCast(width);
    }

    fn runPieces(b: *Batches, count: u32) !void {
        const g = b.gpu;
        for (b.base, g.design.words) |*to, word| to.* = b.front.engine.values[word];
        try g.upload(b.job.base, std.mem.sliceAsBytes(b.base));
        try g.upload(b.job.given, std.mem.sliceAsBytes(b.given[0 .. count * b.given_words.items.len]));
        try g.upload(b.job.levels, std.mem.sliceAsBytes(b.levels[0 .. std.mem.alignForward(usize, count, 32) * b.job.input_count]));
        try g.upload(b.job.random, std.mem.sliceAsBytes(b.random[0..count]));
        b.job.first_clock = b.clock;
        b.job.count = count;
        try g.check(g.driver.cuMemsetD8_v2(b.job.stop, 0, 4));
        try g.launch(g.run_pieces, count, &.{&b.job});
        if (b.cancel.load(.monotonic) != 0) return;
        try g.launch(g.compare_pieces, count, &.{&b.job});
        try g.download(std.mem.sliceAsBytes(b.failed[0..count]), b.job.failed);
    }

    /// Fetches the states of pieces first, first + step, ..., but at most last.
    fn fetch(b: *Batches, to: []u64, first: u32, step: u32, last: u32, pieces: u32, start: bool) !void {
        const which: u32 = @intFromBool(start);
        const words = pieces * b.stateSize();
        try b.gpu.launch(b.gpu.copy_pieces, @min(1 << 14, words), &.{ &b.job, &first, &step, &last, &pieces, &which });
        try b.gpu.download(std.mem.sliceAsBytes(to[0..words]), b.job.answer);
    }

    /// Piece `n` began in a wrong state.
    fn learn(b: *Batches, batch: *const Batch, n: u32) !void {
        const d = &b.gpu.design;
        const start = b.wrong;
        const state = try std.heap.smp_allocator.alloc(u64, b.stateSize());
        defer std.heap.smp_allocator.free(state);
        try b.fetch(state, n, 0, n, 1, true);
        @memcpy(start, b.front.engine.values);
        for (d.words[0..d.compared], state[0..d.compared]) |word, value| start[word] = value;
        b.apply(batch, n, &b.front);
        _ = b.predictor.check(b.front.engine.values, start);
    }
};
