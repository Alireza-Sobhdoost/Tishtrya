// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Tests the window: plays like a person, by sending clicks and keys, and takes
//! pictures of the window.  Reads what to do from a file, one line each:
//!
//!   wait picture N | wait MS   until picture N is there, or some milliseconds
//!   click NAME                 a short click on the widget with that tag
//!   down NAME | up NAME        hold and release
//!   drag NAME FROM TO          with the mouse, from one part of its width to another
//!   wheel NAME AT CLICKS       turns the wheel of the mouse there, away from the person
//!   key KEY                    a key, held for a moment: n, space, F5, Ctrl+Shift+O
//!   type TEXT                  into the text field that has the keyboard
//!   drop FILE...               files, as from a file manager
//!   cli ARGUMENTS              the real command line, while the window goes on.  It
//!                              must succeed.  Its answer goes to standard output.
//!   refused ARGUMENTS          the same, but it must fail
//!   expect NAME on|off         a light, button or switch, by its name
//!   expect paused|running|failed|empty|open
//!   expect widget NAME         it is there | expect gone NAME
//!   expect page NAME | expect chosen NAME | expect project NAME | expect board NAME
//!   expect theme light|dark | expect clock N | expect watched NAME | expect unwatched NAME
//!   expect colour COLOUR NAME | expect says TEXT
//!   expect waves N             N clocks are on the window, and all their values are known
//!                              to it.  Says how long that took.
//!   expect memory NAME ADDRESS HEX | expect memory-clock N
//!   expect speed N             million clocks per second, 3% more or less
//!   expect gap MS              no picture came later than this after the one before,
//!                              since the last `expect gap` or `forget gap`
//!   expect steady PERCENT      all speeds since then were within so many percent
//!   forget gap                 begin to measure both
//!   shot FILE.png              picture of the window
//!
//!   SDL_VIDEODRIVER=offscreen check SCRIPT WIDTH HEIGHT [FILE... options]
//!
//! For `cli`, TISHTRYA is the path of the command line program.
const std = @import("std");
const dvui = @import("dvui");
const Backend = @import("sdl-backend");
const tishtrya = @import("tishtrya");
const main_window = @import("window.zig");
const files = @import("files.zig");
const Host = tishtrya.host.Host;
const c = Backend.c;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const script = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], arena, .limited(1 << 20));
    const width = try std.fmt.parseInt(u32, args[2], 10);
    const height = try std.fmt.parseInt(u32, args[3], 10);
    const opening = try main_window.parse(init.io, arena, args[4..]);

    Host.awake_target = main_window.refresh;
    var spoil: Spoil = .{ .child = init.gpa };
    const host = try arena.create(Host);
    host.* = try .init(init.io, if (std.debug.runtime_safety) spoil.allocator() else std.heap.smp_allocator, arena, init.environ_map, true, main_window.refresh);
    var backend = try Backend.initWindow(.{
        .io = init.io,
        .environ_map = init.environ_map,
        .size = .{ .w = @floatFromInt(width), .h = @floatFromInt(height) },
        .vsync = false,
        .title = "Tishtrya check",
        .persist_window_geometry = false,
    });
    defer backend.deinit();
    var win = try dvui.Window.init(@src(), init.gpa, backend.backend(), .{});
    defer win.deinit();
    main_window.window = &win;
    files.init(init.io, backend.window);
    var ui: main_window.Ui = try .init(init.io, init.gpa, host);
    var t: Test = .{ .io = init.io, .gpa = init.gpa, .environ = init.environ_map, .backend = &backend, .win = &win, .ui = &ui };
    try t.frame();
    try host.start(arena);
    if (opening.paths.len != 0) {
        host.later(opening);
        while (ui.now.phase == .empty or !ui.ready and ui.now.phase != .failed) try t.frame();
    }
    // DVUI places widgets with the sizes of the frame before.
    for (0..3) |_| try t.frame();

    var lines = std.mem.tokenizeScalar(u8, script, '\n');
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        t.run(arena, line) catch |e| {
            std.debug.print("failed at: {s} ({s})\n", .{ line, @errorName(e) });
            std.debug.print("phase {s}, message: {s}\n", .{ @tagName(ui.now.phase), ui.now.message });
            t.shoot("failed.png") catch {};
            std.process.exit(1);
        };
    }
    std.debug.print("window: ok, {d} pictures, {d:.1} million clocks per second\n", .{ ui.view.pictures, ui.view.speed / 1e6 });
    host.leaveWindow();
    ui.deinit();
    std.process.exit(0);
}

