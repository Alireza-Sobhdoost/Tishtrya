//! The window: the virtual board as a person sees it.  Everything that happens to
//! the design goes through player.zig, which uses the same commands as agents do.
//!
//!   tishtrya-window NETLIST.json [options]
const std = @import("std");
const dvui = @import("dvui");
const Backend = @import("sdl-backend");
const tishtrya = @import("tishtrya");
const Player = tishtrya.player.Player;
const View = tishtrya.player.View;
const screen = tishtrya.screen;

const usage =
    \\usage: tishtrya-window NETLIST.json [options]
    \\
    \\Show a design on a virtual board.
    \\
    \\  --board FILE     the board; without one there is no screen and no button
    \\  --pins FILE      your .qsf, .xdc, .ucf, .lpf or .pcf file, if your names differ
    \\  --mode MODE      compiled (default), changed or everything
    \\  --clock NAME     input that is the clock
    \\
    \\Keys: 0 to 9 hold the button with that number, space pauses, N shows the next
    \\picture.
    \\
;

/// The colours of a board: dark solder mask, light print, red lights.
const mask: dvui.Color = .fromHex("#10231d");
const panel: dvui.Color = .fromHex("#18332a");
const line: dvui.Color = .fromHex("#3b5d50");
const print: dvui.Color = .fromHex("#e6efe9");
const faint: dvui.Color = .fromHex("#a9c2b6");
const accent: dvui.Color = .fromHex("#f2b84b");
const lit: dvui.Color = .fromHex("#ff4a38");
const unlit: dvui.Color = .fromHex("#3a1c1a");

pub var window: *dvui.Window = undefined;

pub fn notify(_: *Player) void {
    dvui.refresh(window, @src(), null);
}

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    var options = if (args.len < 2) null else try tishtrya.serve.parse(arena, args[2..]);
    if (options == null) {
        std.debug.print("{s}", .{usage});
        return 2;
    }
    if (!hasOption(args[2..], "--mode")) options.?.mode = .compiled;

    var backend = try Backend.initWindow(.{
        .io = init.io,
        .environ_map = init.environ_map,
        .size = .{ .w = 960, .h = 860 },
        .min_size = .{ .w = 420, .h = 480 },
        .vsync = true,
        .title = "Tishtrya",
        .org = "tishtrya",
    });
    defer backend.deinit();
    var open = true;
    var win = try dvui.Window.init(@src(), init.gpa, backend.backend(), .{ .open_flag = &open, .theme = theme() });
    defer win.deinit();
    window = &win;

    var player: Player = .init(init.io, init.gpa, init.environ_map, args[1], &options.?, notify);
    defer player.deinit();
    var ui: Ui = .{ .player = &player };
    defer ui.deinit(init.gpa);
    try player.start();

    var interrupted = false;
    while (open) {
        try win.begin(win.beginWait(interrupted));
        try backend.addAllEvents(&win);
        try ui.frame(init.gpa);
        const end = try win.end(.{});
        interrupted = try backend.waitEventTimeout(win.waitTime(end));
    }
    // The thread cannot stop while it builds machine code.  Do not make the person
    // wait for it: an unfinished build leaves nothing in the cache.
    if (ui.view.phase == .loading) std.process.exit(0);
    return 0;
}

fn hasOption(args: []const [:0]const u8, name: []const u8) bool {
    for (args) |a| if (std.mem.eql(u8, a, name)) return true;
    return false;
}

pub fn theme() dvui.Theme {
    var t = dvui.Theme.builtin.adwaita_dark;
    t.focus = accent;
    t.fill = mask;
    t.text = print;
    t.border = line;
    t.window = .{ .fill = mask, .text = print, .border = line };
    t.control = .{ .fill = panel, .fill_hover = .fromHex("#23483c"), .fill_press = accent, .text = print, .text_press = mask, .border = line };
    return t;
}

