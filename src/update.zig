// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! `tishtrya update`: asks GitHub for the newest release, and puts it in the place of the
//! programs that are here.  The window and the tool `update` of mcp.zig use the same.
//!
//!   GitHub ──what is the newest?──► look() ──► only what is old here ──► install()
//!
//! GitHub is only asked when a person or an agent wants to know, and once a day by the window,
//! see daily(), unless the settings say no.  A download only counts if
//! it has the SHA-256 that GitHub says and starts on this computer; before that, nothing of
//! the old programs changes.
//!
//! How a program is replaced depends on how it came here: a file or an AppImage by another
//! file, Tishtrya.app by another folder, a Debian package by apt, which asks for the
//! password.  What somebody built from source is theirs, and stays.
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Environ = std.process.Environ.Map;
const Dir = std.Io.Dir;
const nl = @import("netlist.zig");
const project = @import("project.zig");
const system = @import("system.zig");
const tools = @import("tools.zig");
const fail = project.fail;

pub const usage =
    \\       tishtrya update [--check]
    \\
    \\Look on GitHub for a newer Tishtrya and install it, also the window if it is here.  With
    \\--check only look.
    \\
;

const address = "https://api.github.com/repos/Alireza-Sobhdoost/Tishtrya/releases/latest";
const os = builtin.os.tag;
const arch = @tagName(builtin.cpu.arch);

const Asset = struct { name: []const u8, browser_download_url: []const u8, digest: ?[]const u8 = null };
const Release = struct { tag_name: []const u8, html_url: []const u8 = "", assets: []const Asset = &.{} };

pub const Kind = enum {
    cli,
    window,

    fn program(k: Kind) []const u8 {
        return if (k == .cli) "tishtrya" else "tishtrya-window";
    }
};
const Way = enum { file, image, app, deb, source };
const Part = struct {
    kind: Kind,
    way: Way,
    /// The file, or the folder Tishtrya.app
    path: []const u8,
    /// Where the new one waits, on the same disk
    waits: []const u8 = "",
    ready: []const u8 = "",
};

pub const Found = struct {
    /// Such as 0.1.3
    newest: []const u8,
    /// The page with what is new
    page: []const u8,
    /// Programs here that are older and can be replaced
    old: []Part,
    /// This one is older, but was built from source.
    source: bool,
    assets: []const Asset,
};

