// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Runs the pieces on any GPU that has a Vulkan driver: AMD, Intel or NVIDIA, a card or a
//! part of the processor.  gpu.zig uses it like cuda_driver.zig.
//!
//! The Vulkan loader is opened when it is needed, so tishtrya also runs without one, and
//! one tishtrya works on all of them.  The program for the GPU comes from shader.zig.  The
//! driver turns it into its own machine code; that is kept for the next time.
//!
//!   memory        a buffer for each allocation.  Kernels see only addresses.
//!   work          one queue.  What is given to it happens in order.
//!   copies        a second queue, if there is one, so that data can be copied while the
//!                 pieces run.  Not needed where the computer can reach the memory of the
//!                 GPU itself.
const std = @import("std");
const system = @import("system.zig");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const compile = @import("compile.zig");
const nl = @import("netlist.zig");
const shader = @import("shader.zig");
const gpu = @import("gpu.zig");
const Job = gpu.Job;
const Pointer = gpu.Pointer;

const Handle = ?*anyopaque;
/// Things that are a number even on 32-bit computers
const Object = u64;
const Next = ?*const anyopaque;

const DeviceProperties = extern struct {
    api_version: u32,
    driver_version: u32,
    vendor: u32,
    device: u32,
    kind: Kind,
    name: [256]u8,
    uuid: [16]u8,
    limits: extern struct { before: [7]u32, storage_range: u32, rest: [140]u32 } align(8),
};
pub const Kind = enum(u32) { other = 0, integrated = 1, discrete = 2, virtual = 3, cpu = 4, _ };
const Properties = extern struct { type: u32 = 1000059001, next: ?*anyopaque = null, base: DeviceProperties = undefined };
const AmdCores = extern struct { type: u32 = 1000185000, next: ?*anyopaque = null, engines: u32 = 0, arrays: u32 = 0, units: u32 = 0, simds: u32 = 0, waves: u32 = 0, wave_size: u32 = 0, rest: [8]u32 = undefined };
const NvidiaCores = extern struct { type: u32 = 1000154001, next: ?*anyopaque = null, units: u32 = 0, warps: u32 = 0 };
const Extension = extern struct { name: [256]u8, version: u32 };
const Family = extern struct { flags: u32, count: u32, timestamp: u32, transfer: [3]u32 };
const MemoryType = extern struct { flags: u32, heap: u32 };
const Heap = extern struct { size: u64, flags: u32 };
const MemoryProperties = extern struct { type: u32 = 1000059006, next: ?*anyopaque = null, type_count: u32 = 0, types: [32]MemoryType = undefined, heap_count: u32 = 0, heaps: [16]Heap = undefined };
const Budget = extern struct { type: u32 = 1000237000, next: ?*anyopaque = null, budget: [16]u64 = @splat(0), usage: [16]u64 = @splat(0) };

const Small8 = extern struct { type: u32 = 1000177000, next: ?*anyopaque = null, storage: u32 = 0, uniform: u32 = 0, push: u32 = 0 };
const Small16 = extern struct { type: u32 = 1000083000, next: ?*anyopaque = null, storage: u32 = 0, uniform: u32 = 0, push: u32 = 0, in_out: u32 = 0 };
const Addresses = extern struct { type: u32 = 1000257000, next: ?*anyopaque = null, address: u32 = 0, replay: u32 = 0, multi: u32 = 0 };
const Int8 = extern struct { type: u32 = 1000082000, next: ?*anyopaque = null, float16: u32 = 0, int8: u32 = 0 };
const Features = extern struct { type: u32 = 1000059000, next: ?*anyopaque = null, all: [55]u32 = @splat(0) };
/// Where shaderInt16 is in the list of all.
const int16 = 41;

