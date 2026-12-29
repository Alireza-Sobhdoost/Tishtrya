// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0

// Build: zig build -Doptimize=ReleaseFast     (binary in zig-out/bin/tishtrya)
// Test:  zig build test
const std = @import("std");
const version = @import("build.zig.zon").version;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const threads = b.option(bool, "check-threads", "Report data races between threads (slow)");
    const root = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .sanitize_thread = threads,
        .link_libc = true, // for loading compiled designs
    });
    b.installArtifact(b.addExecutable(.{ .name = "tishtrya", .root_module = root }));

    // For the window in app/
    const library = b.addModule("tishtrya", .{
        .root_source_file = b.path("src/library.zig"),
        .target = target,
        .optimize = optimize,
        .sanitize_thread = threads,
        .link_libc = true,
    });

    const facts = b.addOptions();
    // tests/update.sh needs an old one.
    const said = b.option([]const u8, "say-version", "Call itself so, for a test") orelse version;
    facts.addOption([:0]const u8, "version", b.graph.arena.dupeZ(u8, said) catch @panic("out of memory"));
    for ([_]*std.Build.Module{ root, library }) |m| m.addOptions("facts", facts);

    // Files that the program carries inside itself, so that it works from any folder.
    for ([_]*std.Build.Module{ root, library }) |m| {
        for ([_][]const u8{"boards/de0-cv.zon"}) |path|
            m.addAnonymousImport(path, .{ .root_source_file = b.path(path) });
    }

    for ([_][]const u8{ "tishtrya/SKILL.md", "tishtrya-debug/SKILL.md", "vhdl-for-boards/SKILL.md", "vhdl-for-boards/references/vga.md" }) |path|
        root.addAnonymousImport(b.fmt("skills/{s}", .{path}), .{ .root_source_file = b.path(b.fmt("skills/{s}", .{path})) });

    const tests = b.addTest(.{ .root_module = root });
    b.step("test", "Run the unit tests").dependOn(&b.addRunArtifact(tests).step);
}