pub const Updater = struct {
    io: std.Io,
    arena: Allocator,
    environ: *const Environ,
    /// The program that asks
    self: Kind,
    /// apt may ask for the password there.
    terminal: bool = false,
    /// Nobody waits for the answer, so give up soon.
    quiet: bool = false,
    problem: *nl.Problem,

    fn print(u: *Updater, comptime fmt: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(u.arena, fmt, args);
    }
    fn wrong(u: *Updater, comptime fmt: []const u8, args: anytype) error{ OutOfMemory, BadNetlist } {
        return fail(u.arena, u.problem, fmt, args);
    }

    const Answer = struct { release: Release, newest: []const u8, version: std.SemanticVersion };

    fn ask(u: *Updater) !Answer {
        const folder = try u.ownFolder();
        defer Dir.cwd().deleteTree(u.io, folder) catch {};
        const file = try std.fs.path.join(u.arena, &.{ folder, "release.json" });
        // For tests: another place that answers like GitHub.
        try u.fetch(u.environ.get("TISHTRYA_UPDATES") orelse address, file);
        const text = Dir.cwd().readFileAlloc(u.io, file, u.arena, .limited(1 << 24)) catch |e| return u.wrong("cannot read the answer of GitHub: {s}", .{@errorName(e)});
        const r = std.json.parseFromSliceLeaky(Release, u.arena, text, .{ .ignore_unknown_fields = true }) catch return u.wrong("GitHub gave an answer that Tishtrya does not understand", .{});
        const newest = std.mem.trimStart(u8, r.tag_name, "v");
        // It becomes a part of file names, so it must be a version and nothing else.
        const there = std.SemanticVersion.parse(newest) catch return u.wrong("the newest release has a strange version: {s}", .{r.tag_name});
        return .{ .release = r, .newest = newest, .version = there };
    }

    pub fn look(u: *Updater) !Found {
        const a = try u.ask();
        const there = a.version;
        const here = std.SemanticVersion.parse(system.version) catch unreachable;
        var old: std.ArrayList(Part) = .empty;
        var source = false;
        for (std.enums.values(Kind)) |kind| {
            const own = kind == u.self;
            const path = if (own) try u.ownPath() else try u.otherPath(kind) orelse continue;
            // Also of this one: it may have been replaced since it started.
            const v = try u.versionOf(kind, path) orelse if (own) here else null;
            if (v) |x| if (there.order(x) != .gt) continue;
            const part = try u.partAt(kind, path);
            if (part.way == .source) source = source or own else try old.append(u.arena, part);
        }
        return .{ .newest = a.newest, .page = a.release.html_url, .old = old.items, .source = source, .assets = a.release.assets };
    }

    /// Replaces the programs in `found.old`.  Returns what a person should know afterwards.
    pub fn install(u: *Updater, found: *const Found) ![]const u8 {
        defer for (found.old) |p| if (p.waits.len != 0 and p.way != .deb) Dir.cwd().deleteTree(u.io, p.waits) catch {};
        // All of them first, so that a download that breaks off leaves everything as it was.
        for (found.old) |*p| try u.prepare(found, p);
        var said: std.Io.Writer.Allocating = .init(u.arena);
        var packages: std.ArrayList([]const u8) = .empty;
        for (found.old) |*p| {
            if (p.way == .deb) try packages.append(u.arena, p.ready) else try u.swap(p, found.newest);
            try said.writer.print("{s} is now {s}: {s}\n", .{ p.kind.program(), found.newest, p.path });
        }
        if (packages.items.len != 0) {
            try u.apt(packages.items);
            for (found.old) |p| if (p.way == .deb) Dir.cwd().deleteTree(u.io, p.waits) catch {};
        }
        const guides = try std.fs.path.join(u.arena, &.{ system.home(u.environ), ".claude/skills/tishtrya/SKILL.md" });
        if (project.exists(u.io, guides)) try said.writer.writeAll("The guides for AI agents may be newer too. To copy them again: tishtrya skills\n");
        return said.written();
    }

    // What is here

    pub fn ownPath(u: *Updater) ![]const u8 {
        const path = std.mem.trimEnd(u8, try std.process.executablePathAlloc(u.io, u.arena), "\x00");
        // Linux says so of a program that was replaced while it runs.
        const gone = " (deleted)";
        if (os == .linux and std.mem.endsWith(u8, path, gone)) return path[0 .. path.len - gone.len];
        // An AppImage runs from a folder that is gone afterwards.  A program that it started
        // has these two as well, so they only count for what is inside that folder.
        const inside = u.environ.get("APPDIR") orelse return path;
        const image = u.environ.get("APPIMAGE") orelse return path;
        return if (inside.len > 1 and std.mem.startsWith(u8, path, inside)) image else path;
    }

    /// Next to this one, or else on PATH.
    fn otherPath(u: *Updater, kind: Kind) !?[]const u8 {
        const own = try u.ownPath();
        const name = try u.print("{s}{s}", .{ kind.program(), if (os == .windows) ".exe" else "" });
        const beside = try std.fs.path.join(u.arena, &.{ std.fs.path.dirname(own).?, name });
        if (tools.find(u.io, u.arena, u.environ, beside)) |x| return x;
        if (tools.find(u.io, u.arena, u.environ, name)) |x| return x;
        if (os == .macos and kind == .window) for ([_][]const u8{ system.home(u.environ), "/" }) |base| {
            const app = try std.fs.path.join(u.arena, &.{ base, "Applications/Tishtrya.app/Contents/MacOS/tishtrya-window" });
            if (project.exists(u.io, app)) return app;
        };
        return null;
    }

    fn partAt(u: *Updater, kind: Kind, given: []const u8) !Part {
        const path = Dir.cwd().realPathFileAlloc(u.io, given, u.arena) catch given;
        if (isBuilt(path)) return .{ .kind = kind, .way = .source, .path = path };
        switch (os) {
            .linux => {
                var head: [11]u8 = @splat(0);
                if (Dir.cwd().openFile(u.io, path, .{})) |f| {
                    defer f.close(u.io);
                    _ = f.readPositionalAll(u.io, &head, 0) catch 0;
                } else |_| {}
                if (std.mem.eql(u8, head[8..11], "AI\x02")) return .{ .kind = kind, .way = .image, .path = path };
                if (std.process.run(u.arena, u.io, .{ .argv = &.{ "dpkg-query", "-S", path } })) |r| {
                    if (r.term == .exited and r.term.exited == 0) return .{ .kind = kind, .way = .deb, .path = path };
                } else |_| {}
            },
            .macos => if (kind == .window) {
                const end = std.mem.indexOf(u8, path, ".app/Contents/MacOS/") orelse return .{ .kind = kind, .way = .source, .path = path };
                return .{ .kind = kind, .way = .app, .path = path[0 .. end + 4] };
            },
            else => {},
        }
        return .{ .kind = kind, .way = .file, .path = path };
    }

    /// Null if it does not say.  The window can do it since 0.1.3.
    fn versionOf(u: *Updater, kind: Kind, path: []const u8) !?std.SemanticVersion {
        const r = std.process.run(u.arena, u.io, .{ .argv = &.{ path, if (kind == .cli) "version" else "--version" }, .environ_map = u.environ }) catch return null;
        if (r.term != .exited or r.term.exited != 0) return null;
        const text = std.mem.trim(u8, r.stdout, " \r\n");
        const before = "Tishtrya ";
        return if (std.mem.startsWith(u8, text, before)) std.SemanticVersion.parse(text[before.len..]) catch null else null;
    }

    // The new ones

    fn prepare(u: *Updater, found: *const Found, p: *Part) !void {
        const name = try fileName(u.arena, p.kind, p.way, found.newest);
        const asset = for (found.assets) |a| {
            if (std.mem.eql(u8, a.name, name)) break a;
        } else return u.wrong("the release {s} has no file {s}", .{ found.newest, name });
        const cwd = Dir.cwd();
        if (std.mem.indexOf(u8, p.path, "/AppTranslocation/") != null) return u.wrong("macOS runs Tishtrya from a hidden folder. Move Tishtrya.app to your programs, open it there, and update again", .{});
        p.waits = if (p.way == .deb) try u.ownFolder() else waits: {
            const beside = std.fs.path.dirname(p.path).?;
            const folder = try u.print("{s}/.tishtrya-update-{d}-{t}", .{ beside, system.processId(), p.kind });
            cwd.createDirPath(u.io, folder) catch |e| return u.wrong("cannot write in {s} ({s}). Update it the way it was installed, or get it from {s}", .{ beside, @errorName(e), found.page });
            break :waits folder;
        };
        const file = try std.fs.path.join(u.arena, &.{ p.waits, name });
        try u.fetch(asset.browser_download_url, file);
        try u.verify(asset, file);
        if (p.way == .deb) {
            p.ready = file;
            return;
        }
        p.ready = switch (p.way) {
            .image => file,
            .file => if (os == .linux and p.kind == .window) file else ready: {
                u.unpack(p.waits, file) catch |e| return u.wrong("cannot unpack {s}: {s}", .{ name, @errorName(e) });
                const folder = name[0 .. name.len - (if (os == .windows) ".zip" else ".tar.gz").len];
                break :ready try u.print("{s}/{s}/{s}{s}", .{ p.waits, folder, p.kind.program(), if (os == .windows) ".exe" else "" });
            },
            .app => ready: {
                const r = std.process.run(u.arena, u.io, .{ .argv = &.{ "ditto", "-x", "-k", file, p.waits } }) catch |e| return u.wrong("cannot unpack {s}: {s}", .{ name, @errorName(e) });
                if (r.term != .exited or r.term.exited != 0) return u.wrong("cannot unpack {s}: {s}", .{ name, r.stderr });
                break :ready try u.print("{s}/Tishtrya.app", .{p.waits});
            },
            .deb, .source => unreachable,
        };
        if (std.Io.File.Permissions.has_executable_bit and p.way != .app)
            cwd.setFilePermissions(u.io, p.ready, .fromMode(0o755), .{}) catch |e| return u.wrong("cannot make {s} a program: {s}", .{ p.ready, @errorName(e) });
        // Whatever is wrong with it, better now than when the old one is gone.
        const starts = if (p.way == .app) try u.print("{s}/Contents/MacOS/tishtrya-window", .{p.ready}) else p.ready;
        const says = try u.versionOf(p.kind, starts) orelse return u.wrong("the new {s} does not start on this computer. The old one stays", .{p.kind.program()});
        if (says.order(std.SemanticVersion.parse(found.newest) catch unreachable) != .eq) return u.wrong("{s} is not the version {s}. The old one stays", .{ name, found.newest });
    }

    fn verify(u: *Updater, asset: Asset, file: []const u8) !void {
        const before = "sha256:";
        const want = asset.digest orelse "";
        if (!std.mem.startsWith(u8, want, before)) return u.wrong("GitHub gives no SHA-256 of {s}, so it cannot be checked", .{asset.name});
        const f = Dir.cwd().openFile(u.io, file, .{}) catch |e| return u.wrong("cannot read {s}: {s}", .{ file, @errorName(e) });
        defer f.close(u.io);
        var hash: std.crypto.hash.sha2.Sha256 = .init(.{});
        const buffer = try u.arena.alloc(u8, 1 << 16);
        var at: u64 = 0;
        while (true) {
            const n = f.readPositionalAll(u.io, buffer, at) catch |e| return u.wrong("cannot read {s}: {s}", .{ file, @errorName(e) });
            if (n == 0) break;
            hash.update(buffer[0..n]);
            at += n;
        }
        const got = std.fmt.bytesToHex(hash.finalResult(), .lower);
        if (!std.ascii.eqlIgnoreCase(want[before.len..], &got)) return u.wrong("{s} arrived damaged: its SHA-256 is not the one that GitHub says. Try again", .{asset.name});
    }

    fn unpack(u: *Updater, folder: []const u8, file: []const u8) !void {
        var dir = try Dir.cwd().openDir(u.io, folder, .{});
        defer dir.close(u.io);
        const f = try Dir.cwd().openFile(u.io, file, .{});
        defer f.close(u.io);
        var in = f.reader(u.io, try u.arena.alloc(u8, 1 << 16));
        if (std.mem.endsWith(u8, file, ".zip")) return std.zip.extract(dir, &in, .{});
        var plain: std.compress.flate.Decompress = .init(&in.interface, .gzip, try u.arena.alloc(u8, std.compress.flate.max_window_len));
        try std.tar.extract(u.io, dir, &plain.reader, .{});
    }

    fn swap(u: *Updater, p: *const Part, newest: []const u8) !void {
        // A file can be replaced while it runs.  A folder cannot, and Windows does not
        // replace a program that runs, but it lets it have another name.
        const steps_aside = os == .windows or p.way == .app;
        const aside = if (p.way == .app) try u.print("{s}/old", .{p.waits}) else try u.print("{s}{s}{d}", .{ p.path, aside_mark, system.processId() });
        if (steps_aside) system.rename(u.io, u.arena, p.path, aside) catch |e| return u.wrong("cannot replace {s}: {s}", .{ p.path, @errorName(e) });
        system.rename(u.io, u.arena, p.ready, p.path) catch |e| {
            if (steps_aside) system.rename(u.io, u.arena, aside, p.path) catch {};
            return u.wrong("cannot replace {s}: {s}", .{ p.path, @errorName(e) });
        };
        if (os != .windows) return;
        Dir.cwd().deleteFile(u.io, aside) catch {};
        // The list of programs in the settings of Windows says the version too.
        const list = "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\Tishtrya";
        const uninstall = try std.fs.path.join(u.arena, &.{ std.fs.path.dirname(p.path).?, "uninstall.exe" });
        if (project.exists(u.io, uninstall)) _ = std.process.run(u.arena, u.io, .{ .argv = &.{ "reg", "add", list, "/v", "DisplayVersion", "/d", newest, "/f" } }) catch {};
    }

    /// Packages belong to the system, so this needs the password of the person.
    fn apt(u: *Updater, files: []const []const u8) !void {
        const list = try std.mem.join(u.arena, " ", files);
        const helper: []const u8 = if (u.terminal) "sudo" else "pkexec";
        const by_hand = "Do it in a terminal: sudo apt install";
        const argv = try std.mem.concat(u.arena, []const u8, &.{ &.{ helper, "apt-get", "install", "-y" }, files });
        if (u.terminal) {
            var child = std.process.spawn(u.io, .{ .argv = argv }) catch |e| return u.wrong("cannot start {s}: {s}. {s} {s}", .{ helper, @errorName(e), by_hand, list });
            const term = child.wait(u.io) catch |e| return u.wrong("{s}: {s}", .{ helper, @errorName(e) });
            if (term != .exited or term.exited != 0) return u.wrong("the packages were not installed. {s} {s}", .{ by_hand, list });
            return;
        }
        const r = std.process.run(u.arena, u.io, .{ .argv = argv }) catch |e| return u.wrong("cannot ask for your password ({s}). {s} {s}", .{ @errorName(e), by_hand, list });
        if (r.term != .exited or r.term.exited != 0) return u.wrong("the packages were not installed. {s} {s}\n{s}", .{ by_hand, list, std.mem.trim(u8, r.stderr, " \r\n") });
    }

    // Downloads

    fn ownFolder(u: *Updater) ![]const u8 {
        const place: project.Place = try .init(u.io, u.arena, u.environ);
        const folder = try u.print("{s}/update-{d}", .{ place.home, system.processId() });
        Dir.cwd().createDirPath(u.io, folder) catch |e| return u.wrong("cannot write in {s}: {s}", .{ place.home, @errorName(e) });
        return folder;
    }

    /// Into a file.  With curl, which Windows and macOS bring and almost every Linux has: it
    /// also finds its way through the proxy of a company.  Without it, with Zig's own client.
    fn fetch(u: *Updater, url: []const u8, file: []const u8) !void {
        const local = "file://";
        if (std.mem.startsWith(u8, url, local)) {
            // Only tests/ gives such an address.  On Windows it is file:///C:/...
            const path = url[local.len + @intFromBool(os == .windows) ..];
            return Dir.cwd().copyFile(path, Dir.cwd(), file, u.io, .{}) catch |e| u.wrong("cannot read {s}: {s}", .{ path, @errorName(e) });
        }
        if (!std.mem.startsWith(u8, url, "https:")) return u.wrong("{s} is not a safe address", .{url});
        const status: u16 = if (std.process.run(u.arena, u.io, .{ .environ_map = u.environ, .argv = &.{
            "curl",         "-sSL", "--proto", "=https",   "--connect-timeout", if (u.quiet) "5" else "20", "--speed-limit", "1",
            "--speed-time", "60",   "-A",      "tishtrya", "-w",                "%{http_code}",             "-o",            file,
            "--",           url,
        } })) |r| status: {
            if (r.term != .exited or r.term.exited != 0) return u.wrong("cannot reach GitHub: {s}", .{std.mem.trim(u8, r.stderr, " \r\n")});
            break :status std.fmt.parseInt(u16, std.mem.trim(u8, r.stdout, " \r\n"), 10) catch 0;
        } else |e| status: {
            if (e != error.FileNotFound) return u.wrong("cannot start curl: {s}", .{@errorName(e)});
            break :status u.fetchAlone(url, file) catch |x| return u.wrong("cannot reach GitHub: {s}", .{@errorName(x)});
        };
        switch (status) {
            200 => {},
            404 => return u.wrong("GitHub has no such release or file, or does not show it to everybody: {s}", .{url}),
            403, 429 => return u.wrong("GitHub had too many questions from your address. Try again in an hour", .{}),
            else => return u.wrong("GitHub answered with the error {d}. Try again later", .{status}),
        }
    }

    fn fetchAlone(u: *Updater, url: []const u8, file: []const u8) !u16 {
        var c: std.http.Client = .{ .allocator = u.arena, .io = u.io };
        defer c.deinit();
        const f = try Dir.cwd().createFile(u.io, file, .{});
        defer f.close(u.io);
        var out = f.writer(u.io, try u.arena.alloc(u8, 1 << 16));
        const r = try c.fetch(.{ .location = .{ .url = url }, .response_writer = &out.interface, .headers = .{ .user_agent = .{ .override = "tishtrya" } } });
        try out.interface.flush();
        return @intFromEnum(r.status);
    }
};