/// Writes over everything that is given back, so whoever still uses it is found.  The
/// allocators of Zig do not do that for an arena as a whole.
const Spoil = struct {
    child: std.mem.Allocator,

    fn allocator(s: *Spoil) std.mem.Allocator {
        return .{ .ptr = s, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = std.mem.Allocator.noRemap, .free = free } };
    }
    fn alloc(p: *anyopaque, n: usize, a: std.mem.Alignment, ra: usize) ?[*]u8 {
        const s: *Spoil = @ptrCast(@alignCast(p));
        return s.child.rawAlloc(n, a, ra);
    }
    fn resize(p: *anyopaque, m: []u8, a: std.mem.Alignment, n: usize, ra: usize) bool {
        const s: *Spoil = @ptrCast(@alignCast(p));
        return s.child.rawResize(m, a, n, ra);
    }
    fn free(p: *anyopaque, m: []u8, a: std.mem.Alignment, ra: usize) void {
        const s: *Spoil = @ptrCast(@alignCast(p));
        for (m) |*x| @as(*volatile u8, x).* = 0xaa;
        s.child.rawFree(m, a, ra);
    }
};

const Test = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    environ: *const std.process.Environ.Map,
    backend: *Backend,
    win: *dvui.Window,
    ui: *main_window.Ui,
    /// The last picture and when it came, and the longest time between two.
    pictures: u64 = 0,
    came: i96 = 0,
    gap: i96 = 0,
    slowest: f64 = std.math.inf(f64),
    fastest: f64 = 0,

    fn run(t: *Test, arena: std.mem.Allocator, line: []const u8) !void {
        const ui = t.ui;
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const Word = enum { wait, click, down, up, drag, wheel, key, type, drop, cli, refused, copy, over, expect, forget, shot };
        const word = std.meta.stringToEnum(Word, words.next().?).?;
        const rest = std.mem.trim(u8, words.rest(), " ");
        const name = words.peek().?;
        switch (word) {
            .wait => if (std.mem.eql(u8, name, "picture")) {
                const n = try std.fmt.parseInt(u64, rest["picture ".len..], 10);
                while (ui.view.pictures < n) try t.frame();
            } else try t.wait(try std.fmt.parseInt(u32, name, 10)),
            .down => try t.mouse(rest, true),
            .up => try t.mouse(rest, false),
            .over => try t.move(try t.place(rest, 0.5)),
            .click => {
                try t.mouse(rest, true);
                try t.mouse(rest, false);
            },
            .drag => {
                var parts = std.mem.splitBackwardsScalar(u8, rest, ' ');
                const to = try std.fmt.parseFloat(f32, parts.next().?);
                const from = try std.fmt.parseFloat(f32, parts.next().?);
                const tag = parts.rest();
                try t.mouseAt(tag, from, true);
                for (0..10) |i| try t.move(try t.place(tag, from + (to - from) * @as(f32, @floatFromInt(i + 1)) / 10));
                try t.mouseAt(tag, to, false);
            },
            .wheel => {
                const at = try std.fmt.parseFloat(f32, words.rest()[name.len + 1 ..][0..std.mem.indexOfScalar(u8, words.rest()[name.len + 1 ..], ' ').?]);
                const p = try t.place(name, at);
                try t.move(p);
                var event = std.mem.zeroes(c.SDL_Event);
                event.wheel = .{ .type = c.SDL_EVENT_MOUSE_WHEEL, .windowID = t.id(), .y = try std.fmt.parseFloat(f32, line[std.mem.lastIndexOfScalar(u8, line, ' ').? + 1 ..]), .mouse_x = p.x, .mouse_y = p.y };
                _ = c.SDL_PushEvent(&event);
                try t.frame();
                try t.frame();
            },
            .key => {
                t.key(rest, true);
                try t.wait(50);
                t.key(rest, false);
                try t.frame();
            },
            .type => {
                var event = std.mem.zeroes(c.SDL_Event);
                event.text = .{ .type = c.SDL_EVENT_TEXT_INPUT, .windowID = t.id(), .text = try arena.dupeZ(u8, rest) };
                _ = c.SDL_PushEvent(&event);
                try t.frame();
                try t.frame();
            },
            .drop => {
                while (words.next()) |path| {
                    var event = std.mem.zeroes(c.SDL_Event);
                    event.drop = .{ .type = c.SDL_EVENT_DROP_FILE, .windowID = t.id(), .data = try arena.dupeZ(u8, path) };
                    _ = c.SDL_PushEvent(&event);
                }
                var event = std.mem.zeroes(c.SDL_Event);
                event.drop = .{ .type = c.SDL_EVENT_DROP_COMPLETE, .windowID = t.id() };
                _ = c.SDL_PushEvent(&event);
                try t.wait(20);
            },
            // As an editor saves a file.
            .copy => {
                const from = words.next().?;
                try std.Io.Dir.cwd().copyFile(from, std.Io.Dir.cwd(), words.next().?, t.io, .{});
                try t.frame();
            },
            .cli, .refused => try t.cli(arena, rest, word == .cli),
            .forget => {
                t.gap = 0;
                t.slowest = std.math.inf(f64);
                t.fastest = 0;
            },
            .expect => if (std.mem.eql(u8, name, "gap")) {
                const most = try std.fmt.parseFloat(f64, rest["gap ".len..]);
                const gap = @as(f64, @floatFromInt(t.gap)) / 1e6;
                std.debug.print("longest time between two pictures: {d:.0} ms\n", .{gap});
                if (gap > most) return error.NotAsExpected;
                t.gap = 0;
            } else if (std.mem.eql(u8, name, "steady")) {
                const most = try std.fmt.parseFloat(f64, rest["steady ".len..]);
                std.debug.print("speed: {d:.2} to {d:.2} million\n", .{ t.slowest / 1e6, t.fastest / 1e6 });
                if (t.fastest > t.slowest * (1 + most / 100)) return error.NotAsExpected;
            } else {
                // The player answers from its own thread, and building takes longer.  On a slow
                // computer that checks the threads too, even a click can take seconds.
                const from = t.now();
                while (!(try t.holds(name, std.mem.trim(u8, rest[name.len..], " ")))) {
                    if (t.now() - from > 60_000_000_000) return error.NotAsExpected;
                    try t.frame();
                }
                if (std.mem.eql(u8, name, "waves")) std.debug.print("waves of {s} clocks: {d:.0} ms\n", .{ rest["waves ".len..], @as(f64, @floatFromInt(t.now() - from)) / 1e6 });
            },
            .shot => {
                try t.wait(300);
                try t.shoot(rest);
            },
        }
    }

    fn holds(t: *Test, name: []const u8, value: []const u8) !bool {
        const ui = t.ui;
        const eql = std.mem.eql;
        const What = enum { paused, running, failed, empty, open, widget, gone, page, chosen, project, board, theme, clock, waves, memory, @"memory-clock", watched, unwatched, colour, says, speed };
        const what = std.meta.stringToEnum(What, name) orelse {
            const on = eql(u8, value, "on");
            const p = ui.player orelse return false;
            for (p.controls, 0..) |x, i| if (eql(u8, x.name, name)) return ui.view.controls[i] == on;
            for (p.board.?.leds, 0..) |x, i| if (eql(u8, x.name, name)) return ui.view.leds[i] == on;
            return error.NoSuchPart;
        };
        return switch (what) {
            .paused => ui.view.paused,
            .running => ui.ready and !ui.view.paused,
            .failed => ui.now.phase == .failed,
            .empty => ui.now.phase == .empty,
            .open => ui.now.phase == .open and ui.ready,
            .widget => t.win.tags.get(value) != null,
            .gone => t.win.tags.get(value) == null,
            .page => eql(u8, @tagName(ui.now.page), value),
            .chosen => eql(u8, @tagName(ui.now.chosen), value),
            .project => ui.now.phase == .open and ui.ready and eql(u8, ui.now.name, value),
            .board => ui.now.phase == .open and ui.player != null and ui.ready and ui.player.?.board != null and eql(u8, ui.player.?.board.?.name, value),
            .theme => ui.now.settings.light == eql(u8, value, "light"),
            .clock => ui.view.clock == try std.fmt.parseInt(u64, value, 10),
            .waves => if (ui.trace) |*x| ui.waves.covered(x) and @round(ui.waves.clocks) == try std.fmt.parseFloat(f64, value) else false,
            .@"memory-clock" => if (ui.view.memory) |m| m.clock == try std.fmt.parseInt(u64, value, 10) else false,
            .memory => found: {
                // The copy drawn by the window belongs to the frame's arena,
                // which has already been released here.
                if (ui.now.page != .memory) break :found false;
                const p = ui.player orelse break :found false;
                p.lock.lockUncancelable(p.io);
                defer p.lock.unlock(p.io);
                const page = p.view.memory orelse break :found false;
                var args = std.mem.tokenizeScalar(u8, value, ' ');
                const bank = args.next() orelse return error.BadMemoryCheck;
                const address = try std.fmt.parseInt(u32, args.next() orelse return error.BadMemoryCheck, 0);
                const expected = args.next() orelse return error.BadMemoryCheck;
                if (!eql(u8, p.view.memories[page.index].name, bank) or address < page.first or address - page.first >= page.values.len) break :found false;
                break :found eql(u8, page.values[address - page.first], expected);
            },
            .watched => for (if (ui.trace) |*x| x.names else &.{}) |x| {
                if (eql(u8, x, value)) break true;
            } else false,
            .unwatched => for (ui.view.watched) |x| {
                if (eql(u8, x.name, value)) break false;
            } else true,
            .colour => for (ui.view.watched) |x| {
                if (std.mem.endsWith(u8, value, x.name) and std.mem.startsWith(u8, value, @tagName(x.colour)) and value.len == x.name.len + @tagName(x.colour).len + 1) break true;
            } else false,
            .says => std.mem.indexOf(u8, ui.note, value) != null or std.mem.indexOf(u8, ui.now.message, value) != null or std.mem.indexOf(u8, ui.dialog.problem, value) != null or std.mem.indexOf(u8, ui.line_problem, value) != null,
            .speed => @abs(ui.view.speed / 1e6 / try std.fmt.parseFloat(f64, value) - 1) < 0.03,
        };
    }

    fn now(t: *Test) i96 {
        return std.Io.Clock.awake.now(t.io).toNanoseconds();
    }

    fn frame(t: *Test) !void {
        try t.win.begin(t.win.beginWait(false));
        try t.backend.addAllEvents(t.win);
        try t.ui.frame();
        if (t.ui.leave) {
            std.debug.print("window: left\n", .{});
            t.ui.host.leaveWindow();
            std.process.exit(0);
        }
        const time = t.now();
        if (t.ui.view.speed != 0) {
            t.slowest = @min(t.slowest, t.ui.view.speed);
            t.fastest = @max(t.fastest, t.ui.view.speed);
        }
        if (t.ui.view.pictures != t.pictures) {
            if (t.came != 0) t.gap = @max(t.gap, time - t.came);
            t.pictures = t.ui.view.pictures;
            t.came = time;
        }
        _ = try t.ui.finish(t.win, t.backend);
        t.io.sleep(.fromMilliseconds(4), .awake) catch {};
    }

    fn wait(t: *Test, ms: u32) !void {
        for (0..ms / 5 + 1) |_| try t.frame();
    }

    /// The same way as `tishtrya window FILE`.
    fn shoot(t: *Test, path: []const u8) !void {
        var shot: tishtrya.host.Shot = .{ .path = path };
        t.ui.host.lock.lockUncancelable(t.io);
        t.ui.host.shot = &shot;
        t.ui.host.lock.unlock(t.io);
        try t.frame();
        if (shot.failed) |x| {
            std.debug.print("{s}\n", .{x});
            return error.NoPicture;
        }
    }

    const Call = struct { io: std.Io, arena: std.mem.Allocator, argv: []const []const u8, environ: *const std.process.Environ.Map, result: anyerror!std.process.RunResult = error.Unfinished, done: std.atomic.Value(bool) = .init(false) };

    fn call(x: *Call) void {
        x.result = std.process.run(x.arena, x.io, .{ .argv = x.argv, .environ_map = x.environ });
        x.done.store(true, .release);
    }

    fn cli(t: *Test, arena: std.mem.Allocator, line: []const u8, succeeds: bool) !void {
        var argv: std.ArrayList([]const u8) = .empty;
        try argv.append(arena, t.environ.get("TISHTRYA") orelse return error.NoCommandLineProgram);
        try argv.appendSlice(arena, try tishtrya.words.split(arena, line));
        var x: Call = .{ .io = t.io, .arena = std.heap.smp_allocator, .argv = argv.items, .environ = t.environ };
        const thread = try std.Thread.spawn(.{}, call, .{&x});
        while (!x.done.load(.acquire)) try t.frame();
        thread.join();
        const result = try x.result;
        var buffer: [1024]u8 = undefined;
        var out = std.Io.File.stdout().writerStreaming(t.io, &buffer);
        try out.interface.print("$ tishtrya {s}\n{s}{s}", .{ line, result.stdout, result.stderr });
        try out.interface.flush();
        if ((result.term == .exited and result.term.exited == 0) != succeeds) return error.CommandLine;
        for (0..3) |_| try t.frame();
    }

    fn id(t: *Test) c.SDL_WindowID {
        return c.SDL_GetWindowID(t.backend.window);
    }

    fn place(t: *Test, name: []const u8, part: f32) !dvui.Point.Physical {
        const w = t.win.tags.get(name) orelse return error.NoSuchWidget;
        return .{ .x = w.rect.x + w.rect.w * part, .y = w.rect.y + w.rect.h / 2 };
    }

    fn move(t: *Test, p: dvui.Point.Physical) !void {
        var event = std.mem.zeroes(c.SDL_Event);
        event.motion = .{ .type = c.SDL_EVENT_MOUSE_MOTION, .windowID = t.id(), .x = p.x, .y = p.y };
        _ = c.SDL_PushEvent(&event);
        try t.frame();
    }

    fn mouse(t: *Test, name: []const u8, down: bool) !void {
        try t.mouseAt(name, 0.5, down);
    }

    fn mouseAt(t: *Test, name: []const u8, part: f32, down: bool) !void {
        // It may appear in the next frame, for example in a menu, and DVUI needs a few
        // frames until it stands where it stays.
        var last: ?dvui.Point.Physical = null;
        for (0..60) |_| {
            const here: ?dvui.Point.Physical = t.place(name, part) catch null;
            if (here != null and last != null and here.?.x == last.?.x and here.?.y == last.?.y) break;
            last = here;
            for (0..3) |_| try t.frame();
        }
        const p = try t.place(name, part);
        try t.move(p);
        var event = std.mem.zeroes(c.SDL_Event);
        event.button = .{
            .type = if (down) c.SDL_EVENT_MOUSE_BUTTON_DOWN else c.SDL_EVENT_MOUSE_BUTTON_UP,
            .windowID = t.id(),
            .button = c.SDL_BUTTON_LEFT,
            .down = down,
            .clicks = 1,
            .x = p.x,
            .y = p.y,
        };
        _ = c.SDL_PushEvent(&event);
        try t.frame();
        try t.frame();
    }

    fn key(t: *Test, text: []const u8, down: bool) void {
        var event = std.mem.zeroes(c.SDL_Event);
        var mod: c.SDL_Keymod = 0;
        var name = text;
        while (std.mem.indexOfScalar(u8, name[0 .. name.len - 1], '+')) |i| {
            mod |= if (std.mem.eql(u8, name[0..i], "Ctrl")) c.SDL_KMOD_LCTRL else c.SDL_KMOD_LSHIFT;
            name = name[i + 1 ..];
        }
        const names = [_]struct { []const u8, c.SDL_Keycode }{ .{ "space", ' ' }, .{ "enter", c.SDLK_RETURN }, .{ "escape", c.SDLK_ESCAPE }, .{ "left", c.SDLK_LEFT }, .{ "right", c.SDLK_RIGHT }, .{ "down", c.SDLK_DOWN }, .{ "up", c.SDLK_UP }, .{ "F1", c.SDLK_F1 }, .{ "F5", c.SDLK_F5 }, .{ "F9", c.SDLK_F9 } };
        const code = for (names) |x| {
            if (std.mem.eql(u8, x[0], name)) break x[1];
        } else std.ascii.toLower(name[0]);
        event.key = .{ .type = if (down) c.SDL_EVENT_KEY_DOWN else c.SDL_EVENT_KEY_UP, .windowID = t.id(), .key = code, .mod = mod, .down = down };
        _ = c.SDL_PushEvent(&event);
    }
};