const ApplicationInfo = extern struct { type: u32 = 0, next: Next = null, name: ?[*:0]const u8 = "tishtrya", version: u32 = 1, engine: ?[*:0]const u8 = null, engine_version: u32 = 0, api: u32 = version_1_2 };
const InstanceInfo = extern struct { type: u32 = 1, next: Next = null, flags: u32 = 0, application: *const ApplicationInfo, layer_count: u32 = 0, layers: Next = null, extension_count: u32 = 0, extensions: Next = null };
const QueueInfo = extern struct { type: u32 = 2, next: Next = null, flags: u32 = 0, family: u32, count: u32, priorities: [*]const f32 };
const DeviceInfo = extern struct { type: u32 = 3, next: Next, flags: u32 = 0, queue_count: u32, queues: [*]const QueueInfo, layer_count: u32 = 0, layers: Next = null, extension_count: u32 = 0, extensions: Next = null, features: Next = null };
const BufferInfo = extern struct { type: u32 = 12, next: Next = null, flags: u32 = 0, size: u64, usage: u32 = transfer_from | transfer_to | storage | addressable, sharing: u32, family_count: u32, families: [*]const u32 };
const Requirements = extern struct { size: u64, alignment: u64, types: u32 };
const AllocateFlags = extern struct { type: u32 = 1000060000, next: Next = null, flags: u32 = 2, mask: u32 = 0 };
const AllocateInfo = extern struct { type: u32 = 5, next: Next, size: u64, index: u32 };
const AddressInfo = extern struct { type: u32 = 1000244001, next: Next = null, buffer: Object };
const ModuleInfo = extern struct { type: u32 = 16, next: Next = null, flags: u32 = 0, size: usize, code: [*]const u32 };
const CacheInfo = extern struct { type: u32 = 17, next: Next = null, flags: u32 = 0, size: usize, data: ?[*]const u8 };
const Binding = extern struct { number: u32, kind: u32 = storage_buffer, count: u32 = 1, stages: u32 = compute_stage, samplers: Next = null };
const SetLayoutInfo = extern struct { type: u32 = 32, next: Next = null, flags: u32 = 0, count: u32, bindings: [*]const Binding };
const PoolSize = extern struct { kind: u32 = storage_buffer, count: u32 };
const SetPoolInfo = extern struct { type: u32 = 33, next: Next = null, flags: u32 = 0, sets: u32 = 1, count: u32 = 1, sizes: *const PoolSize };
const SetInfo = extern struct { type: u32 = 34, next: Next = null, pool: Object, count: u32 = 1, layouts: *const Object };
const Bound = extern struct { buffer: Object, offset: u64 = 0, size: u64 = ~@as(u64, 0) };
const Write = extern struct { type: u32 = 35, next: Next = null, set: Object, first: u32, element: u32 = 0, count: u32 = 1, kind: u32 = storage_buffer, images: Next = null, buffers: *const Bound, texels: Next = null };
const PushRange = extern struct { stages: u32 = compute_stage, offset: u32 = 0, size: u32 };
const LayoutInfo = extern struct { type: u32 = 30, next: Next = null, flags: u32 = 0, set_count: u32 = 1, sets: *const Object, range_count: u32 = 1, ranges: *const PushRange };
const StageInfo = extern struct { type: u32 = 18, next: Next = null, flags: u32 = 0, stage: u32 = compute_stage, module: Object, name: [*:0]const u8, constants: Next = null };
const PipelineInfo = extern struct { type: u32 = 29, next: Next = null, flags: u32 = dispatch_base, stage: StageInfo, layout: Object, base: Object = 0, base_index: i32 = -1 };
const PoolInfo = extern struct { type: u32 = 39, next: Next = null, flags: u32 = 2, family: u32 };
const CommandsInfo = extern struct { type: u32 = 40, next: Next = null, pool: Object, level: u32 = 0, count: u32 = 1 };
const BeginInfo = extern struct { type: u32 = 42, next: Next = null, flags: u32 = 1, inherited: Next = null };
const FenceInfo = extern struct { type: u32 = 8, next: Next = null, flags: u32 = 1 };
const Barrier = extern struct { type: u32 = 46, next: Next = null, from: u32, to: u32 };
const Copy = extern struct { from: u64, to: u64, size: u64 };
const SubmitInfo = extern struct { type: u32 = 4, next: Next = null, wait_count: u32 = 0, waits: Next = null, stages: Next = null, count: u32 = 1, commands: *const Handle, signal_count: u32 = 0, signals: Next = null };

const version_1_2 = 1 << 22 | 2 << 12;
const transfer_from = 1;
const transfer_to = 2;
const storage = 0x20;
const addressable = 0x20000;
const compute_stage = 0x20;
const dispatch_base = 0x10;
const storage_buffer = 7;
const all_commands = 0x10000;
const host_stage = 0x4000;
const host_read = 0x2000;
const any_read = 0x8000;
const any_write = 0x10000;
// Queues
const compute = 2;
const transfer = 4;
const video_decode = 0x20;
const video_encode = 0x40;
const optical_flow = 0x100;
// Memory
const on_gpu = 1;
const visible = 2;
const coherent = 4;
const cached = 8;