/// The newest version if it is newer than this one.  Asks GitHub at most once a day, also if
/// there was no answer: without internet it must cost nothing.
pub fn daily(io: std.Io, arena: Allocator, environ: *const Environ) !?[]const u8 {
    const place: project.Place = try .init(io, arena, environ);
    const now = std.Io.Clock.now(.real, io).toSeconds();
    var last = place.newest(arena);
    // A clock that was wrong before must not stop it for years.
    if (last.time > now or now - last.time >= std.time.s_per_day) {
        try place.saveNewest(arena, .{ .time = now, .version = last.version });
        var problem: nl.Problem = .{};
        var u: Updater = .{ .io = io, .arena = arena, .environ = environ, .self = .window, .quiet = true, .problem = &problem };
        if (u.ask()) |a| {
            last.version = a.newest;
            try place.saveNewest(arena, .{ .time = now, .version = a.newest });
        } else |_| {}
    }
    const there = std.SemanticVersion.parse(last.version) catch return null;
    return if (there.order(std.SemanticVersion.parse(system.version) catch unreachable) == .gt) last.version else null;
}

const aside_mark = ".old-";

/// Windows: a program that was replaced while it ran is only gone after its end.
pub fn tidy(io: std.Io, arena: Allocator) void {
    if (os != .windows) return;
    const own = std.process.executablePathAlloc(io, arena) catch return;
    var dir = Dir.cwd().openDir(io, std.fs.path.dirname(own) orelse return, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var all = dir.iterate();
    while (all.next(io) catch null) |f|
        if (std.mem.startsWith(u8, f.name, "tishtrya") and std.mem.indexOf(u8, f.name, ".exe" ++ aside_mark) != null) dir.deleteFile(io, f.name) catch {};
}

fn isBuilt(path: []const u8) bool {
    var parts = std.mem.tokenizeAny(u8, path, "/\\");
    while (parts.next()) |x| if (std.mem.eql(u8, x, "zig-out")) return true;
    return false;
}

/// As release/package.zig calls them.
fn fileName(arena: Allocator, kind: Kind, way: Way, v: []const u8) ![]const u8 {
    if (way == .deb) return std.fmt.allocPrint(arena, "{s}_{s}_{s}.deb", .{ kind.program(), v, if (builtin.cpu.arch == .aarch64) "arm64" else "amd64" });
    const end = switch (os) {
        .windows => ".zip",
        .macos => if (kind == .cli) ".tar.gz" else ".zip",
        else => if (kind == .cli) ".tar.gz" else ".AppImage",
    };
    return std.fmt.allocPrint(arena, "{s}-{s}-{s}-{s}{s}", .{ kind.program(), v, @tagName(os), arch, end });
}

/// What look() found, in words.
pub fn describe(arena: Allocator, f: *const Found) ![]const u8 {
    if (f.source and f.old.len == 0) return std.fmt.allocPrint(arena, "Tishtrya {s} is there, you have {s}. This one was built from source: git pull, and build it again.\n{s}\n", .{ f.newest, system.version, f.page });
    if (f.old.len == 0) return std.fmt.allocPrint(arena, "Tishtrya {s} is the newest.\n", .{system.version});
    var w: std.Io.Writer.Allocating = .init(arena);
    try w.writer.print("Tishtrya {s} is there, you have {s}. What is new: {s}\n", .{ f.newest, system.version, f.page });
    for (f.old) |p| try w.writer.print("  to update: {s}\n", .{p.path});
    return w.written();
}

pub fn run(io: std.Io, arena: Allocator, environ: *const Environ, args: []const [:0]const u8, problem: *nl.Problem) !u8 {
    var only_look = false;
    for (args) |a| if (std.mem.eql(u8, a, "--check")) {
        only_look = true;
    } else {
        std.debug.print("{s}", .{usage});
        return 2;
    };
    var u: Updater = .{ .io = io, .arena = arena, .environ = environ, .self = .cli, .terminal = std.Io.File.stdin().isTty(io) catch false, .problem = problem };
    const out = std.Io.File.stdout();
    const found = try u.look();
    try out.writeStreamingAll(io, try describe(arena, &found));
    if (found.old.len == 0) return 0;
    if (only_look) {
        try out.writeStreamingAll(io, "Install it with: tishtrya update\n");
        return 0;
    }
    try out.writeStreamingAll(io, try u.install(&found));
    return 0;
}

test "what somebody built stays" {
    try std.testing.expect(isBuilt("/home/a/Tishtrya/zig-out/bin/tishtrya"));
    try std.testing.expect(isBuilt("C:\\a\\zig-out\\bin\\tishtrya.exe"));
    try std.testing.expect(!isBuilt("/usr/bin/tishtrya"));
}

test "the names of the files" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    if (os != .linux or builtin.cpu.arch != .x86_64) return;
    const a = state.allocator();
    try std.testing.expectEqualStrings("tishtrya-0.1.3-linux-x86_64.tar.gz", try fileName(a, .cli, .file, "0.1.3"));
    try std.testing.expectEqualStrings("tishtrya-window-0.1.3-linux-x86_64.AppImage", try fileName(a, .window, .image, "0.1.3"));
    try std.testing.expectEqualStrings("tishtrya-window_0.1.3_amd64.deb", try fileName(a, .window, .deb, "0.1.3"));
}
