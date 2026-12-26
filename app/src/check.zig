//! Tests the window: plays like a person, by sending clicks and keys, and takes
//! pictures of the window.  Reads what to do from a file, one line each:
//!
//!   wait picture N | wait MS   until picture N is there, or some milliseconds
//!   click NAME                 a short click on the widget with that tag
//!   down NAME | up NAME        hold and release
//!   key CHAR                   a key, held for a moment
//!   expect NAME on|off         a light, button or switch, by its name
//!   expect paused|running|failed
//!   expect speed N             million clocks per second, 3% more or less
//!   expect gap MS              no picture came later than this after the one before,
//!                              since the last `expect gap` or `forget gap`
//!   expect steady PERCENT      all speeds since then were within so many percent
//!   forget gap                 begin to measure both
//!   shot FILE.png              picture of the window
//!
//!   SDL_VIDEODRIVER=offscreen check SCRIPT WIDTH HEIGHT NETLIST.json [options]
const std = @import("std");
const dvui = @import("dvui");
const Backend = @import("sdl-backend");
const tishtrya = @import("tishtrya");
const main_window = @import("window.zig");
const c = Backend.c;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const script = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], arena, .limited(1 << 20));
    const width = try std.fmt.parseInt(u32, args[2], 10);
    const height = try std.fmt.parseInt(u32, args[3], 10);
    var options = (try tishtrya.serve.parse(arena, args[5..])).?;

    var backend = try Backend.initWindow(.{
        .io = init.io,
        .environ_map = init.environ_map,
        .size = .{ .w = @floatFromInt(width), .h = @floatFromInt(height) },
        .vsync = false,
        .title = "Tishtrya check",
        .persist_window_geometry = false,
    });
    defer backend.deinit();
    var win = try dvui.Window.init(@src(), init.gpa, backend.backend(), .{ .theme = main_window.theme() });
    defer win.deinit();
    main_window.window = &win;
    var player: tishtrya.player.Player = .init(init.io, init.gpa, init.environ_map, args[4], &options, main_window.notify);
    defer player.deinit();
    var ui: main_window.Ui = .{ .player = &player };
    defer ui.deinit(init.gpa);
    try player.start();
    var t: Test = .{ .io = init.io, .gpa = init.gpa, .backend = &backend, .win = &win, .ui = &ui };
    while (!ui.ready) {
        if (ui.view.phase == .failed) break;
        try t.frame(null);
    }
    // DVUI places widgets with the sizes of the frame before.
    for (0..3) |_| try t.frame(null);

    var lines = std.mem.tokenizeScalar(u8, script, '\n');
    while (lines.next()) |line| {
        errdefer std.debug.print("failed at: {s}\n", .{line});
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const Word = enum { wait, click, down, up, key, expect, forget, shot };
        const word = std.meta.stringToEnum(Word, words.next().?).?;
        const name = words.next().?;
        switch (word) {
            .wait => if (std.mem.eql(u8, name, "picture")) {
                const n = try std.fmt.parseInt(u64, words.next().?, 10);
                while (ui.view.pictures < n) try t.frame(null);
            } else try t.wait(try std.fmt.parseInt(u32, name, 10)),
            .down => try t.mouse(name, true),
            .up => try t.mouse(name, false),
            .click => {
                try t.mouse(name, true);
                try t.mouse(name, false);
            },
            .key => {
                t.key(if (std.mem.eql(u8, name, "space")) ' ' else name[0], true);
                try t.wait(50);
                t.key(if (std.mem.eql(u8, name, "space")) ' ' else name[0], false);
                try t.frame(null);
            },
            .forget => {
                t.gap = 0;
                t.slowest = std.math.inf(f64);
                t.fastest = 0;
            },
            .expect => if (std.mem.eql(u8, name, "gap")) {
                const most = try std.fmt.parseFloat(f64, words.next().?);
                const gap = @as(f64, @floatFromInt(t.gap)) / 1e6;
                std.debug.print("longest time between two pictures: {d:.0} ms\n", .{gap});
                if (gap > most) return error.NotAsExpected;
                t.gap = 0;
            } else if (std.mem.eql(u8, name, "steady")) {
                const most = try std.fmt.parseFloat(f64, words.next().?);
                std.debug.print("speed: {d:.2} to {d:.2} million\n", .{ t.slowest / 1e6, t.fastest / 1e6 });
                if (t.fastest > t.slowest * (1 + most / 100)) return error.NotAsExpected;
            } else {
                // The player answers from its own thread, so give it a moment.
                var tries: u32 = 0;
                while (!(try holds(&ui, name, words.peek()))) : (tries += 1) {
                    if (tries == 100) return error.NotAsExpected;
                    try t.wait(10);
                }
            },
            .shot => {
                try t.wait(300);
                try t.frame(name);
            },
        }
    }
    std.debug.print("window: ok, {d} pictures, {d:.1} million clocks per second\n", .{ ui.view.pictures, ui.view.speed / 1e6 });
}