/// The functions that need only the loader.
const Loader = struct {
    vkCreateInstance: *const fn (*const InstanceInfo, Next, *Handle) callconv(.c) i32,
};
/// The rest, by their names there.
const Functions = struct {
    vkDestroyInstance: *const fn (Handle, Next) callconv(.c) void,
    vkEnumeratePhysicalDevices: *const fn (Handle, *u32, ?[*]Handle) callconv(.c) i32,
    vkGetPhysicalDeviceProperties: *const fn (Handle, *DeviceProperties) callconv(.c) void,
    vkGetPhysicalDeviceProperties2: *const fn (Handle, *Properties) callconv(.c) void,
    vkGetPhysicalDeviceFeatures2: *const fn (Handle, *Features) callconv(.c) void,
    vkGetPhysicalDeviceMemoryProperties2: *const fn (Handle, *MemoryProperties) callconv(.c) void,
    vkGetPhysicalDeviceQueueFamilyProperties: *const fn (Handle, *u32, ?[*]Family) callconv(.c) void,
    vkEnumerateDeviceExtensionProperties: *const fn (Handle, ?[*:0]const u8, *u32, ?[*]Extension) callconv(.c) i32,
    vkCreateDevice: *const fn (Handle, *const DeviceInfo, Next, *Handle) callconv(.c) i32,
    vkDestroyDevice: *const fn (Handle, Next) callconv(.c) void,
    vkDeviceWaitIdle: *const fn (Handle) callconv(.c) i32,
    vkGetDeviceQueue: *const fn (Handle, u32, u32, *Handle) callconv(.c) void,
    vkCreateBuffer: *const fn (Handle, *const BufferInfo, Next, *Object) callconv(.c) i32,
    vkDestroyBuffer: *const fn (Handle, Object, Next) callconv(.c) void,
    vkGetBufferMemoryRequirements: *const fn (Handle, Object, *Requirements) callconv(.c) void,
    vkAllocateMemory: *const fn (Handle, *const AllocateInfo, Next, *Object) callconv(.c) i32,
    vkFreeMemory: *const fn (Handle, Object, Next) callconv(.c) void,
    vkBindBufferMemory: *const fn (Handle, Object, Object, u64) callconv(.c) i32,
    vkMapMemory: *const fn (Handle, Object, u64, u64, u32, *?[*]u8) callconv(.c) i32,
    vkGetBufferDeviceAddress: *const fn (Handle, *const AddressInfo) callconv(.c) u64,
    vkCreateShaderModule: *const fn (Handle, *const ModuleInfo, Next, *Object) callconv(.c) i32,
    vkDestroyShaderModule: *const fn (Handle, Object, Next) callconv(.c) void,
    vkCreatePipelineCache: *const fn (Handle, *const CacheInfo, Next, *Object) callconv(.c) i32,
    vkGetPipelineCacheData: *const fn (Handle, Object, *usize, ?[*]u8) callconv(.c) i32,
    vkDestroyPipelineCache: *const fn (Handle, Object, Next) callconv(.c) void,
    vkCreateDescriptorSetLayout: *const fn (Handle, *const SetLayoutInfo, Next, *Object) callconv(.c) i32,
    vkDestroyDescriptorSetLayout: *const fn (Handle, Object, Next) callconv(.c) void,
    vkCreateDescriptorPool: *const fn (Handle, *const SetPoolInfo, Next, *Object) callconv(.c) i32,
    vkDestroyDescriptorPool: *const fn (Handle, Object, Next) callconv(.c) void,
    vkAllocateDescriptorSets: *const fn (Handle, *const SetInfo, *Object) callconv(.c) i32,
    vkUpdateDescriptorSets: *const fn (Handle, u32, [*]const Write, u32, Next) callconv(.c) void,
    vkCmdBindDescriptorSets: *const fn (Handle, u32, Object, u32, u32, *const Object, u32, Next) callconv(.c) void,
    vkCreatePipelineLayout: *const fn (Handle, *const LayoutInfo, Next, *Object) callconv(.c) i32,
    vkDestroyPipelineLayout: *const fn (Handle, Object, Next) callconv(.c) void,
    vkCreateComputePipelines: *const fn (Handle, Object, u32, [*]const PipelineInfo, Next, [*]Object) callconv(.c) i32,
    vkDestroyPipeline: *const fn (Handle, Object, Next) callconv(.c) void,
    vkCreateCommandPool: *const fn (Handle, *const PoolInfo, Next, *Object) callconv(.c) i32,
    vkDestroyCommandPool: *const fn (Handle, Object, Next) callconv(.c) void,
    vkAllocateCommandBuffers: *const fn (Handle, *const CommandsInfo, *Handle) callconv(.c) i32,
    vkBeginCommandBuffer: *const fn (Handle, *const BeginInfo) callconv(.c) i32,
    vkEndCommandBuffer: *const fn (Handle) callconv(.c) i32,
    vkCmdPipelineBarrier: *const fn (Handle, u32, u32, u32, u32, ?*const Barrier, u32, Next, u32, Next) callconv(.c) void,
    vkCmdBindPipeline: *const fn (Handle, u32, Object) callconv(.c) void,
    vkCmdPushConstants: *const fn (Handle, Object, u32, u32, u32, *const anyopaque) callconv(.c) void,
    vkCmdDispatchBase: *const fn (Handle, u32, u32, u32, u32, u32, u32) callconv(.c) void,
    vkCmdCopyBuffer: *const fn (Handle, Object, Object, u32, *const Copy) callconv(.c) void,
    vkCmdUpdateBuffer: *const fn (Handle, Object, u64, u64, *const anyopaque) callconv(.c) void,
    vkCmdFillBuffer: *const fn (Handle, Object, u64, u64, u32) callconv(.c) void,
    vkCreateFence: *const fn (Handle, *const FenceInfo, Next, *Object) callconv(.c) i32,
    vkDestroyFence: *const fn (Handle, Object, Next) callconv(.c) void,
    vkResetFences: *const fn (Handle, u32, *const Object) callconv(.c) i32,
    vkGetFenceStatus: *const fn (Handle, Object) callconv(.c) i32,
    vkWaitForFences: *const fn (Handle, u32, *const Object, u32, u64) callconv(.c) i32,
    vkQueueSubmit: *const fn (Handle, u32, *const SubmitInfo, Object) callconv(.c) i32,
};

/// All GPUs that Vulkan knows here.
const Instance = struct {
    f: Functions,
    handle: Handle,
    devices: []Handle,

    fn open(arena: Allocator) !Instance {
        const name = switch (builtin.os.tag) {
            .windows => "vulkan-1.dll",
            .macos => "libvulkan.1.dylib",
            else => "libvulkan.so.1",
        };
        var library = system.Library.open(name) catch return error.NoVulkan;
        const lookup = library.lookup(*const fn (Handle, [*:0]const u8) callconv(.c) ?*const anyopaque, "vkGetInstanceProcAddr") orelse return error.NoVulkan;
        const create: @FieldType(Loader, "vkCreateInstance") = @ptrCast(@alignCast(lookup(null, "vkCreateInstance") orelse return error.NoVulkan));
        var x: Instance = undefined;
        if (create(&.{ .application = &.{} }, null, &x.handle) != 0) return error.NoVulkan;
        inline for (@typeInfo(Functions).@"struct".fields) |field|
            @field(x.f, field.name) = @ptrCast(@alignCast(lookup(x.handle, field.name) orelse return error.NoVulkan));
        errdefer x.f.vkDestroyInstance(x.handle, null);
        var count: u32 = 0;
        if (x.f.vkEnumeratePhysicalDevices(x.handle, &count, null) < 0) return error.NoVulkan;
        x.devices = try arena.alloc(Handle, count);
        if (x.f.vkEnumeratePhysicalDevices(x.handle, &count, x.devices.ptr) < 0) return error.NoVulkan;
        x.devices = x.devices[0..count];
        return x;
    }

    /// Whether the kernels can run there.
    fn fits(x: *const Instance, device: Handle) bool {
        var p: DeviceProperties = undefined;
        x.f.vkGetPhysicalDeviceProperties(device, &p);
        if (p.api_version < version_1_2) return false;
        var small: Int8 = .{};
        var addresses: Addresses = .{ .next = &small };
        var small16: Small16 = .{ .next = &addresses };
        var small8: Small8 = .{ .next = &small16 };
        var all: Features = .{ .next = &small8 };
        x.f.vkGetPhysicalDeviceFeatures2(device, &all);
        return small8.storage != 0 and small16.storage != 0 and addresses.address != 0 and small.int8 != 0 and all.all[int16] != 0;
    }

    fn has(x: *const Instance, arena: Allocator, device: Handle, extension: []const u8) !bool {
        var count: u32 = 0;
        if (x.f.vkEnumerateDeviceExtensionProperties(device, null, &count, null) < 0) return false;
        const extensions = try arena.alloc(Extension, count);
        if (x.f.vkEnumerateDeviceExtensionProperties(device, null, &count, extensions.ptr) < 0) return false;
        for (extensions[0..count]) |*e| if (std.mem.eql(u8, std.mem.sliceTo(&e.name, 0), extension)) return true;
        return false;
    }
};

