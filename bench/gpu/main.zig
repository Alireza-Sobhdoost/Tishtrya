// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! What can this CPU and this GPU do for one run, and for many runs?
//!   usage: gpu_bench KERNELS.ptx CLOCKS MAC_HASH VGA_HASH
//!
//! First checks the CPU and GPU models against the hashes GHDL printed for the
//! VHDL designs after CLOCKS clocks, then measures speed.
const std = @import("std");
const models = @import("models.zig");
const Io = std.Io;

// The few CUDA driver functions needed; signatures from cuda.h.
const Ptr = u64;
const Handle = ?*anyopaque;
extern fn cuInit(flags: c_uint) c_int;
extern fn cuDeviceGet(device: *c_int, ordinal: c_int) c_int;
extern fn cuDeviceGetName(name: [*]u8, len: c_int, device: c_int) c_int;
extern fn cuCtxCreate_v2(ctx: *Handle, flags: c_uint, device: c_int) c_int;
extern fn cuCtxSynchronize() c_int;
extern fn cuModuleLoadData(module: *Handle, image: [*]const u8) c_int;
extern fn cuModuleGetFunction(function: *Handle, module: Handle, name: [*:0]const u8) c_int;
extern fn cuMemAlloc_v2(ptr: *Ptr, bytes: usize) c_int;
extern fn cuMemcpyDtoH_v2(dst: *anyopaque, src: Ptr, bytes: usize) c_int;
extern fn cuLaunchKernel(
    function: Handle,
    grid_x: c_uint,
    grid_y: c_uint,
    grid_z: c_uint,
    block_x: c_uint,
    block_y: c_uint,
    block_z: c_uint,
    shared_bytes: c_uint,
    stream: Handle,
    params: [*]const ?*const anyopaque,
    extra: ?*anyopaque,
) c_int;

const CudaError = error{Cuda};
fn check(result: c_int) CudaError!void {
    if (result != 0) {
        std.debug.print("CUDA error {d}\n", .{result});
        return error.Cuda;
    }
}

const max_runs = 131072;
const target_ms: f64 = 700; // length of one measurement

var out: Ptr = 0;
var io: Io = undefined;

fn launch(kernel: Handle, blocks: u32, threads: u32, clocks: u32, levels: u32) CudaError!f64 {
    const t0 = Io.Clock.awake.now(io);
    // many_* take two parameters and ignore the third entry
    const params = [_]?*const anyopaque{ &out, &clocks, &levels };
    try check(cuLaunchKernel(kernel, blocks, 1, 1, threads, 1, 1, 0, null, &params, null));
    try check(cuCtxSynchronize());
    return @as(f64, @floatFromInt(t0.untilNow(io, .awake).toNanoseconds())) / 1e9;
}

/// Clocks per second of one kernel launch, long enough to be reliable.
fn gpuSpeed(kernel: Handle, blocks: u32, threads: u32, levels: u32) CudaError!f64 {
    var clocks: u32 = 1000;
    _ = try launch(kernel, blocks, threads, clocks, levels); // warm up
    while (true) {
        const t = try launch(kernel, blocks, threads, clocks, levels);
        if (t * 1000 >= target_ms * 0.6) return @as(f64, @floatFromInt(clocks)) / t;
        const grow = @min(20.0, @max(1.5, target_ms / 1000 / t));
        clocks = @intFromFloat(@min(4e9 / @as(f64, @floatFromInt(levels)), @as(f64, @floatFromInt(clocks)) * grow));
    }
}

fn cpuWorker(comptime Model: type, seed: u32, clocks: u32) void {
    std.mem.doNotOptimizeAway(models.run(Model, seed, clocks));
}

/// Total clocks per second with one independent run on each thread.
fn cpuSpeed(comptime Model: type, threads: usize) !f64 {
    var pool: [256]std.Thread = undefined;
    var clocks: u32 = 1_000_000;
    while (true) {
        const t0 = Io.Clock.awake.now(io);
        for (pool[0..threads], 1..) |*p, seed|
            p.* = try std.Thread.spawn(.{}, cpuWorker, .{ Model, @as(u32, @intCast(seed)), clocks });
        for (pool[0..threads]) |p| p.join();
        const t = @as(f64, @floatFromInt(t0.untilNow(io, .awake).toNanoseconds())) / 1e9;
        if (t * 1000 >= target_ms * 0.6)
            return @as(f64, @floatFromInt(clocks)) * @as(f64, @floatFromInt(threads)) / t;
        clocks = @intFromFloat(@min(4e9, @as(f64, @floatFromInt(clocks)) * @max(1.5, target_ms / 1000 / t)));
    }
}