fn holds(ui: *main_window.Ui, name: []const u8, value: ?[]const u8) !bool {
    if (std.mem.eql(u8, name, "paused")) return ui.view.paused;
    if (std.mem.eql(u8, name, "running")) return !ui.view.paused;
    if (std.mem.eql(u8, name, "failed")) return ui.view.phase == .failed;
    if (std.mem.eql(u8, name, "speed")) {
        const wanted = try std.fmt.parseFloat(f64, value.?);
        return @abs(ui.view.speed / 1e6 / wanted - 1) < 0.03;
    }
    const on = std.mem.eql(u8, value.?, "on");
    for (ui.player.controls, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) return ui.view.controls[i] == on;
    for (ui.player.board.?.leds, 0..) |p, i| if (std.mem.eql(u8, p.name, name)) return ui.view.leds[i] == on;
    return error.NoSuchPart;
}

const Test = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    backend: *Backend,
    win: *dvui.Window,
    ui: *main_window.Ui,
    /// The last picture and when it came, and the longest time between two.
    pictures: u64 = 0,
    came: i96 = 0,
    gap: i96 = 0,
    slowest: f64 = std.math.inf(f64),
    fastest: f64 = 0,

    fn frame(t: *Test, shot: ?[]const u8) !void {
        try t.win.begin(t.win.beginWait(false));
        try t.backend.addAllEvents(t.win);
        try t.ui.frame(t.gpa);
        const now = std.Io.Clock.awake.now(t.io).toNanoseconds();
        if (t.ui.view.speed != 0) {
            t.slowest = @min(t.slowest, t.ui.view.speed);
            t.fastest = @max(t.fastest, t.ui.view.speed);
        }
        if (t.ui.view.pictures != t.pictures) {
            if (t.came != 0) t.gap = @max(t.gap, now - t.came);
            t.pictures = t.ui.view.pictures;
            t.came = now;
        }
        _ = try t.win.end(.{ .manage_backend = shot == null });
        if (shot) |path| {
            try t.save(path);
            _ = c.SDL_RenderPresent(t.backend.renderer);
        }
        t.io.sleep(.fromMilliseconds(4), .awake) catch {};
    }

    fn wait(t: *Test, ms: u32) !void {
        for (0..ms / 5 + 1) |_| try t.frame(null);
    }

    fn mouse(t: *Test, name: []const u8, down: bool) !void {
        const place = t.win.tags.get(name) orelse return error.NoSuchWidget;
        const p = place.rect.center();
        var move = std.mem.zeroes(c.SDL_Event);
        move.motion = .{ .type = c.SDL_EVENT_MOUSE_MOTION, .windowID = c.SDL_GetWindowID(t.backend.window), .x = p.x, .y = p.y };
        _ = c.SDL_PushEvent(&move);
        try t.frame(null);
        var event = std.mem.zeroes(c.SDL_Event);
        event.button = .{
            .type = if (down) c.SDL_EVENT_MOUSE_BUTTON_DOWN else c.SDL_EVENT_MOUSE_BUTTON_UP,
            .windowID = c.SDL_GetWindowID(t.backend.window),
            .button = c.SDL_BUTTON_LEFT,
            .down = down,
            .clicks = 1,
            .x = p.x,
            .y = p.y,
        };
        _ = c.SDL_PushEvent(&event);
        try t.frame(null);
        try t.frame(null);
    }

    fn key(t: *Test, char: u8, down: bool) void {
        var event = std.mem.zeroes(c.SDL_Event);
        event.key = .{ .type = if (down) c.SDL_EVENT_KEY_DOWN else c.SDL_EVENT_KEY_UP, .windowID = c.SDL_GetWindowID(t.backend.window), .key = char, .down = down };
        _ = c.SDL_PushEvent(&event);
    }

    fn save(t: *Test, path: []const u8) !void {
        const read: *c.SDL_Surface = c.SDL_RenderReadPixels(t.backend.renderer, null) orelse return error.NoPixels;
        defer c.SDL_DestroySurface(read);
        const s: *c.SDL_Surface = c.SDL_ConvertSurface(read, c.SDL_PIXELFORMAT_RGB24) orelse return error.NoPixels;
        defer c.SDL_DestroySurface(s);
        const w: usize = @intCast(s.w);
        const h: usize = @intCast(s.h);
        const rgb = try t.gpa.alloc(u8, w * h * 3);
        defer t.gpa.free(rgb);
        const from: [*]const u8 = @ptrCast(s.pixels.?);
        for (0..h) |y| @memcpy(rgb[y * w * 3 ..][0 .. w * 3], from[y * @as(usize, @intCast(s.pitch)) ..][0 .. w * 3]);
        const data = try tishtrya.png.encodeRgb(t.gpa, rgb, @intCast(w), @intCast(h), 6);
        defer t.gpa.free(data);
        try std.Io.Dir.cwd().writeFile(t.io, .{ .sub_path = path, .data = data });
    }
};
