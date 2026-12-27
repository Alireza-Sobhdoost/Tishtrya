// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Runs the pieces on an NVIDIA GPU with CUDA.  gpu.zig uses it like vulkan.zig.
//!
//! The code for the design comes from cuda.zig and is built by nvcc, once.  The driver is
//! opened when it is needed, so tishtrya also runs without one.
const std = @import("std");
const system = @import("system.zig");
const Allocator = std.mem.Allocator;
const compile = @import("compile.zig");
const gpu = @import("gpu.zig");
const nl = @import("netlist.zig");
const Job = gpu.Job;
const Pointer = gpu.Pointer;
const fail = gpu.fail;

const Handle = ?*anyopaque;

/// The functions of libcuda that are used here, by their names there.
const Driver = struct {
    cuInit: *const fn (c_uint) callconv(.c) c_int,
    cuDeviceGet: *const fn (*c_int, c_int) callconv(.c) c_int,
    cuDeviceGetAttribute: *const fn (*c_int, c_int, c_int) callconv(.c) c_int,
    cuGetErrorName: *const fn (c_int, *?[*:0]const u8) callconv(.c) c_int,
    cuCtxCreate_v2: *const fn (*Handle, c_uint, c_int) callconv(.c) c_int,
    cuCtxDestroy_v2: *const fn (Handle) callconv(.c) c_int,
    cuCtxSetCurrent: *const fn (Handle) callconv(.c) c_int,
    cuModuleLoadData: *const fn (*Handle, [*]const u8) callconv(.c) c_int,
    cuModuleGetFunction: *const fn (*Handle, Handle, [*:0]const u8) callconv(.c) c_int,
    cuMemGetInfo_v2: *const fn (*usize, *usize) callconv(.c) c_int,
    cuMemAlloc_v2: *const fn (*Pointer, usize) callconv(.c) c_int,
    cuMemFree_v2: *const fn (Pointer) callconv(.c) c_int,
    cuMemHostAlloc: *const fn (*?*anyopaque, usize, c_uint) callconv(.c) c_int,
    cuMemHostGetDevicePointer_v2: *const fn (*Pointer, *anyopaque, c_uint) callconv(.c) c_int,
    cuStreamCreate: *const fn (*Handle, c_uint) callconv(.c) c_int,
    cuStreamSynchronize: *const fn (Handle) callconv(.c) c_int,
    cuStreamQuery: *const fn (Handle) callconv(.c) c_int,
    cuMemcpyHtoDAsync_v2: *const fn (Pointer, *const anyopaque, usize, Handle) callconv(.c) c_int,
    cuMemcpyDtoHAsync_v2: *const fn (*anyopaque, Pointer, usize, Handle) callconv(.c) c_int,
    cuMemsetD8Async: *const fn (Pointer, u8, usize, Handle) callconv(.c) c_int,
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
/// What cuStreamQuery() says while the GPU still works.
const not_ready = 600;
/// Memory of the computer that the GPU can read.
const device_map = 2;

/// Threads that share a unit of the GPU.
const block_size = 128;

pub const Cuda = struct {
    arena: Allocator,
    problem: *nl.Problem,
    driver: Driver,
    device: c_int,
    context: Handle,
    run_pieces: Handle,
    compare_pieces: Handle,
    copy_pieces: Handle,
    /// What is in the same stream happens in order.  Two streams do not wait for each
    /// other, so that data can be copied while the pieces run.
    work: Handle,
    copies: Handle,
    /// So many pieces fit on the GPU at once.
    wave: u32,

    pub fn open(io: std.Io, arena: Allocator, nvcc: []const u8, source: []const u8, o: *const compile.Options, problem: *nl.Problem) !*Cuda {
        const g = try arena.create(Cuda);
        g.problem = problem;
        g.arena = arena;
        var library = system.Library.open("libcuda.so.1") catch
            return fail(arena, problem, "CUDA needs an NVIDIA GPU and its driver: cannot open libcuda.so.1", .{});
        inline for (@typeInfo(Driver).@"struct".fields) |f| @field(g.driver, f.name) = library.lookup(f.type, f.name) orelse
            return fail(arena, problem, "the NVIDIA driver is too old: it has no {s}", .{f.name});
        const d = &g.driver;
        try g.check(d.cuInit(0));
        try g.check(d.cuDeviceGet(&g.device, 0));
        const device = g.device;
        var major: c_int = 0;
        var minor: c_int = 0;
        try g.check(d.cuDeviceGetAttribute(&major, major_version, device));
        try g.check(d.cuDeviceGetAttribute(&minor, minor_version, device));

        const arch = try std.fmt.allocPrint(arena, "-arch=sm_{d}{d}", .{ major, minor });
        const code = try build(io, arena, source, arch, nvcc, o, problem);

        try g.check(d.cuCtxCreate_v2(&g.context, blocking, device));
        for ([_]*Handle{ &g.work, &g.copies }) |stream| try g.check(d.cuStreamCreate(stream, 0));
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

    pub fn close(g: *Cuda) void {
        _ = g.driver.cuCtxDestroy_v2(g.context);
    }

    /// Every thread that uses the GPU must call this first.
    pub fn use(g: *const Cuda) !void {
        try g.check(g.driver.cuCtxSetCurrent(g.context));
    }

    fn check(g: *const Cuda, result: c_int) !void {
        if (result == 0) return;
        var name: ?[*:0]const u8 = null;
        _ = g.driver.cuGetErrorName(result, &name);
        return fail(g.arena, g.problem, "the GPU reports {s}", .{if (name) |n| std.mem.span(n) else "an unknown error"});
    }

    pub fn allocate(g: *Cuda, size: usize) !Pointer {
        var p: Pointer = 0;
        try g.check(g.driver.cuMemAlloc_v2(&p, @max(size, 8)));
        return p;
    }
    pub fn free(g: *Cuda, p: Pointer) !void {
        try g.check(g.driver.cuMemFree_v2(p));
    }
    pub fn freeMemory(g: *const Cuda) !usize {
        var left: usize = 0;
        var total: usize = 0;
        try g.check(g.driver.cuMemGetInfo_v2(&left, &total));
        return left;
    }

    /// Memory of the computer that the GPU can use, and to which it copies twice as fast.
    /// It goes away with this.
    pub fn hostMemory(g: *Cuda, size: usize) ![]align(8) u8 {
        var p: ?*anyopaque = null;
        try g.check(g.driver.cuMemHostAlloc(&p, size, device_map));
        return @as([*]align(8) u8, @ptrCast(@alignCast(p.?)))[0..size];
    }
    pub fn flag(g: *Cuda) ![*]align(8) u8 {
        return (try g.hostMemory(8)).ptr;
    }
    /// The address by which the GPU knows memory from hostMemory() or flag().
    pub fn addressOf(g: *const Cuda, p: [*]u8) !Pointer {
        var y: Pointer = 0;
        try g.check(g.driver.cuMemHostGetDevicePointer_v2(&y, p, 0));
        return y;
    }

    pub fn upload(g: *Cuda, to: Pointer, from: []const u8) !void {
        if (from.len == 0) return;
        try g.check(g.driver.cuMemcpyHtoDAsync_v2(to, from.ptr, from.len, g.copies));
        // Without this, the data may still be on its way when a kernel reads it.
        try g.check(g.driver.cuStreamSynchronize(g.copies));
    }
    pub fn download(g: *Cuda, to: []u8, from: Pointer) !void {
        if (to.len == 0) return;
        try g.check(g.driver.cuMemcpyDtoHAsync_v2(to.ptr, from, to.len, g.copies));
        try g.check(g.driver.cuStreamSynchronize(g.copies));
    }
    pub fn clear(g: *Cuda, p: Pointer, size: usize) !void {
        try g.check(g.driver.cuMemsetD8Async(p, 0, size, g.work));
    }

    /// Runs all pieces of a job, and then compares them.
    pub fn launch(g: *Cuda, job: *const Job) !void {
        try g.clear(job.stop, 4);
        try g.start(g.run_pieces, job.count, &.{job});
        try g.start(g.compare_pieces, job.count, &.{job});
    }
    pub fn copy(g: *Cuda, job: *const Job, threads: usize, x: gpu.Copy) !void {
        const starts: u32 = @intFromBool(x.starts);
        try g.start(g.copy_pieces, threads, &.{ job, &x.first, &x.step, &x.last, &x.pieces, &starts });
    }

    pub fn wait(g: *Cuda) !void {
        try g.check(g.driver.cuStreamSynchronize(g.work));
    }
    /// Whether all kernels are done.
    pub fn finished(g: *Cuda) !bool {
        const result = g.driver.cuStreamQuery(g.work);
        if (result == not_ready) return false;
        try g.check(result);
        return true;
    }

    /// Lets a kernel run after those before it.  Does not wait for it.
    fn start(g: *const Cuda, kernel: Handle, threads: usize, parameters: []const ?*const anyopaque) !void {
        const block: c_uint = @intCast(@min(threads, block_size));
        const blocks: c_uint = @intCast((threads + block - 1) / block);
        try g.check(g.driver.cuLaunchKernel(kernel, blocks, 1, 1, block, 1, 1, 0, g.work, parameters.ptr, null));
    }
};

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
    compile.writeWhole(io, arena, design, source) catch |e| return fail(arena, problem, "cannot write {s}: {s}", .{ design, @errorName(e) });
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
