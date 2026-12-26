// Build: zig build -Doptimize=ReleaseFast     (binary in zig-out/bin/tishtrya)
// Test:  zig build test
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const root = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true, // for loading compiled designs
    });
    b.installArtifact(b.addExecutable(.{ .name = "tishtrya", .root_module = root }));

    // For the window in app/
    _ = b.addModule("tishtrya", .{
        .root_source_file = b.path("src/library.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    const tests = b.addTest(.{ .root_module = root });
    b.step("test", "Run the unit tests").dependOn(&b.addRunArtifact(tests).step);
}