pub const Ui = struct {
    player: *Player,
    /// Copied from the player, so that it never waits for drawing.
    view: View = .{},
    pixels: []dvui.Color.PMA = &.{},
    texture: ?dvui.Texture = null,
    texture_version: u64 = 0,
    ready: bool = false,
    /// Which controls the mouse or the keyboard holds now.
    held: []bool = &.{},
    keys: []bool = &.{},
    message_number: u64 = 0,

    pub fn deinit(ui: *Ui, gpa: std.mem.Allocator) void {
        gpa.free(ui.view.picture);
        gpa.free(ui.view.leds);
        gpa.free(ui.view.digits);
        gpa.free(ui.view.controls);
        gpa.free(ui.pixels);
        gpa.free(ui.held);
        gpa.free(ui.keys);
    }

    /// Copies what the player shows.
    fn look(ui: *Ui, gpa: std.mem.Allocator) !void {
        const p = ui.player;
        p.lock.lockUncancelable(p.io);
        defer p.lock.unlock(p.io);
        const v = &p.view;
        if (v.phase == .ready and !ui.ready) {
            ui.view.picture = try gpa.alloc(u8, v.picture.len);
            ui.view.leds = try gpa.alloc(bool, v.leds.len);
            ui.view.digits = try gpa.alloc(u8, v.digits.len);
            ui.view.controls = try gpa.alloc(bool, v.controls.len);
            ui.pixels = try gpa.alloc(dvui.Color.PMA, v.picture.len / 3);
            ui.held = try gpa.alloc(bool, v.controls.len);
            ui.keys = try gpa.alloc(bool, v.controls.len);
            @memset(ui.held, false);
            @memset(ui.keys, false);
            ui.ready = true;
        }
        var copy = v.*;
        copy.picture = ui.view.picture;
        copy.leds = ui.view.leds;
        copy.digits = ui.view.digits;
        copy.controls = ui.view.controls;
        if (ui.ready) {
            if (v.picture_version != ui.view.picture_version) @memcpy(copy.picture, v.picture);
            @memcpy(copy.leds, v.leds);
            @memcpy(copy.digits, v.digits);
            @memcpy(copy.controls, v.controls);
        }
        ui.view = copy;
    }

    pub fn frame(ui: *Ui, gpa: std.mem.Allocator) !void {
        try ui.look(gpa);
        const v = &ui.view;
        var page = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .both, .background = true, .color_fill = .{ .color = mask }, .padding = .all(12) });
        defer page.deinit();
        if (v.phase != .ready) return ui.waiting();
        ui.keyboard();

        ui.header();
        if (v.picture.len != 0) try ui.drawScreen() else {
            var space = dvui.box(@src(), .{}, .{ .expand = .both });
            defer space.deinit();
            dvui.labelNoFmt(@src(), if (ui.player.board == null) "No board chosen, so there is no screen (--board)" else "This design uses no screen", .{}, .{ .gravity_x = 0.5, .gravity_y = 0.5, .color_text = .{ .color = faint } });
        }
        ui.toolbar();
        ui.parts();
        ui.message();
    }

    /// The last line.  Its place is always there, so that nothing moves and no
    /// button is ever covered.
    fn message(ui: *Ui) void {
        const v = &ui.view;
        var row = dvui.box(@src(), .{}, .{ .expand = .horizontal, .min_size_content = .{ .h = 24 } });
        defer row.deinit();
        const id = row.data().id;
        if (v.message_number != ui.message_number) {
            ui.message_number = v.message_number;
            dvui.timer(id, 6_000_000);
        }
        if (dvui.timerGet(id) != null) dvui.labelNoFmt(@src(), v.message, .{}, .{ .color_text = .{ .color = accent } });
    }

    fn waiting(ui: *Ui) void {
        var middle = dvui.box(@src(), .{ .dir = .vertical }, .{ .gravity_x = 0.5, .gravity_y = 0.5, .expand = .horizontal });
        defer middle.deinit();
        if (ui.view.phase == .failed) {
            dvui.label(@src(), "The design cannot run", .{}, .{ .font = .theme(.title), .gravity_x = 0.5 });
            var text = dvui.textLayout(@src(), .{}, .{ .gravity_x = 0.5, .max_size_content = .width(600), .background = false });
            text.addText(ui.view.message, .{});
            text.deinit();
        } else {
            dvui.spinner(@src(), .{ .gravity_x = 0.5, .min_size_content = .all(40), .color_text = .{ .color = accent } });
            dvui.label(@src(), "Preparing the design", .{}, .{ .font = .theme(.title), .gravity_x = 0.5 });
            dvui.label(@src(), "The first time, a large design takes about half a minute", .{}, .{ .gravity_x = 0.5, .color_text = .{ .color = faint } });
        }
    }

    fn header(ui: *Ui) void {
        const v = &ui.view;
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        defer row.deinit();
        {
            var names = dvui.box(@src(), .{ .dir = .vertical }, .{});
            defer names.deinit();
            dvui.labelNoFmt(@src(), ui.player.design, .{}, .{ .font = .theme(.title), .padding = .{ .x = 4 } });
            dvui.labelNoFmt(@src(), if (ui.player.board) |b| b.name else "no board", .{}, .{ .color_text = .{ .color = faint }, .padding = .{ .x = 4, .h = 6 } });
        }
        var speed = dvui.box(@src(), .{ .dir = .vertical }, .{ .gravity_x = 1 });
        defer speed.deinit();
        var buffer: [80]u8 = undefined;
        dvui.labelNoFmt(@src(), speedText(&buffer, v, if (ui.player.board) |b| b.hz else 0), .{}, .{ .gravity_x = 1, .padding = .{ .w = 4, .y = 6 } });
        if (ui.player.board) |b| {
            const ms = v.clock * 1000 / b.hz;
            dvui.label(@src(), "Board time {d}.{d:0>3} s", .{ ms / 1000, ms % 1000 }, .{ .gravity_x = 1, .color_text = .{ .color = faint }, .padding = .{ .w = 4 } });
        } else dvui.label(@src(), "Clock {d}", .{v.clock}, .{ .gravity_x = 1, .color_text = .{ .color = faint } });
    }

    fn drawScreen(ui: *Ui) !void {
        var bezel = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .both, .background = true, .color_fill = .{ .color = .black }, .margin = .{ .y = 6, .h = 6 } });
        defer bezel.deinit();
        const v = &ui.view;
        if (v.pictures == 0) {
            dvui.label(@src(), "No picture yet", .{}, .{ .gravity_x = 0.5, .gravity_y = 0.5, .expand = .both, .color_text = .{ .color = faint } });
            return;
        }
        if (ui.texture == null or ui.texture_version != v.picture_version) {
            for (ui.pixels, 0..) |*to, i| to.* = .{ .r = v.picture[3 * i], .g = v.picture[3 * i + 1], .b = v.picture[3 * i + 2], .a = 255 };
            if (ui.texture) |*t| try t.update(ui.pixels) else ui.texture = try dvui.Texture.fromPixelsPMA(ui.pixels, screen.width, screen.height, .nearest);
            ui.texture_version = v.picture_version;
        }
        _ = dvui.image(@src(), .{ .source = .{ .texture = ui.texture.? }, .shrink = .ratio }, .{
            .expand = .ratio,
            .gravity_x = 0.5,
            .gravity_y = 0.5,
            .min_size_content = .{ .w = screen.width / 2, .h = screen.height / 2 },
            .label = .{ .text = "Screen of the board" },
            .tag = "screen",
        });
    }

    fn toolbar(ui: *Ui) void {
        const p = ui.player;
        const v = &ui.view;
        var row = dvui.flexbox(@src(), .{ .justify_content = .start }, .{ .expand = .horizontal });
        defer row.deinit();
        // The wider word decides the size, so that nothing jumps.
        const wide = dvui.Font.theme(.body).textSize("Continue");
        if (dvui.button(@src(), if (v.paused) "Continue" else "Pause", .{}, .{ .tag = "pause", .min_size_content = wide })) p.send(.{ .pause = !v.paused });
        const has_screen = v.picture.len != 0;
        if (has_screen and dvui.button(@src(), "Next picture", .{}, .{ .tag = "next" })) p.send(.next_picture);
        if (dvui.button(@src(), "Save point", .{}, .{ .tag = "save" })) p.send(.save);
        if (dvui.button(@src(), "Go back", .{}, .{ .tag = "load", .color_text = if (v.saved) null else .{ .color = faint.lerp(panel, 0.35) } })) p.send(.load);
        if (has_screen and dvui.button(@src(), "Save picture", .{}, .{ .tag = "picture" })) p.send(.write_picture);
        if (dvui.button(@src(), "Save recording", .{}, .{ .tag = "recording" })) p.send(.write_recording);
    }

    /// Lights, digits, switches and buttons.  The highest number is on the left,
    /// as on most boards and as in the bits of a number.
    fn parts(ui: *Ui) void {
        const b = ui.player.board orelse return;
        const v = &ui.view;
        var row = dvui.flexbox(@src(), .{ .justify_content = .start }, .{ .expand = .horizontal, .margin = .{ .y = 6 } });
        defer row.deinit();
        if (b.digits.len != 0) {
            var group: Group = undefined;
            group.init(b.digits, 0);
            defer group.deinit();
            for (0..b.digits.len) |k| {
                const i = b.digits.len - 1 - k;
                digit(b.digits[i].name, group.short(b.digits[i].name), v.digits[i], i);
            }
        }
        if (b.leds.len != 0) {
            var group: Group = undefined;
            group.init(b.leds, 1);
            defer group.deinit();
            for (0..b.leds.len) |k| {
                const i = b.leds.len - 1 - k;
                led(b.leds[i].name, group.short(b.leds[i].name), v.leds[i], i);
            }
        }
        if (b.switches.len != 0) {
            var group: Group = undefined;
            group.init(b.switches, 2);
            defer group.deinit();
            for (0..b.switches.len) |k| {
                const i = b.switches.len - 1 - k;
                ui.toggle(b.switches[i].name, group.short(b.switches[i].name), b.buttons.len + i);
            }
        }
        if (b.buttons.len != 0 or b.reset != null) {
            var group: Group = undefined;
            group.init(&.{}, 3);
            defer group.deinit();
            for (0..b.buttons.len) |k| {
                const i = b.buttons.len - 1 - k;
                ui.push(b.buttons[i].name, i);
            }
            if (b.reset != null) ui.push("Reset", ui.player.controls.len - 1);
        }
    }

    /// Pressed for as long as it is held, like a real one.
    fn push(ui: *Ui, name: []const u8, i: usize) void {
        var button: dvui.ButtonWidget = undefined;
        button.init(@src(), .{}, .{ .id_extra = i, .tag = name, .min_size_content = .{ .w = 40, .h = 26 } });
        defer button.deinit();
        button.processEvents();
        var opts = button.style();
        if (ui.view.controls[i]) opts = .{ .color_fill = .{ .color = accent }, .color_text = .{ .color = mask } };
        button.data().borderAndBackground(.{ .fill_color = opts.color_fill });
        dvui.labelNoFmt(@src(), name, .{}, opts.override(.{ .gravity_x = 0.5, .gravity_y = 0.5 }));
        button.drawFocus();
        // From the keyboard, a click has no length.  The player makes it last.
        if (button.clicked() and !ui.held[i] and !ui.keys[i]) {
            ui.set(i, true);
            ui.set(i, false);
        }
        const held = button.pressed();
        if (held != ui.held[i]) {
            ui.held[i] = held;
            if (!ui.keys[i]) ui.set(i, held);
        }
    }

    fn toggle(ui: *Ui, name: []const u8, short: []const u8, i: usize) void {
        const on = ui.view.controls[i];
        var button: dvui.ButtonWidget = undefined;
        button.init(@src(), .{}, .{ .id_extra = i, .tag = name, .background = false, .margin = .all(2), .padding = .all(4) });
        defer button.deinit();
        button.processEvents();
        var column = dvui.box(@src(), .{ .dir = .vertical }, .{});
        {
            var track = dvui.box(@src(), .{}, .{ .min_size_content = .{ .w = 20, .h = 38 }, .gravity_x = 0.5, .background = true, .color_fill = .{ .color = if (button.hovered()) .fromHex("#23483c") else panel }, .border = .all(1), .color_border = .{ .color = line } });
            defer track.deinit();
            const rs = track.data().contentRectScale();
            var knob = rs.r;
            knob.h /= 2;
            if (!on) knob.y += knob.h;
            knob.fill(.all(2 * rs.s), .{ .color = .{ .color = if (on) accent else faint } });
        }
        dvui.labelNoFmt(@src(), short, .{}, .{ .gravity_x = 0.5, .padding = .{ .y = 2 }, .font = small() });
        column.deinit();
        button.drawFocus();
        if (button.clicked()) ui.set(i, !on);
    }

    fn set(ui: *Ui, i: usize, on: bool) void {
        ui.view.controls[i] = on;
        ui.player.send(.{ .set = .{ .control = i, .on = on } });
    }

    fn keyboard(ui: *Ui) void {
        const p = ui.player;
        for (dvui.events()) |*e| {
            if (e.handled or e.evt != .key) continue;
            const key = e.evt.key;
            if (key.mod.control() or key.mod.alt()) continue;
            const number = @as(i32, @intFromEnum(key.code)) - @intFromEnum(dvui.enums.Key.zero);
            if (number >= 0 and number <= 9) {
                const board = p.board orelse continue;
                for (board.buttons, 0..) |*b, i| if (numberOf(b.name) == number) {
                    e.handled = true;
                    const on = key.action != .up;
                    if (key.action == .repeat or on == ui.keys[i]) break;
                    ui.keys[i] = on;
                    if (!ui.held[i]) ui.set(i, on);
                    break;
                };
            } else if (key.action == .down and key.code == .space) {
                e.handled = true;
                p.send(.{ .pause = !ui.view.paused });
            } else if (key.action == .down and key.code == .n and ui.view.picture.len != 0) {
                e.handled = true;
                p.send(.next_picture);
            }
        }
    }
};

