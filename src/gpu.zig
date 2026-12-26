//! Runs many pieces of time at once on an NVIDIA GPU, one on every GPU thread.
//!
//!   predict.zig    predicts where each piece of a batch starts
//!   the GPU        runs all pieces, records what comes out, and compares the start
//!                  of each piece with the end of the one before it
//!   the caller     takes the pieces up to the first wrong start, and goes on there
//!
//! As in pieces.zig, a wrong prediction costs time but never changes the result.
//! The code for the design comes from cuda.zig and is built by nvcc, once.  The CUDA
//! driver is loaded when it is needed, so tishtrya also runs without one.
const std = @import("std");
const Allocator = std.mem.Allocator;
const compile = @import("compile.zig");
const cuda = @import("cuda.zig");
const cuts = @import("cuts.zig");
const engine = @import("engine.zig");
const nl = @import("netlist.zig");
const pieces = @import("pieces.zig");
const predict = @import("predict.zig");
const Goal = pieces.Goal;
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
    cuCtxSynchronize: *const fn () callconv(.c) c_int,
    cuModuleLoadData: *const fn (*Handle, [*]const u8) callconv(.c) c_int,
    cuModuleGetFunction: *const fn (*Handle, Handle, [*:0]const u8) callconv(.c) c_int,
    cuMemGetInfo_v2: *const fn (*usize, *usize) callconv(.c) c_int,
    cuMemAlloc_v2: *const fn (*Pointer, usize) callconv(.c) c_int,
    cuMemFree_v2: *const fn (Pointer) callconv(.c) c_int,
    cuMemcpyHtoD_v2: *const fn (Pointer, *const anyopaque, usize) callconv(.c) c_int,
    cuMemcpyDtoH_v2: *const fn (*anyopaque, Pointer, usize) callconv(.c) c_int,
    cuMemsetD8_v2: *const fn (Pointer, u8, usize) callconv(.c) c_int,
    cuLaunchKernel: *const fn (Handle, c_uint, c_uint, c_uint, c_uint, c_uint, c_uint, c_uint, Handle, [*]const ?*const anyopaque, ?*anyopaque) callconv(.c) c_int,
};
const major_version = 75;
const minor_version = 76;
/// Sleep instead of spinning while the GPU works.
const blocking = 4;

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
    first_clock: u64 = 0,
    length: u32 = 0,
    warm_up: u32 = predict.warm_up,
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
    copy_piece: Handle,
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
        try g.check(d.cuModuleGetFunction(&g.copy_piece, module, "copyPiece"));
        return g;
    }

    pub fn close(g: *Gpu) void {
        _ = g.driver.cuCtxDestroy_v2(g.context);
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

    fn upload(g: *const Gpu, to: Pointer, from: []const u8) !void {
        if (from.len != 0) try g.check(g.driver.cuMemcpyHtoD_v2(to, from.ptr, from.len));
    }

    fn download(g: *const Gpu, to: []u8, from: Pointer) !void {
        if (to.len != 0) try g.check(g.driver.cuMemcpyDtoH_v2(to.ptr, from, to.len));
    }

    fn launch(g: *const Gpu, kernel: Handle, threads: usize, parameters: []const ?*const anyopaque) !void {
        const block: c_uint = @intCast(@min(threads, 128));
        const blocks: c_uint = @intCast((threads + block - 1) / block);
        try g.check(g.driver.cuLaunchKernel(kernel, blocks, 1, 1, block, 1, 1, 0, null, parameters.ptr, null));
        try g.check(g.driver.cuCtxSynchronize());
    }
};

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

