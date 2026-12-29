// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Makes the files that people download: the command line program and the window
//! separately, for every system.
//!
//!     zig run release/package.zig -- FOLDER [cli|window] [SYSTEM...]
//!
//!     SYSTEM             command line        window
//!     x86_64-linux       .deb  .tar.gz       .deb  .AppImage
//!     aarch64-linux      .deb  .tar.gz       .deb  .AppImage
//!     x86_64-windows     .zip                .zip, and both in -setup.exe and -setup-light.exe
//!     aarch64-windows    .zip                .zip
//!     x86_64-macos       .tar.gz             .zip, only on such a Mac
//!     aarch64-macos      .tar.gz             .zip, only on such a Mac
//!
//! Without names it makes all that this computer can.  Everything is built with ReleaseSafe:
//! it is nearly as fast, and a mistake stops the program with a message instead of a crash.
//!
//! Needs on Linux: tar, zip, dpkg-deb, mksquashfs.  An AppImage begins with a small program
//! of the AppImage project; RUNTIMES is the folder with runtime-x86_64 and runtime-aarch64
//! from https://github.com/AppImage/type2-runtime/releases.  Without it there are none.
//! The installer for Windows needs makensis (NSIS), and TOOLS, the folder tools/ that
//! release/tools.zig makes.  Without it there is none.
//!
//! It compiles up to five programs at the same time, and then packs them one by one.
//!
//! made-from.txt has the commit, for .github/workflows/release.yml.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Dir = Io.Dir;

const Os = enum { linux, windows, macos };
const Target = struct {
    os: Os,
    arch: []const u8,

    /// The oldest glibc is the one of Debian 11 and Ubuntu 20.04.
    fn triple(t: Target, p: *Packer) ![]const u8 {
        return p.print("{s}-{s}{s}", .{
            t.arch, @tagName(t.os),
            switch (t.os) {
                .linux => "-gnu.2.31",
                // Version 1803.  For an older one Zig leaves out the sockets that the window and
                // the command line use to reach each other.
                .windows => ".win10_rs4-gnu",
                .macos => "",
            },
        });
    }
    fn debian(t: Target) []const u8 {
        return if (std.mem.eql(u8, t.arch, "x86_64")) "amd64" else "arm64";
    }
    fn isHere(t: Target) bool {
        return std.mem.eql(u8, t.arch, @tagName(builtin.cpu.arch)) and std.mem.eql(u8, @tagName(t.os), @tagName(builtin.os.tag));
    }
};
const all = [_]Target{
    .{ .os = .linux, .arch = "x86_64" },   .{ .os = .linux, .arch = "aarch64" },
    .{ .os = .windows, .arch = "x86_64" }, .{ .os = .windows, .arch = "aarch64" },
    .{ .os = .macos, .arch = "x86_64" },   .{ .os = .macos, .arch = "aarch64" },
};
const Kind = enum { cli, window };
const Job = struct {
    kind: Kind,
    target: Target,

    fn program(j: Job) []const u8 {
        return switch (j.kind) {
            .cli => "tishtrya",
            .window => "tishtrya-window",
        };
    }
    fn work(j: Job, p: *Packer) ![]const u8 {
        return p.print("{s}/work/{s}-{s}-{s}", .{ p.out, j.program(), j.target.arch, @tagName(j.target.os) });
    }
};
/// The compiler uses mostly one processor and up to 2 GB for each program.
const most_at_once = 5;

