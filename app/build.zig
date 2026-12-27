// The window of Tishtrya.  It is a package of its own, because SDL3 and DVUI are
// large: the command line program in the folder above builds without them.
//
// Build: zig build -Doptimize=ReleaseFast     (binary in zig-out/bin/tishtrya-window)
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const threads = b.option(bool, "check-threads", "Report data races between threads (slow)");
    const dvui = b.dependency("dvui", .{
        .target = target,
        .optimize = optimize,
        .backend = .sdl3,
        .@"tree-sitter" = false,
        .@"tiny-file-dialogs" = false,
    });
    const tishtrya = b.dependency("tishtrya", .{ .target = target, .optimize = optimize, .@"check-threads" = threads orelse false });
    const root = b.createModule(.{
        .root_source_file = b.path("src/window.zig"),
        .target = target,
        .optimize = optimize,
        .sanitize_thread = threads,
        .imports = &.{
            .{ .name = "dvui", .module = dvui.module("dvui_sdl3") },
            .{ .name = "sdl-backend", .module = dvui.module("sdl3") },
            .{ .name = "tishtrya", .module = tishtrya.module("tishtrya") },
        },
    });
    for ([_][2][]const u8{
        .{ "logo", "../assets/logo.png" },
        .{ "figure_dark", "../assets/tishtrya-dark.png" },
        .{ "figure_light", "../assets/tishtrya-light.png" },
        .{ "fira_sans", "../assets/fonts/FiraSans-Regular.ttf" },
        .{ "fira_sans_bold", "../assets/fonts/FiraSans-SemiBold.ttf" },
        .{ "fira_mono", "../assets/fonts/FiraMono-Regular.ttf" },
    }) |x| root.addAnonymousImport(x[0], .{ .root_source_file = b.path(x[1]) });
    b.installArtifact(b.addExecutable(.{ .name = "tishtrya-window", .root_module = root }));

    // Clicks through the window without showing it, see src/check.zig.
    const check = b.createModule(.{ .root_source_file = b.path("src/check.zig"), .target = target, .optimize = optimize, .sanitize_thread = threads });
    check.import_table = root.import_table;
    b.step("check", "Build the program that tests the window").dependOn(
        &b.addInstallArtifact(b.addExecutable(.{ .name = "check", .root_module = check }), .{}).step,
    );

    const tests = b.addTest(.{ .root_module = root });
    b.step("test", "Run the unit tests").dependOn(&b.addRunArtifact(tests).step);
}