pub const Batches = struct {
    io: std.Io,
    gpu: *Gpu,
    arena: std.heap.ArenaAllocator,
    predictor: predict.Predictor,
    /// Until the first runners are known.
    watch: ?predict.Watch,
    /// Pieces in a batch, and clocks in a piece
    count: u32,
    length: u32,
    job: Job,
    /// What is different at the start of each piece: words of the value array.
    given_words: std.ArrayList(u32) = .empty,
    given_room: usize = 0,
    given: []u64,
    levels: []u64,
    random: []u32,
    failed: []u32,
    answer: []u64,
    samples: []u32,
    text: []u32,
    /// The start that was predicted wrongly, for learning
    wrong: []u64,
    statistics: Statistics = .{},

    pub const Statistics = struct { batches: u64 = 0, pieces: u64 = 0, wrong: u64 = 0, predict: i96 = 0, gpu: i96 = 0, take: i96 = 0 };

    /// `r` must stay where it is.
    pub fn create(io: std.Io, g: *Gpu, r: *const Run, wanted: u32, length: u32, record: struct { text: bool, samples: bool }) !*Batches {
        const gpa = std.heap.smp_allocator;
        const b = try gpa.create(Batches);
        b.* = .{
            .io = io,
            .gpu = g,
            .arena = .init(gpa),
            .predictor = undefined,
            .watch = undefined,
            .count = 0,
            .length = @max(length, 2 * predict.warm_up),
            .job = undefined,
            .given = &.{},
            .levels = undefined,
            .random = undefined,
            .failed = undefined,
            .answer = undefined,
            .samples = &.{},
            .text = &.{},
            .wrong = undefined,
        };
        errdefer {
            b.arena.deinit();
            gpa.destroy(b);
        }
        const arena = b.arena.allocator();
        const d = &g.design;
        const inputs: u32 = @intCast(r.levels.len);
        b.predictor = try .init(io, arena, r, r.compiled, g.problem);
        b.watch = try .init(arena, r, r.feedback);

        // As many as fit.  A bundle of 32 shares a block of memory.
        var free: usize = 0;
        var total: usize = 0;
        try g.check(g.driver.cuMemGetInfo_v2(&free, &total));
        const recorded: usize = @as(usize, b.length) * 4 * (@as(usize, if (record.text) d.text_words else 0) + @intFromBool(record.samples));
        const each: usize = 2 * @as(usize, d.value_bytes) + d.pending_bytes + 8 * (inputs + d.words.len) + recorded + 64;
        const room = @min(free / 10 * 8 / each, if (recorded == 0) std.math.maxInt(usize) else most_recorded / recorded);
        b.count = @intCast(@min(wanted, room) / 32 * 32);
        if (b.count == 0) return fail(g.arena, g.problem, "this design with pieces of {d} clocks does not fit in the memory of the GPU", .{b.length});
        const n: usize = b.count;

        b.levels = try arena.alloc(u64, n * inputs);
        b.random = try arena.alloc(u32, n);
        b.failed = try arena.alloc(u32, n);
        b.answer = try arena.alloc(u64, d.words.len + inputs);
        b.wrong = try arena.alloc(u64, r.engine.values.len);
        if (record.samples) b.samples = try arena.alloc(u32, n * b.length);
        if (record.text) b.text = try arena.alloc(u32, n * b.length * d.text_words);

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
            .samples = if (record.samples) try g.allocate(b.samples.len * 4) else 0,
            .text = if (record.text) try g.allocate(b.text.len * 4) else 0,
            .answer = try g.allocate(b.answer.len * 8),
            .length = b.length,
            .value_bytes = d.value_bytes,
            .pending_bytes = d.pending_bytes,
            .state_count = @intCast(d.words.len),
            .compared = d.compared,
            .change_count = @intCast(changes.len),
            .random_count = @intCast(r.random.len),
            .used_count = @intCast(r.used.len),
            .input_count = inputs,
        };
        try g.check(g.driver.cuMemsetD8_v2(b.job.pending, 0, n * d.pending_bytes));
        return b;
    }

    /// The most bytes that a batch records.  They go through the computer's memory.
    const most_recorded = 1 << 29;

    /// The memory on the GPU goes away with the Gpu.
    pub fn destroy(b: *Batches) void {
        b.predictor.deinit();
        b.arena.deinit();
        std.heap.smp_allocator.destroy(b);
    }

    fn table(b: *Batches, bytes: []const u8) !Pointer {
        const p = try b.gpu.allocate(bytes.len);
        try b.gpu.upload(p, bytes);
        return p;
    }

    /// Runs some clocks of `r`, which has run all before `clock`.  Returns the next
    /// clock.  Afterwards `r` is in the same state as after running them one by one.
    pub fn next(b: *Batches, r: *Run, clock: u64, goal: *const Goal) !u64 {
        const left = goal.limit - clock;
        if (b.watch) |*w| {
            const after = try oneByOne(r, clock, goal, @min(left, predict.Watch.clocks), w);
            w.finish(&b.predictor);
            b.watch = null;
            return after;
        }
        const count: u32 = @intCast(@min(b.count, left / b.length));
        if (count < 2) return oneByOne(r, clock, goal, left, null);
        const begin = b.time();
        const predicted = try b.predictStarts(r, clock, count);
        const middle = b.time();
        b.statistics.predict += middle - begin;
        try b.runBatch(r, clock, predicted);
        const good = b.countGood(predicted);
        b.statistics.gpu += b.time() - middle;
        // Then the design itself does not settle.  Let that happen for real.
        if (good == 0) return oneByOne(r, clock, goal, b.length, null);
        const taking = b.time();
        try b.take(r, clock, good, goal);
        if (good < count) {
            b.statistics.wrong += 1;
            if (good < predicted and b.failed[good] & 1 == 0) try b.learn(r, good);
        }
        b.statistics.batches += 1;
        b.statistics.pieces += good;
        if (b.statistics.batches % 16 == 0) b.predictor.forgive();
        b.statistics.take += b.time() - taking;
        return clock + @as(u64, good) * b.length;
    }

    fn time(b: *const Batches) i96 {
        return std.Io.Clock.awake.now(b.io).toNanoseconds();
    }

    fn oneByOne(r: *Run, clock: u64, goal: *const Goal, count: u64, watch: ?*predict.Watch) !u64 {
        for (clock..clock + count) |c| {
            if (try r.clock(c, goal.out, goal.monitor)) if (goal.on_picture) |f| try f(goal.context);
            if (watch) |w| w.look(&r.engine);
        }
        return clock + count;
    }

    /// Returns for how many pieces there is a start.
    fn predictStarts(b: *Batches, r: *const Run, clock: u64, count: u32) !u32 {
        const p = &b.predictor;
        if (p.copy == null) {
            try p.build(r);
            try b.chooseGiven();
        }
        p.start(r, clock);
        const small = &p.copy.?;
        const width = b.given_words.items.len;
        const inputs = b.job.input_count;
        for (0..count) |n| {
            if (n != 0) {
                const goal = clock + n * b.length - predict.warm_up;
                // A state that can never happen may not settle.
                while (p.clock < goal) p.advance(goal) catch return @intCast(n);
            }
            for (b.given[n * width ..][0..width], b.given_words.items) |*to, word| to.* = small.engine.values[word];
            for (small.levels, 0..) |level, i| b.levels[(n / 32 * inputs + i) * 32 + n % 32] = level;
            b.random[n] = small.random_value;
        }
        // Close enough to go on learning in the next batch
        const goal = clock + @as(u64, count) * b.length - predict.warm_up;
        while (p.clock < goal) p.advance(goal) catch break;
        return count;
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

    fn runBatch(b: *Batches, r: *const Run, clock: u64, count: u32) !void {
        const g = b.gpu;
        const d = &g.design;
        const base = b.answer[0..d.words.len];
        for (base, d.words) |*to, word| to.* = r.engine.values[word];
        try g.upload(b.job.base, std.mem.sliceAsBytes(base));
        try g.upload(b.job.given, std.mem.sliceAsBytes(b.given[0 .. count * b.given_words.items.len]));
        try g.upload(b.job.levels, std.mem.sliceAsBytes(b.levels[0 .. std.mem.alignForward(usize, count, 32) * b.job.input_count]));
        try g.upload(b.job.random, std.mem.sliceAsBytes(b.random[0..count]));
        b.job.first_clock = clock;
        b.job.count = count;
        try g.launch(g.run_pieces, count, &.{&b.job});
        try g.launch(g.compare_pieces, count, &.{&b.job});
        try g.download(std.mem.sliceAsBytes(b.failed[0..count]), b.job.failed);
    }

    fn countGood(b: *const Batches, count: u32) u32 {
        for (b.failed[0..count], 0..) |f, n| if (f != 0) return @intCast(n);
        return count;
    }

    /// Writes down what the first `good` pieces recorded, and brings `r` to their end.
    fn take(b: *Batches, r: *Run, clock: u64, good: u32, goal: *const Goal) !void {
        const g = b.gpu;
        const lanes = std.mem.alignForward(usize, good, 32);
        const words = g.design.text_words;
        if (goal.out) |w| {
            try g.download(std.mem.sliceAsBytes(b.text[0 .. lanes * b.length * words]), b.job.text);
            for (0..good) |n| for (0..b.length) |i| if (clock + n * b.length + i >= r.skip) {
                var at = (n / 32 * b.length + i) * 32 * words + n % 32;
                for (r.outputs, 0..) |o, number| {
                    if (number != 0) try w.writeByte(' ');
                    const width = r.engine.outputs[o].value.width;
                    var digit = (width + 3) / 4;
                    while (digit > 0) {
                        digit -= 1;
                        try w.writeByte("0123456789ABCDEF"[b.text[at + digit / 8 * 32] >> @intCast(digit % 8 * 4) & 15]);
                    }
                    at += (width + 31) / 32 * 32;
                }
                try w.writeByte('\n');
            };
        }
        if (goal.monitor) |m| {
            try g.download(std.mem.sliceAsBytes(b.samples[0 .. lanes * b.length]), b.job.samples);
            for (0..good) |n| for (0..b.length) |i| {
                const sample: pieces.Sample = @bitCast(b.samples[(n / 32 * b.length + i) * 32 + n % 32]);
                if (m.tick(sample)) if (goal.on_picture) |f| try f(goal.context);
            };
        }
        try b.copy(good - 1, false);
        for (g.design.words, b.answer[0..g.design.words.len]) |word, value| r.engine.values[word] = value;
        @memcpy(r.levels, b.answer[g.design.words.len..]);
        r.engine.wakeAll();
        try g.download(std.mem.asBytes(&r.random_value), b.job.random + 4 * @as(u64, good - 1));
    }

    fn learn(b: *Batches, r: *const Run, n: u32) !void {
        try b.copy(n, true);
        const d = &b.gpu.design;
        @memcpy(b.wrong, r.engine.values);
        for (d.words[0..d.compared], b.answer[0..d.compared]) |word, value| b.wrong[word] = value;
        _ = b.predictor.check(r.engine.values, b.wrong);
    }

    /// Fetches the state at the end of a piece, or at its start.
    fn copy(b: *Batches, n: u32, start: bool) !void {
        const which: u32 = @intFromBool(start);
        try b.gpu.launch(b.gpu.copy_piece, @min(1 << 14, b.answer.len), &.{ &b.job, &n, &which });
        try b.gpu.download(std.mem.sliceAsBytes(b.answer), b.job.answer);
    }
};