const summary = "Virtual FPGA board: write VHDL and see it run";
const page = "https://github.com/Alireza-Sobhdoost/Tishtrya";

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 2) {
        std.debug.print("usage: zig run release/package.zig -- FOLDER [cli|window] [SYSTEM...]\n", .{});
        return 2;
    }
    const zon = try Dir.cwd().readFileAlloc(init.io, "build.zig.zon", arena, .limited(1 << 16));
    const before = ".version = \"";
    const at = (std.mem.indexOf(u8, zon, before) orelse return error.NoVersion) + before.len;
    var p: Packer = .{
        .io = init.io,
        .arena = arena,
        .version = zon[at..std.mem.indexOfScalarPos(u8, zon, at, '"').?],
        .out = try std.fs.path.resolve(arena, &.{ try std.process.currentPathAlloc(init.io, arena), args[1] }),
        .zig = init.environ_map.get("ZIG") orelse "zig",
        .runtimes = init.environ_map.get("RUNTIMES"),
        .tools = init.environ_map.get("TOOLS"),
    };
    var kinds: std.EnumSet(Kind) = .empty;
    var wanted: std.ArrayList(Target) = .empty;
    for (args[2..]) |a| {
        if (std.meta.stringToEnum(Kind, a)) |k| {
            kinds.insert(k);
            continue;
        }
        for (all) |t| {
            if (std.mem.eql(u8, a, try p.print("{s}-{s}", .{ t.arch, @tagName(t.os) }))) break try wanted.append(arena, t);
        } else {
            std.debug.print("{s} is not a system; see the top of release/package.zig\n", .{a});
            return 2;
        }
    }
    if (kinds.count() == 0) kinds = .full;
    const chosen = wanted.items.len != 0;
    if (!chosen) try wanted.appendSlice(arena, &all);

    try Dir.cwd().createDirPath(p.io, p.out);
    defer Dir.cwd().deleteTree(p.io, p.print("{s}/work", .{p.out}) catch unreachable) catch {};
    // The window first: it takes the longest.
    var jobs: std.ArrayList(Job) = .empty;
    for ([_]Kind{ .window, .cli }) |kind| if (kinds.contains(kind)) for (wanted.items) |t| {
        // SDL needs files of Apple that only a Mac may have.
        if (kind == .window and t.os == .macos and !t.isHere()) {
            if (chosen) return error.NeedsSuchAMac;
            continue;
        }
        try jobs.append(arena, .{ .kind = kind, .target = t });
    };
    try p.build(jobs.items);
    for (jobs.items) |job| try p.package(job);
    // For a release: the workflow takes these files only if they are from the same commit.
    if (!chosen and kinds.count() == 2) try p.sayFrom();
    if (kinds.count() == 2) for (wanted.items) |t| if (t.os == .windows and std.mem.eql(u8, t.arch, "x86_64")) try p.setup(t);
    return 0;
}