/// A GPU, for choosing one.
pub const Found = struct { name: []const u8, kind: Kind, vendor: u32, usable: bool, index: usize };

/// The GPUs of this computer, the best first.  Empty if there is no Vulkan.
pub fn list(arena: Allocator) ![]const Found {
    var x = Instance.open(arena) catch |e| switch (e) {
        error.NoVulkan => return &.{},
        else => |other| return other,
    };
    defer x.f.vkDestroyInstance(x.handle, null);
    return listOf(arena, &x);
}

fn listOf(arena: Allocator, x: *const Instance) ![]const Found {
    const all = try arena.alloc(Found, x.devices.len);
    for (all, x.devices, 0..) |*to, device, i| {
        var p: DeviceProperties = undefined;
        x.f.vkGetPhysicalDeviceProperties(device, &p);
        to.* = .{ .name = try arena.dupe(u8, std.mem.sliceTo(&p.name, 0)), .kind = p.kind, .vendor = p.vendor, .usable = x.fits(device), .index = i };
    }
    std.mem.sort(Found, all, {}, struct {
        fn rank(k: Kind) u32 {
            return switch (k) {
                .discrete => 0,
                .integrated => 1,
                .virtual => 2,
                .cpu => 4,
                else => 3,
            };
        }
        fn less(_: void, a: Found, b: Found) bool {
            if (a.usable != b.usable) return a.usable;
            return rank(a.kind) < rank(b.kind);
        }
    }.less);
    return all;
}

/// Who made it, or the whole name.
pub fn maker(x: *const Found) []const u8 {
    return switch (x.vendor) {
        0x1002, 0x1022 => "AMD",
        0x8086 => "Intel",
        0x10de => "NVIDIA",
        else => x.name,
    };
}

/// Whether a person means this GPU by a word such as "amd" or "uhd".
pub fn isMeant(x: *const Found, wish: []const u8) bool {
    return std.ascii.findIgnoreCase(x.name, wish) != null or std.ascii.eqlIgnoreCase(maker(x), wish);
}

/// Words by which a person can choose between the GPUs here.  Two of the same maker need
/// their whole names.
pub fn choices(arena: Allocator) ![]const []const u8 {
    const all = try list(arena);
    var names: std.ArrayList([]const u8) = .empty;
    for (all, 0..) |*x, i| {
        if (!x.usable or x.kind == .cpu) continue;
        const alone = for (all, 0..) |*y, k| {
            if (i != k and std.mem.eql(u8, maker(x), maker(y))) break false;
        } else true;
        try names.append(arena, if (alone) maker(x) else x.name);
    }
    return names.items;
}

const Memory = struct { buffer: Object, memory: Object, address: Pointer, size: u64, host: ?[*]u8 };

const Lane = struct {
    queue: Handle = null,
    family: u32 = 0,
    pool: Object = 0,
    commands: [ring]Handle = @splat(null),
    fences: [ring]Object = @splat(0),
    turn: usize = 0,

    /// So many lists of commands can wait at once.
    const ring = 8;
};