/// The number at the end of a name: 2 for KEY2.
fn numberOf(name: []const u8) ?i32 {
    const digits = std.mem.trimStart(u8, name, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_[");
    return std.fmt.parseInt(i32, std.mem.trimEnd(u8, digits, "]"), 10) catch null;
}

fn speedText(buffer: []u8, v: *const View, hz: u64) []const u8 {
    if (v.paused) return "Paused";
    if (v.speed == 0) return "Starting";
    const million = v.speed / 1e6;
    if (hz == 0) return std.fmt.bufPrint(buffer, "{d:.2} million clocks per second", .{million}) catch "";
    const times = @as(f64, @floatFromInt(hz)) / v.speed;
    if (times < 1.03) return "Real speed";
    return std.fmt.bufPrint(buffer, "{d:.1} times slower than the real board", .{times}) catch "";
}

fn small() dvui.Font {
    const f = dvui.Font.theme(.body);
    return f.withSize(f.size * 0.85);
}

/// Parts of one kind, which stay together when the window is narrow.  If all are
/// called LEDR0, LEDR1, ... the group says LEDR and each part only its number.
const Group = struct {
    outer: *dvui.BoxWidget,
    row: *dvui.BoxWidget,
    prefix: []const u8,

    fn init(g: *Group, list: []const tishtrya.board.Part, id: usize) void {
        g.prefix = if (list.len > 1) prefixOf(list[0].name) else "";
        for (list) |p| if (!std.mem.eql(u8, prefixOf(p.name), g.prefix)) {
            g.prefix = "";
        };
        g.outer = dvui.box(@src(), .{ .dir = .vertical }, .{ .id_extra = id, .margin = .{ .w = 14, .h = 6 } });
        if (list.len != 0) dvui.labelNoFmt(@src(), g.prefix, .{}, .{ .padding = .{ .x = 4 }, .font = small(), .color_text = .{ .color = faint } });
        g.row = dvui.box(@src(), .{ .dir = .horizontal }, .{});
    }
    fn deinit(g: *Group) void {
        g.row.deinit();
        g.outer.deinit();
    }
    fn short(g: *const Group, name: []const u8) []const u8 {
        return name[g.prefix.len..];
    }
};

/// LEDR for LEDR3, and nothing for names without a number.
fn prefixOf(name: []const u8) []const u8 {
    const text = std.mem.trimEnd(u8, name, "0123456789");
    return if (text.len == name.len) "" else text;
}

fn led(name: []const u8, short: []const u8, on: bool, i: usize) void {
    var column = dvui.box(@src(), .{ .dir = .vertical }, .{ .id_extra = i, .padding = .all(4), .min_size_content = .{ .w = 18 }, .tag = name });
    defer column.deinit();
    var lamp = dvui.box(@src(), .{}, .{ .min_size_content = .{ .w = 14, .h = 14 }, .gravity_x = 0.5, .margin = .{ .y = 12 } });
    const rs = lamp.data().contentRectScale();
    rs.r.fill(.all(rs.r.w / 2), .{ .color = .{ .color = if (on) lit else unlit } });
    lamp.deinit();
    dvui.labelNoFmt(@src(), short, .{}, .{ .gravity_x = 0.5, .padding = .{ .y = 4 }, .font = small(), .color_text = .{ .color = if (on) print else faint } });
}

/// Seven segments and the point, drawn as bars.
fn digit(name: []const u8, short: []const u8, segments: u8, i: usize) void {
    var column = dvui.box(@src(), .{ .dir = .vertical }, .{ .id_extra = i, .padding = .all(4), .tag = name });
    defer column.deinit();
    {
        var glass = dvui.box(@src(), .{}, .{ .min_size_content = .{ .w = 26, .h = 40 }, .padding = .all(5), .background = true, .color_fill = .{ .color = .black }, .gravity_x = 0.5 });
        defer glass.deinit();
        const rs = glass.data().contentRectScale();
        const t: f32 = 4;
        const w: f32 = 20;
        const h: f32 = 40;
        const half = (h - t) / 2;
        // a, b, c, d, e, f, g, point
        const bars = [8]dvui.Rect{
            .{ .x = t, .y = 0, .w = w - 2 * t, .h = t },
            .{ .x = w - t, .y = t, .w = t, .h = half - t },
            .{ .x = w - t, .y = half + t, .w = t, .h = half - t },
            .{ .x = t, .y = h - t, .w = w - 2 * t, .h = t },
            .{ .x = 0, .y = half + t, .w = t, .h = half - t },
            .{ .x = 0, .y = t, .w = t, .h = half - t },
            .{ .x = t, .y = half, .w = w - 2 * t, .h = t },
            .{ .x = w + 2, .y = h - t, .w = t, .h = t },
        };
        for (bars, 0..) |bar, k| {
            const on = segments >> @intCast(k) & 1 != 0;
            rs.rectToPhysical(bar).fill(.all(0), .{ .color = .{ .color = if (on) lit else unlit.lerp(.black, 0.4) } });
        }
    }
    dvui.labelNoFmt(@src(), short, .{}, .{ .gravity_x = 0.5, .padding = .{ .y = 2 }, .font = small(), .color_text = .{ .color = faint } });
}

test "numbers of buttons" {
    try std.testing.expectEqual(2, numberOf("KEY2").?);
    try std.testing.expectEqual(3, numberOf("KEY[3]").?);
    try std.testing.expectEqual(null, numberOf("btnC"));
}