const Packer = struct {
    io: Io,
    arena: std.mem.Allocator,
    version: []const u8,
    out: []const u8,
    zig: []const u8,
    runtimes: ?[]const u8,
    tools: ?[]const u8,

    fn print(p: *Packer, comptime fmt: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(p.arena, fmt, args);
    }

    fn start(p: *Packer, folder: []const u8, argv: []const []const u8) !void {
        var child = try std.process.spawn(p.io, .{ .argv = argv, .cwd = .{ .path = folder }, .stdin = .ignore });
        const term = try child.wait(p.io);
        if (term != .exited or term.exited != 0) {
            std.debug.print("failed: {s}\n", .{try std.mem.join(p.arena, " ", argv)});
            return error.ProgramFailed;
        }
    }

    /// Copies a file and says who may do what with it, whatever the umask here is.
    fn put(p: *Packer, from: []const u8, to: []const u8, mode: u32) !void {
        const cwd = Dir.cwd();
        try cwd.createDirPath(p.io, std.fs.path.dirname(to).?);
        try cwd.copyFile(from, cwd, to, p.io, .{});
        if (Io.File.Permissions.has_executable_bit) try cwd.setFilePermissions(p.io, to, .fromMode(@intCast(mode)), .{});
    }
    fn write(p: *Packer, to: []const u8, text: []const u8) !void {
        const cwd = Dir.cwd();
        try cwd.createDirPath(p.io, std.fs.path.dirname(to).?);
        try cwd.writeFile(p.io, .{ .sub_path = to, .data = text });
        if (Io.File.Permissions.has_executable_bit) try cwd.setFilePermissions(p.io, to, .fromMode(0o644), .{});
    }

    /// Compiles all programs, some at the same time.
    fn build(p: *Packer, jobs: []const Job) !void {
        const at_once = @min(most_at_once, std.Thread.getCpuCount() catch 1);
        const children = try p.arena.alloc(std.process.Child, jobs.len);
        var started: usize = 0;
        var ended: usize = 0;
        // After a mistake the others need not go on.
        errdefer for (children[ended..started]) |*child| child.kill(p.io);
        while (ended < jobs.len) {
            while (started < jobs.len and started - ended < at_once) : (started += 1)
                children[started] = try p.compile(jobs[started]);
            const term = try children[ended].wait(p.io);
            const job = jobs[ended];
            ended += 1;
            if (term != .exited or term.exited != 0) {
                std.debug.print("failed: {s}, {s}-{s}\n", .{ job.program(), job.target.arch, @tagName(job.target.os) });
                return error.ProgramFailed;
            }
        }
    }

    fn compile(p: *Packer, job: Job) !std.process.Child {
        const t = job.target;
        const work = try job.work(p);
        try Dir.cwd().deleteTree(p.io, work);
        const folder = switch (job.kind) {
            .cli => ".",
            .window => "app",
        };
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.appendSlice(p.arena, &.{ p.zig, "build", "-Doptimize=ReleaseSafe", "--prefix", try p.print("{s}/built", .{work}) });
        // With a target Zig does not look for the files of Apple.
        if (!(job.kind == .window and t.os == .macos)) try argv.append(p.arena, try p.print("-Dtarget={s}", .{try t.triple(p)}))
        // The computer that builds may have a newer processor than the ones that run it.
        else try argv.append(p.arena, "-Dcpu=baseline");
        std.debug.print("{s} {s}, {s}-{s}\n", .{ job.program(), p.version, t.arch, @tagName(t.os) });
        return std.process.spawn(p.io, .{ .argv = argv.items, .cwd = .{ .path = folder }, .stdin = .ignore });
    }

    /// Packs what build() compiled.
    fn package(p: *Packer, job: Job) !void {
        const kind = job.kind;
        const t = job.target;
        const program = job.program();
        const work = try job.work(p);
        const exe = try p.print("{s}/built/bin/{s}{s}", .{ work, program, if (t.os == .windows) ".exe" else "" });
        const name = try p.print("{s}-{s}-{s}-{s}", .{ program, p.version, @tagName(t.os), t.arch });
        if (kind == .window and t.os == .macos) return p.macApp(work, exe, name);
        if (t.os == .linux) try p.deb(work, exe, program, kind, t);
        if (kind == .window and t.os == .linux) return p.appImage(work, exe, name, t);
        try p.archive(work, exe, name, t);
    }

    /// One folder with the program and what it comes with
    fn archive(p: *Packer, work: []const u8, exe: []const u8, name: []const u8, t: Target) !void {
        const inside = try p.print("{s}/{s}", .{ work, name });
        try p.put(exe, try p.print("{s}/{s}", .{ inside, std.fs.path.basename(exe) }), 0o755);
        try p.put("LICENSE", try p.print("{s}/LICENSE.txt", .{inside}), 0o644);
        try p.put("release/licenses.txt", try p.print("{s}/licenses.txt", .{inside}), 0o644);
        try p.put("doc/usage.md", try p.print("{s}/usage.md", .{inside}), 0o644);
        if (t.os == .windows) {
            const file = try p.print("{s}/{s}.zip", .{ p.out, name });
            Dir.cwd().deleteFile(p.io, file) catch {};
            try p.start(work, &.{ "zip", "-qrX9", file, name });
        } else try p.start(work, &.{ "tar", "--sort=name", "--owner=0", "--group=0", "--numeric-owner", "--mode=go-w", "-czf", try p.print("{s}/{s}.tar.gz", .{ p.out, name }), name });
    }

    /// What goes into /usr, in a .deb and in an AppImage
    fn intoUsr(p: *Packer, usr: []const u8, exe: []const u8, program: []const u8, kind: Kind) !void {
        try p.put(exe, try p.print("{s}/bin/{s}", .{ usr, program }), 0o755);
        const text = try p.print("Tishtrya\n{s}\n\n{s}\n\n{s}", .{
            page,
            try Dir.cwd().readFileAlloc(p.io, "LICENSE", p.arena, .limited(1 << 20)),
            try Dir.cwd().readFileAlloc(p.io, "release/licenses.txt", p.arena, .limited(1 << 20)),
        });
        try p.write(try p.print("{s}/share/doc/{s}/copyright", .{ usr, program }), text);
        if (kind != .window) return;
        try p.put("release/tishtrya.desktop", try p.print("{s}/share/applications/tishtrya.desktop", .{usr}), 0o644);
        try p.put("assets/logo.png", try p.print("{s}/share/icons/hicolor/384x384/apps/tishtrya.png", .{usr}), 0o644);
        try p.put("assets/logo.svg", try p.print("{s}/share/icons/hicolor/scalable/apps/tishtrya.svg", .{usr}), 0o644);
    }

    fn deb(p: *Packer, work: []const u8, exe: []const u8, program: []const u8, kind: Kind, t: Target) !void {
        const root = try p.print("{s}/deb", .{work});
        try p.intoUsr(try p.print("{s}/usr", .{root}), exe, program, kind);
        const size = (try Dir.cwd().statFile(p.io, exe, .{})).size / 1024 + 200;
        try p.write(try p.print("{s}/DEBIAN/control", .{root}), try p.print(
            \\Package: {s}
            \\Version: {s}
            \\Architecture: {s}
            \\Maintainer: Tishtrya <noreply@github.com>
            \\Installed-Size: {d}
            \\Depends: libc6 (>= 2.31)
            \\Recommends: libvulkan1, {s}
            \\Suggests: ghdl, yosys
            \\Section: electronics
            \\Priority: optional
            \\Homepage: {s}
            \\Description: {s}
            \\ {s}
            \\ .
            \\ To read VHDL it needs GHDL and Yosys. For full speed on the processor it also
            \\ needs the Zig compiler, version {s}.
            \\
        , .{
            program,                                             p.version, t.debian(),                                                  size,
            if (kind == .cli) "tishtrya-window" else "tishtrya", page,      if (kind == .cli) summary ++ " (command line)" else summary, if (kind == .cli) "The command line, and the MCP server for AI agents. It works with or without the window." else "The window: screen, buttons, waveforms and advice.",
            builtin.zig_version_string,
        }));
        // Also right if a folder came from a strict umask.
        try p.start(work, &.{ "chmod", "-R", "u=rwX,go=rX", "deb" });
        try p.start(work, &.{ "dpkg-deb", "--root-owner-group", "-Zxz", "--build", "deb", try p.print("{s}/{s}_{s}_{s}.deb", .{ p.out, program, p.version, t.debian() }) });
    }

    fn appImage(p: *Packer, work: []const u8, exe: []const u8, name: []const u8, t: Target) !void {
        const runtimes = p.runtimes orelse return std.debug.print("no AppImage: RUNTIMES is not set\n", .{});
        const cwd = Dir.cwd();
        const root = try p.print("{s}/AppDir", .{work});
        try p.intoUsr(try p.print("{s}/usr", .{root}), exe, "tishtrya-window", .window);
        try p.put("release/tishtrya.desktop", try p.print("{s}/tishtrya.desktop", .{root}), 0o644);
        try p.put("assets/logo.png", try p.print("{s}/tishtrya.png", .{root}), 0o644);
        try cwd.symLink(p.io, "tishtrya.png", try p.print("{s}/.DirIcon", .{root}), .{});
        try cwd.symLink(p.io, "usr/bin/tishtrya-window", try p.print("{s}/AppRun", .{root}), .{});
        try p.start(work, &.{ "mksquashfs", "AppDir", "files", "-root-owned", "-noappend", "-comp", "zstd", "-quiet", "-no-progress" });
        const head = try cwd.readFileAlloc(p.io, try p.print("{s}/runtime-{s}", .{ runtimes, t.arch }), p.arena, .limited(1 << 26));
        const files = try cwd.readFileAlloc(p.io, try p.print("{s}/files", .{work}), p.arena, .limited(1 << 30));
        const to = try p.print("{s}/{s}.AppImage", .{ p.out, name });
        try cwd.writeFile(p.io, .{ .sub_path = to, .data = try std.mem.concat(p.arena, u8, &.{ head, files }) });
        if (Io.File.Permissions.has_executable_bit) try cwd.setFilePermissions(p.io, to, .fromMode(0o755), .{});
    }

    /// Writes made-from.txt, unless something here is not committed.
    fn sayFrom(p: *Packer) !void {
        const file = try p.print("{s}/made-from.txt", .{p.out});
        Dir.cwd().deleteFile(p.io, file) catch {};
        const changes = try std.process.run(p.arena, p.io, .{ .argv = &.{ "git", "status", "--porcelain", "--untracked-files=no" } });
        const commit = try std.process.run(p.arena, p.io, .{ .argv = &.{ "git", "rev-parse", "HEAD" } });
        if (changes.term != .exited or changes.term.exited != 0 or commit.term != .exited or commit.term.exited != 0 or changes.stdout.len != 0)
            return std.debug.print("no made-from.txt: there are changes without a commit\n", .{});
        try Dir.cwd().writeFile(p.io, .{ .sub_path = file, .data = commit.stdout });
    }

    /// Both programs in one installer, with all they need and without.  After package() made them.
    fn setup(p: *Packer, t: Target) !void {
        const tools = p.tools orelse return std.debug.print("no installer for Windows: TOOLS is not set\n", .{});
        const built = try p.print("{s}/work/setup", .{p.out});
        for ([_][]const u8{ "tishtrya", "tishtrya-window" }) |x|
            try p.put(try p.print("{s}/work/{s}-{s}-windows/built/bin/{s}.exe", .{ p.out, x, t.arch, x }), try p.print("{s}/{s}.exe", .{ built, x }), 0o755);
        try p.start(".", &.{ p.zig, "build-exe", "release/path.zig", "-OReleaseSmall", "-fstrip", "-target", try t.triple(p), try p.print("-femit-bin={s}/path.exe", .{built}) });
        // Next to the installer, as the GPL of GHDL asks.
        const beside = std.fs.path.dirname(tools) orelse ".";
        var folder = try Dir.cwd().openDir(p.io, beside, .{ .iterate = true });
        defer folder.close(p.io);
        var each = folder.iterate();
        var found = false;
        while (try each.next(p.io)) |x| if (std.mem.startsWith(u8, x.name, "ghdl-source-")) {
            found = true;
            try p.put(try p.print("{s}/{s}", .{ beside, x.name }), try p.print("{s}/{s}", .{ p.out, x.name }), 0o644);
        };
        if (!found) return error.NoSourceOfGhdl;
        const packed_tools = try std.fs.path.resolve(p.arena, &.{ try std.process.currentPathAlloc(p.io, p.arena), tools });
        for ([_][]const u8{ "setup", "setup-light" }, 0..) |name, light| {
            var argv: std.ArrayList([]const u8) = .empty;
            try argv.appendSlice(p.arena, &.{ "makensis", "-V2", try p.print("-DVERSION={s}", .{p.version}), try p.print("-DBUILT={s}", .{built}) });
            if (light == 0) try argv.append(p.arena, try p.print("-DTOOLS={s}", .{packed_tools}));
            try argv.appendSlice(p.arena, &.{ try p.print("-DOUT={s}/tishtrya-{s}-windows-{s}-{s}.exe", .{ p.out, p.version, t.arch, name }), "release/setup.nsi" });
            try p.start(".", argv.items);
        }
    }

    fn macApp(p: *Packer, work: []const u8, exe: []const u8, name: []const u8) !void {
        const contents = try p.print("{s}/Tishtrya.app/Contents", .{work});
        try p.put(exe, try p.print("{s}/MacOS/tishtrya-window", .{contents}), 0o755);
        try p.put("assets/tishtrya.icns", try p.print("{s}/Resources/tishtrya.icns", .{contents}), 0o644);
        try p.put("LICENSE", try p.print("{s}/Resources/LICENSE.txt", .{contents}), 0o644);
        try p.put("release/licenses.txt", try p.print("{s}/Resources/licenses.txt", .{contents}), 0o644);
        const facts = try Dir.cwd().readFileAlloc(p.io, "release/Info.plist", p.arena, .limited(1 << 16));
        try p.write(try p.print("{s}/Info.plist", .{contents}), try std.mem.replaceOwned(u8, p.arena, facts, "VERSION", p.version));
        // Signed by nobody.  Without even that, Macs with Apple's processors refuse it.
        try p.start(work, &.{ "codesign", "--force", "--sign", "-", "Tishtrya.app" });
        try p.start(work, &.{ "ditto", "-c", "-k", "--keepParent", "Tishtrya.app", try p.print("{s}/{s}.zip", .{ p.out, name }) });
    }
};