pub const Vulkan = struct {
    arena: Allocator,
    problem: *nl.Problem,
    x: Instance,
    f: *const Functions,
    physical: Handle,
    device: Handle,
    work: Lane = .{},
    copies: Lane = .{},
    families: [2]u32 = undefined,
    types: MemoryProperties = .{},
    has_budget: bool,
    kind: Kind,
    /// Memory of the GPU that the computer can also reach directly, if any
    direct: bool = false,
    direct_reads: bool = false,
    memories: std.ArrayList(Memory) = .empty,
    /// What copyPieces and data on its way go through
    staging: Memory = undefined,
    table: Memory = undefined,
    set_layout: Object = 0,
    set_pool: Object = 0,
    set: Object = 0,
    /// What the set refers to
    bound: [2]Pointer = .{ 0, 0 },
    reach: shader.Reach,
    /// The most bytes of memory that has a number
    most_bound: usize,
    pipeline_layout: Object = 0,
    pipelines: [3]Object = @splat(0),
    name: []const u8,
    wave: u32,

    const staging_size = 1 << 22;

    /// Chooses a GPU.  `wish` is a part of its name.  Next is load().
    pub fn open(arena: Allocator, wish: ?[]const u8, problem: *nl.Problem) !*Vulkan {
        const v = try arena.create(Vulkan);
        const x = Instance.open(arena) catch |e| switch (e) {
            error.NoVulkan => return gpu.fail(arena, problem, "--mode gpu needs a graphics driver with Vulkan, and there is none here", .{}),
            else => |other| return other,
        };
        errdefer x.f.vkDestroyInstance(x.handle, null);
        const all = try listOf(arena, &x);
        const found = for (all) |*one| {
            if (wish) |word| {
                if (!isMeant(one, word)) continue;
            } else if (one.kind == .cpu) continue;
            if (!one.usable) return gpu.fail(arena, problem, "the driver of {s} is too old: it needs Vulkan 1.2 with buffer addresses and 8-bit and 16-bit storage", .{one.name});
            break one;
        } else return if (wish) |word|
            gpu.fail(arena, problem, "there is no GPU \"{s}\" here; tishtrya gpus shows them", .{word})
        else
            gpu.fail(arena, problem, "--mode gpu needs a GPU with a Vulkan driver, and there is none here", .{});
        const physical = x.devices[found.index];
        var properties: DeviceProperties = undefined;
        x.f.vkGetPhysicalDeviceProperties(physical, &properties);
        v.* = .{
            .arena = arena,
            .problem = problem,
            .x = x,
            .f = undefined,
            .physical = physical,
            .device = null,
            .has_budget = try x.has(arena, physical, "VK_EXT_memory_budget"),
            .kind = found.kind,
            .reach = if (found.vendor == 0x10de) .addresses else .numbers,
            .most_bound = properties.limits.storage_range,
            .name = found.name,
            .wave = try waveOf(arena, &x, physical, found.kind),
        };
        v.f = &v.x.f;
        try v.makeDevice();
        errdefer v.f.vkDestroyDevice(v.device, null);
        v.chooseMemory();
        return v;
    }

    pub fn close(v: *Vulkan) void {
        const f = v.f;
        _ = f.vkDeviceWaitIdle(v.device);
        for (v.pipelines) |p| f.vkDestroyPipeline(v.device, p, null);
        f.vkDestroyPipelineLayout(v.device, v.pipeline_layout, null);
        f.vkDestroyDescriptorPool(v.device, v.set_pool, null);
        f.vkDestroyDescriptorSetLayout(v.device, v.set_layout, null);
        for ([_]*Lane{ &v.work, &v.copies }) |lane| {
            for (lane.fences) |x| f.vkDestroyFence(v.device, x, null);
            f.vkDestroyCommandPool(v.device, lane.pool, null);
        }
        while (v.memories.pop()) |*m| v.drop(m);
        f.vkDestroyDevice(v.device, null);
        f.vkDestroyInstance(v.x.handle, null);
    }

    fn check(v: *const Vulkan, result: i32) !void {
        if (result >= 0) return;
        return gpu.fail(v.arena, v.problem, "{s} reports {s}", .{ v.name, switch (result) {
            -1 => "that the computer has no memory left",
            -2 => "that it has no memory left",
            -4 => "that it was reset, perhaps because it worked too long",
            -7, -8, -9 => "that it cannot do this",
            else => try std.fmt.allocPrint(v.arena, "Vulkan error {d}", .{result}),
        } });
    }

    /// About how many pieces run at the same time.
    fn waveOf(arena: Allocator, x: *const Instance, device: Handle, kind: Kind) !u32 {
        var amd: AmdCores = .{};
        var nvidia: NvidiaCores = .{};
        var p: Properties = .{};
        if (try x.has(arena, device, "VK_AMD_shader_core_properties")) {
            p.next = &amd;
        } else if (try x.has(arena, device, "VK_NV_shader_sm_builtins")) p.next = &nvidia;
        x.f.vkGetPhysicalDeviceProperties2(device, &p);
        const threads: u32 = if (amd.units != 0)
            // A quarter of what fits with few registers
            amd.engines * amd.arrays * amd.units * amd.simds * amd.waves * amd.wave_size / 4
        else if (nvidia.units != 0)
            nvidia.units * 256
        else switch (kind) {
            .discrete => 6144,
            .cpu => 256,
            else => 4096,
        };
        return std.math.clamp(threads / shader.group * shader.group, shader.group, gpu.most_pieces);
    }

    fn makeDevice(v: *Vulkan) !void {
        const f = v.f;
        var families: [32]Family = undefined;
        var count: u32 = families.len;
        f.vkGetPhysicalDeviceQueueFamilyProperties(v.physical, &count, &families);
        // Best is a queue only for computing: then the desktop does not wait for it.
        const graphics = 1;
        var work: ?u32 = null;
        for (families[0..count], 0..) |*q, i| if (q.flags & compute != 0 and (work == null or q.flags & graphics == 0 and families[work.?].flags & graphics != 0)) {
            work = @intCast(i);
        };
        v.work.family = work orelse return v.check(-9);
        // For copies, another family if possible, then another queue, then the same.
        v.copies.family = v.work.family;
        for (families[0..count], 0..) |*q, i| if (i != v.work.family and q.flags & (transfer | compute | graphics) != 0) {
            // Queues for video can copy too, but wait for the calculations.
            if (q.flags & (video_decode | video_encode | optical_flow) != 0) continue;
            // One that only copies is best.
            if (v.copies.family == v.work.family or q.flags & (compute | graphics) == 0) v.copies.family = @intCast(i);
        };
        const same = v.copies.family == v.work.family;
        const second: u32 = if (same and families[v.work.family].count > 1) 1 else 0;
        const priorities = [2]f32{ 1, 1 };
        const queues = [2]QueueInfo{
            .{ .family = v.work.family, .count = 1 + second, .priorities = &priorities },
            .{ .family = v.copies.family, .count = 1, .priorities = &priorities },
        };
        var small: Int8 = .{ .int8 = 1 };
        var addresses: Addresses = .{ .address = 1, .next = &small };
        var small16: Small16 = .{ .storage = 1, .next = &addresses };
        var small8: Small8 = .{ .storage = 1, .next = &small16 };
        var all: Features = .{ .next = &small8 };
        all.all[int16] = 1;
        const extension = [_][*:0]const u8{"VK_EXT_memory_budget"};
        try v.check(f.vkCreateDevice(v.physical, &.{
            .next = &all,
            .queue_count = if (same) 1 else 2,
            .queues = &queues,
            .extension_count = @intFromBool(v.has_budget),
            .extensions = &extension,
        }, null, &v.device));
        f.vkGetDeviceQueue(v.device, v.work.family, 0, &v.work.queue);
        f.vkGetDeviceQueue(v.device, v.copies.family, second, &v.copies.queue);
        v.families = .{ v.work.family, v.copies.family };
    }

    // Memory

    fn chooseMemory(v: *Vulkan) void {
        v.f.vkGetPhysicalDeviceMemoryProperties2(v.physical, &v.types);
        var largest: u64 = 0;
        for (v.types.types[0..v.types.type_count]) |t| if (t.flags & on_gpu != 0) {
            largest = @max(largest, v.types.heaps[t.heap].size);
        };
        // Some cards show only a small part of their memory to the computer.
        for (v.types.types[0..v.types.type_count]) |t| {
            const wanted = on_gpu | visible | coherent;
            if (t.flags & wanted != wanted or v.types.heaps[t.heap].size < largest / 2) continue;
            v.direct = true;
            if (t.flags & cached != 0) v.direct_reads = true;
        }
    }

    fn typeWith(v: *const Vulkan, allowed: u32, flags: u32) ?u32 {
        for (v.types.types[0..v.types.type_count], 0..) |t, i|
            if (allowed >> @intCast(i) & 1 != 0 and t.flags & flags == flags) return @intCast(i);
        return null;
    }

    /// The first of `kinds` that works.
    fn newMemory(v: *Vulkan, size: u64, kinds: []const u32) !Memory {
        const f = v.f;
        var m: Memory = .{ .buffer = 0, .memory = 0, .address = 0, .size = std.mem.alignForward(u64, @max(size, 8), 8), .host = null };
        const two = v.families[0] != v.families[1];
        try v.check(f.vkCreateBuffer(v.device, &.{ .size = m.size, .sharing = @intFromBool(two), .family_count = if (two) 2 else 0, .families = &v.families }, null, &m.buffer));
        errdefer f.vkDestroyBuffer(v.device, m.buffer, null);
        var need: Requirements = undefined;
        f.vkGetBufferMemoryRequirements(v.device, m.buffer, &need);
        var result: i32 = -2;
        for (kinds) |flags| {
            const index = v.typeWith(need.types, flags) orelse continue;
            result = f.vkAllocateMemory(v.device, &.{ .next = &AllocateFlags{}, .size = need.size, .index = index }, null, &m.memory);
            if (result < 0) continue;
            errdefer f.vkFreeMemory(v.device, m.memory, null);
            try v.check(f.vkBindBufferMemory(v.device, m.buffer, m.memory, 0));
            if (flags & visible != 0) try v.check(f.vkMapMemory(v.device, m.memory, 0, ~@as(u64, 0), 0, &m.host));
            m.address = f.vkGetBufferDeviceAddress(v.device, &.{ .buffer = m.buffer });
            try v.memories.append(v.arena, m);
            return m;
        }
        try v.check(result);
        unreachable;
    }

    fn drop(v: *const Vulkan, m: *const Memory) void {
        v.f.vkDestroyBuffer(v.device, m.buffer, null);
        v.f.vkFreeMemory(v.device, m.memory, null);
    }

    pub fn allocate(v: *Vulkan, size: usize) !Pointer {
        const all = [_]u32{ on_gpu | visible | coherent | cached, on_gpu | visible | coherent, on_gpu, 0 };
        return (try v.newMemory(size, if (v.direct_reads) &all else if (v.direct) all[1..] else all[2..])).address;
    }

    pub fn free(v: *Vulkan, p: Pointer) !void {
        for (v.memories.items, 0..) |*m, i| if (m.address == p) {
            v.drop(m);
            _ = v.memories.swapRemove(i);
            return;
        };
    }

    /// Memory of the computer to which the GPU can copy.  It goes away with this.
    pub fn hostMemory(v: *Vulkan, size: usize) ![]align(8) u8 {
        const m = try v.newMemory(size, &.{ visible | coherent | cached, visible | coherent });
        return @alignCast(m.host.?[0..size]);
    }
    /// A program that runs may never see a change in the memory of the computer: on NVIDIA it
    /// keeps a copy.  Its own memory is seen at once.
    pub fn flag(v: *Vulkan) ![*]align(8) u8 {
        const m = try v.newMemory(8, &.{ on_gpu | visible | coherent, visible | coherent });
        return @alignCast(m.host.?);
    }
    /// The address by which the GPU knows memory from hostMemory() or flag().
    pub fn addressOf(v: *const Vulkan, p: [*]const u8) Pointer {
        const m, const offset = v.hostAt(p).?;
        return m.address + offset;
    }
    fn hostAt(v: *const Vulkan, p: [*]const u8) ?struct { *const Memory, u64 } {
        for (v.memories.items) |*m| if (m.host) |host| {
            if (@intFromPtr(p) >= @intFromPtr(host) and @intFromPtr(p) < @intFromPtr(host) + m.size) return .{ m, @intFromPtr(p) - @intFromPtr(host) };
        };
        return null;
    }
    fn memoryAt(v: *const Vulkan, p: Pointer) *const Memory {
        for (v.memories.items) |*m| if (p >= m.address and p < m.address + m.size) return m;
        unreachable;
    }

    /// Bytes that are free on the GPU.
    pub fn freeMemory(v: *const Vulkan) !usize {
        var budget: Budget = .{};
        var p: MemoryProperties = .{ .next = if (v.has_budget) &budget else null };
        v.f.vkGetPhysicalDeviceMemoryProperties2(v.physical, &p);
        const t = v.typeWith(std.math.maxInt(u32), on_gpu) orelse 0;
        const heap = v.types.types[t].heap;
        const size = p.heaps[heap].size;
        const left = if (v.has_budget) budget.budget[heap] -| budget.usage[heap] else size / 2;
        // The memory of a GPU inside the processor belongs to everybody.
        return @intCast(if (v.kind == .discrete) left else @min(left, size / 4, 2 << 30));
    }

    // Commands

    fn begin(v: *Vulkan, lane: *Lane) !Handle {
        lane.turn = (lane.turn + 1) % Lane.ring;
        const fence = &lane.fences[lane.turn];
        try v.check(v.f.vkWaitForFences(v.device, 1, fence, 1, ~@as(u64, 0)));
        const c = lane.commands[lane.turn];
        try v.check(v.f.vkBeginCommandBuffer(c, &.{}));
        // After everything that came before.
        v.barrier(c);
        return c;
    }
    fn barrier(v: *const Vulkan, c: Handle) void {
        v.f.vkCmdPipelineBarrier(c, all_commands, all_commands, 0, 1, &.{ .from = any_write, .to = any_read | any_write }, 0, null, 0, null);
    }
    fn submit(v: *Vulkan, lane: *Lane, c: Handle) !void {
        v.f.vkCmdPipelineBarrier(c, all_commands, host_stage, 0, 1, &.{ .from = any_write, .to = host_read }, 0, null, 0, null);
        try v.check(v.f.vkEndCommandBuffer(c));
        const fence = &lane.fences[lane.turn];
        try v.check(v.f.vkResetFences(v.device, 1, fence));
        try v.check(v.f.vkQueueSubmit(lane.queue, 1, &.{ .commands = &c }, fence.*));
    }
    fn waitFor(v: *const Vulkan, lane: *const Lane) !void {
        // A fence also waits for everything that was given to the queue before.
        try v.check(v.f.vkWaitForFences(v.device, 1, &lane.fences[lane.turn], 1, ~@as(u64, 0)));
    }
    fn copyNow(v: *Vulkan, from: *const Memory, at: u64, to: *const Memory, to_at: u64, size: u64) !void {
        const c = try v.begin(&v.copies);
        v.f.vkCmdCopyBuffer(c, from.buffer, to.buffer, 1, &.{ .from = at, .to = to_at, .size = size });
        try v.submit(&v.copies, c);
        try v.waitFor(&v.copies);
    }

    pub fn upload(v: *Vulkan, to: Pointer, from: []const u8) !void {
        if (from.len == 0) return;
        const m = v.memoryAt(to).*;
        const start = to - m.address;
        if (m.host) |host| {
            @memcpy(host[start..][0..from.len], from);
            return;
        }
        var at: usize = 0;
        while (at < from.len) {
            const size = @min(staging_size, from.len - at);
            @memcpy(v.staging.host.?[0..size], from[at..][0..size]);
            try v.copyNow(&v.staging, 0, &m, start + at, size);
            at += size;
        }
    }

    pub fn download(v: *Vulkan, to: []u8, from: Pointer) !void {
        if (to.len == 0) return;
        const m = v.memoryAt(from).*;
        const start = from - m.address;
        if (v.direct_reads) if (m.host) |host| {
            @memcpy(to, host[start..][0..to.len]);
            return;
        };
        if (v.hostAt(to.ptr)) |x| {
            const memory = x[0].*;
            return v.copyNow(&m, start, &memory, x[1], to.len);
        }
        var at: usize = 0;
        while (at < to.len) {
            const size = @min(staging_size, to.len - at);
            try v.copyNow(&m, start + at, &v.staging, 0, size);
            @memcpy(to[at..][0..size], v.staging.host.?[0..size]);
            at += size;
        }
    }

    pub fn clear(v: *Vulkan, p: Pointer, size: usize) !void {
        const c = try v.begin(&v.work);
        v.fill(c, p, size);
        try v.submit(&v.work, c);
    }
    fn fill(v: *const Vulkan, c: Handle, p: Pointer, size: usize) void {
        const m = v.memoryAt(p);
        v.f.vkCmdFillBuffer(c, m.buffer, p - m.address, std.mem.alignForward(u64, size, 4), 0);
    }

    fn bind(v: *const Vulkan, c: Handle, kernel: usize, numbers: *const [shader.pushed]u32) void {
        v.f.vkCmdBindPipeline(c, 1, v.pipelines[kernel]);
        if (v.reach == .numbers) v.f.vkCmdBindDescriptorSets(c, 1, v.pipeline_layout, 0, 1, &v.set, 0, null);
        v.f.vkCmdPushConstants(c, v.pipeline_layout, compute_stage, 0, 4 * shader.pushed, numbers);
    }
    fn numbersWith(v: *const Vulkan, more: [shader.pushed - 2]u32) [shader.pushed]u32 {
        return [2]u32{ @truncate(v.table.address), @truncate(v.table.address >> 32) } ++ more;
    }
    fn groups(threads: usize) u32 {
        return @intCast((threads + shader.group - 1) / shader.group);
    }

    /// Runs all pieces of a job, and then compares them.
    pub fn launch(v: *Vulkan, job: *const Job) !void {
        const f = v.f;
        if (v.reach == .numbers and (v.bound[0] != job.values or v.bound[1] != job.pending)) {
            try v.wait();
            v.bound = .{ job.values, job.pending };
            const buffers = [2]Bound{ .{ .buffer = v.memoryAt(job.values).buffer }, .{ .buffer = v.memoryAt(job.pending).buffer } };
            var writes: [shader.bound]Write = undefined;
            for (&writes, 0..) |*to, i| to.* = .{ .set = v.set, .first = @intCast(i), .buffers = &buffers[i / 3] };
            f.vkUpdateDescriptorSets(v.device, writes.len, &writes, 0, null);
        }
        const c = try v.begin(&v.work);
        f.vkCmdUpdateBuffer(c, v.table.buffer, 0, @sizeOf(Job), job);
        v.fill(c, job.stop, 4);
        v.barrier(c);
        const numbers = v.numbersWith(@splat(0));
        v.bind(c, 0, &numbers);
        // In parts, so that a desktop on the same GPU gets its turn between them.
        const all = groups(job.count);
        const part = groups(v.wave);
        var at: u32 = 0;
        while (at < all) : (at += part) f.vkCmdDispatchBase(c, at, 0, 0, @min(part, all - at), 1, 1);
        v.barrier(c);
        v.bind(c, 1, &numbers);
        f.vkCmdDispatchBase(c, 0, 0, 0, all, 1, 1);
        try v.submit(&v.work, c);
    }

    pub fn copy(v: *Vulkan, job: *const Job, threads: usize, x: gpu.Copy) !void {
        const c = try v.begin(&v.work);
        v.f.vkCmdUpdateBuffer(c, v.table.buffer, 0, @sizeOf(Job), job);
        v.barrier(c);
        const count = groups(threads);
        v.bind(c, 2, &v.numbersWith(.{ x.first, x.step, x.last, x.pieces, @intFromBool(x.starts), count * shader.group }));
        v.f.vkCmdDispatchBase(c, 0, 0, 0, count, 1, 1);
        try v.submit(&v.work, c);
    }

    pub fn wait(v: *Vulkan) !void {
        try v.waitFor(&v.work);
    }
    pub fn finished(v: *Vulkan) !bool {
        const result = v.f.vkGetFenceStatus(v.device, v.work.fences[v.work.turn]);
        try v.check(result);
        return result == 0;
    }

    // Programs

    /// Takes the program from shader.zig, written for `reach`.
    pub fn load(v: *Vulkan, io: std.Io, cache: []const u8, quiet: bool, code: []const u8) !void {
        const f = v.f;
        const arena = v.arena;
        const cwd = std.Io.Dir.cwd();
        var p: DeviceProperties = undefined;
        f.vkGetPhysicalDeviceProperties(v.physical, &p);
        var hash: std.crypto.hash.sha2.Sha256 = .init(.{});
        hash.update(code);
        hash.update(&p.uuid);
        const folder = try std.fmt.allocPrint(arena, "{s}/{x}", .{ cache, hash.finalResult()[0..16] });
        const path = try std.fmt.allocPrint(arena, "{s}/design.vulkan", .{folder});
        const old: ?[]const u8 = cwd.readFileAlloc(io, path, arena, .limited(1 << 30)) catch null;

        var pipeline_cache: Object = 0;
        try v.check(f.vkCreatePipelineCache(v.device, &.{ .size = if (old) |x| x.len else 0, .data = if (old) |x| x.ptr else null }, null, &pipeline_cache));
        defer f.vkDestroyPipelineCache(v.device, pipeline_cache, null);
        var module: Object = 0;
        try v.check(f.vkCreateShaderModule(v.device, &.{ .size = code.len, .code = @ptrCast(@alignCast(code.ptr)) }, null, &module));
        defer f.vkDestroyShaderModule(v.device, module, null);
        var bindings: [shader.bound]Binding = undefined;
        for (&bindings, 0..) |*to, i| to.* = .{ .number = @intCast(i) };
        try v.check(f.vkCreateDescriptorSetLayout(v.device, &.{ .count = bindings.len, .bindings = &bindings }, null, &v.set_layout));
        try v.check(f.vkCreateDescriptorPool(v.device, &.{ .sizes = &.{ .count = bindings.len } }, null, &v.set_pool));
        try v.check(f.vkAllocateDescriptorSets(v.device, &.{ .pool = v.set_pool, .layouts = &v.set_layout }, &v.set));
        try v.check(f.vkCreatePipelineLayout(v.device, &.{ .sets = &v.set_layout, .ranges = &.{ .size = 4 * shader.pushed } }, null, &v.pipeline_layout));
        var infos: [3]PipelineInfo = undefined;
        for (&infos, [_][*:0]const u8{ "runPieces", "comparePieces", "copyPieces" }) |*to, name| to.* = .{ .stage = .{ .module = module, .name = name }, .layout = v.pipeline_layout };
        const start = std.Io.Clock.awake.now(io);
        try v.check(f.vkCreateComputePipelines(v.device, pipeline_cache, infos.len, &infos, null, &v.pipelines));
        const seconds = @as(f64, @floatFromInt(start.untilNow(io, .awake).toNanoseconds())) / 1e9;
        for ([_]*Lane{ &v.work, &v.copies }) |lane| {
            try v.check(v.f.vkCreateCommandPool(v.device, &.{ .family = lane.family }, null, &lane.pool));
            for (&lane.commands, &lane.fences) |*c, *fence| {
                try v.check(v.f.vkAllocateCommandBuffers(v.device, &.{ .pool = lane.pool }, c));
                try v.check(v.f.vkCreateFence(v.device, &.{}, null, fence));
            }
        }
        v.staging = try v.newMemory(staging_size, &.{ visible | coherent | cached, visible | coherent });
        v.table = try v.newMemory(@sizeOf(Job), &.{ on_gpu, 0 });
        if (old != null) return;
        if (!quiet) std.debug.print("design compiled for {s} in {d:.1} s\n", .{ v.name, seconds });
        // Without it everything works, but the next start takes as long again.
        var size: usize = 0;
        if (f.vkGetPipelineCacheData(v.device, pipeline_cache, &size, null) != 0) return;
        const data = try arena.alloc(u8, size);
        if (f.vkGetPipelineCacheData(v.device, pipeline_cache, &size, data.ptr) != 0) return;
        cwd.createDirPath(io, folder) catch return;
        compile.writeWhole(io, arena, try std.fmt.allocPrint(arena, "{s}/design.spv", .{folder}), code) catch {};
        compile.writeWhole(io, arena, path, data[0..size]) catch {};
    }
};