/// The design must match GHDL, and every GPU run must match the CPU.
fn verify(comptime Model: type, name: []const u8, kernel: Handle, clocks: u32, expected: u32) !void {
    const runs = 256;
    var gpu: [runs]u32 = undefined;
    _ = try launch(kernel, 1, runs, clocks, 0);
    try check(cuMemcpyDtoH_v2(&gpu, out, @sizeOf(@TypeOf(gpu))));
    if (gpu[0] != expected) {
        std.debug.print("{s}: GPU hash {X:0>8}, GHDL {X:0>8}\n", .{ name, gpu[0], expected });
        return error.WrongResult;
    }
    for (gpu, 1..) |g, seed| {
        if (g != models.run(Model, @intCast(seed), clocks)) {
            std.debug.print("{s}: run {d} differs between CPU and GPU\n", .{ name, seed });
            return error.WrongResult;
        }
    }
    std.debug.print("  {s}: GHDL = CPU = GPU after {d} clocks, {d} runs\n", .{ name, clocks, runs });
}

fn million(x: f64) f64 {
    return x / 1e6;
}

fn compare(comptime Model: type, name: []const u8, kernel: Handle) !void {
    const cores = try std.Thread.getCpuCount();
    const one = try cpuSpeed(Model, 1);
    const all = try cpuSpeed(Model, cores);
    std.debug.print("\n{s}, million clocks per second:\n", .{name});
    std.debug.print("  {s:<24}{s:>12}{s:>14}\n", .{ "", "each run", "all runs" });
    std.debug.print("  {s:<24}{d:>12.2}{d:>14.1}\n", .{ "CPU, 1 run", million(one), million(one) });
    std.debug.print("  CPU, {d:<3} runs           {d:>12.2}{d:>14.1}\n", .{ cores, million(all) / @as(f64, @floatFromInt(cores)), million(all) });
    for ([_]u32{ 1, 256, 4096, 32768, max_runs }) |runs| {
        const threads = @min(runs, 256);
        const each = try gpuSpeed(kernel, runs / threads, threads, 1);
        std.debug.print("  GPU, {d:<6} runs        {d:>12.2}{d:>14.1}\n", .{ runs, million(each), million(each) * @as(f64, @floatFromInt(runs)) });
    }
}

pub fn main(init: std.process.Init) !u8 {
    io = init.io;
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 5) {
        std.debug.print("usage: gpu_bench KERNELS.ptx CLOCKS MAC_HASH VGA_HASH\n", .{});
        return 2;
    }
    const ptx = try std.Io.Dir.cwd().readFileAllocOptions(io, args[1], arena, .limited(1 << 24), .of(u8), 0);
    const clocks = try std.fmt.parseInt(u32, args[2], 10);

    var device: c_int = 0;
    var ctx: Handle = null;
    var module: Handle = null;
    var name: [128]u8 = @splat(0);
    try check(cuInit(0));
    try check(cuDeviceGet(&device, 0));
    try check(cuDeviceGetName(&name, name.len, device));
    // 4 = wait in the driver instead of keeping a CPU core busy
    try check(cuCtxCreate_v2(&ctx, 4, device));
    try check(cuModuleLoadData(&module, ptx.ptr));
    var mac: Handle = null;
    var vga: Handle = null;
    var one_run: Handle = null;
    try check(cuModuleGetFunction(&mac, module, "many_mac"));
    try check(cuModuleGetFunction(&vga, module, "many_vga"));
    try check(cuModuleGetFunction(&one_run, module, "one_run"));
    try check(cuMemAlloc_v2(&out, max_runs * @sizeOf(u32)));

    std.debug.print("{s}\nChecking:\n", .{std.mem.sliceTo(&name, 0)});
    try verify(models.Mac, "mac", mac, clocks, try std.fmt.parseInt(u32, args[3], 16));
    try verify(models.Vga, "vga", vga, clocks, try std.fmt.parseInt(u32, args[4], 16));

    try compare(models.Mac, "mac", mac);
    try compare(models.Vga, "vga", vga);

    std.debug.print("\nOne run split over 256 GPU threads, one operation per thread,\nall threads meeting after every logic level, million clocks per second:\n", .{});
    for ([_]u32{ 1, 5, 20, 100, 400 }) |levels| {
        std.debug.print("  {d:>4} logic levels {d:>10.3}\n", .{ levels, million(try gpuSpeed(one_run, 1, 256, levels)) });
    }
    return 0;
}
