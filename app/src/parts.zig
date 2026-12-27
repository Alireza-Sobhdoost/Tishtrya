// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! The page of the board: its screen, digits, lights, switches and buttons, and what the
//! chosen one is connected to.  Only what the design uses is there.
const std = @import("std");
const dvui = @import("dvui");
const tishtrya = @import("tishtrya");
const look = @import("look.zig");
const Ui = @import("window.zig").Ui;
const dialogs = @import("dialogs.zig");
const board = tishtrya.board;
const screen = tishtrya.screen;
const Chosen = tishtrya.host.Chosen;
const Rect = dvui.Rect;

pub fn show(ui: *Ui, area: Rect) !void {
    if (area.w < 10 or area.h < 10) return;
    const has_screen = ui.view.picture.len != 0;
    const gap: f32 = 16;
    const inner = Rect{ .x = gap, .y = gap, .w = area.w - 2 * gap, .h = area.h - 2 * gap };
    // With another page below there is less height, so the chosen part goes beside.
    const beside = ui.now.page != .board and area.w > 900 or !has_screen and area.w > 700;
    if (has_screen and area.w < 700) {
        const h = @min(inner.h * 0.5, inner.w * 3 / 4);
        try drawScreen(ui, .{ .x = gap, .y = gap, .w = inner.w, .h = h });
        return column(ui, 1, .{ .x = gap, .y = gap + h + 8, .w = inner.w, .h = inner.h - h - 8 }, true, true);
    }
    var left: f32 = gap;
    if (has_screen) {
        const share: f32 = if (beside) 0.36 else 0.535;
        const w = @min(inner.w * share, inner.h * 4 / 3);
        try drawScreen(ui, .{ .x = gap, .y = gap, .w = w, .h = @min(inner.h, w * 3 / 4) });
        left += w + gap;
    }
    const right = area.w - gap - left;
    if (!beside) return column(ui, 1, .{ .x = left, .y = gap, .w = right, .h = inner.h }, true, true);
    const table_w = @max(250, right * @as(f32, if (has_screen) 0.36 else 0.42));
    column(ui, 1, .{ .x = left, .y = gap, .w = right - table_w - gap, .h = inner.h }, true, false);
    column(ui, 2, .{ .x = left + right - table_w, .y = gap, .w = table_w, .h = inner.h }, false, true);
}

fn column(ui: *Ui, id: usize, rect: Rect, with_parts: bool, with_table: bool) void {
    var scroll = dvui.scrollArea(@src(), .{}, .{ .id_extra = id, .rect = rect, .background = false });
    defer scroll.deinit();
    if (with_parts) rows(ui);
    if (with_parts and with_table) _ = dvui.spacer(@src(), .{ .min_size_content = .height(18) });
    if (with_table) details(ui);
}

fn drawScreen(ui: *Ui, rect: Rect) !void {
    var frame = dvui.box(@src(), .{}, .{ .rect = rect, .background = true, .color_fill = look.plain(.black), .border = .all(1), .color_border = look.plain(if (ui.now.chosen == .screen) look.c.chosen else look.c.line), .corners = .all(4), .tag = "screen" });
    defer frame.deinit();
    const v = &ui.view;
    if (dvui.clicked(frame.data(), .{})) choose(ui, .screen);
    if (v.pictures == 0) return look.text(@src(), "No picture yet", .{ .x = 0.5, .y = 0.5, .color = .fromHex("#A9B1BF") });
    if (ui.texture == null or ui.texture_version != v.picture_version) {
        for (ui.pixels, 0..) |*to, i| to.* = .{ .r = v.picture[3 * i], .g = v.picture[3 * i + 1], .b = v.picture[3 * i + 2], .a = 255 };
        if (ui.texture) |*t| try t.update(ui.pixels) else ui.texture = try dvui.Texture.fromPixelsPMA(ui.pixels, screen.width, screen.height, .linear);
        ui.texture_version = v.picture_version;
    }
    var rs = frame.data().contentRectScale();
    rs.r = rs.r.insetAll(rs.s);
    // The picture keeps its shape.
    const fit = @min(rs.r.w / screen.width, rs.r.h / screen.height);
    const w = fit * screen.width;
    const h = fit * screen.height;
    rs.r = .{ .x = rs.r.x + (rs.r.w - w) / 2, .y = rs.r.y + (rs.r.h - h) / 2, .w = w, .h = h };
    dvui.renderTexture(ui.texture.?, rs, .{}) catch {};
    if (ui.now.page == .waves and v.paused) if (v.position) |p| if (p[0] < screen.width and p[1] < screen.height) {
        const x = rs.r.x + (@as(f32, @floatFromInt(p[0])) + 0.5) * fit;
        const y = rs.r.y + (@as(f32, @floatFromInt(p[1])) + 0.5) * fit;
        const gold: dvui.Color = .fromHex("#FFC24A");
        const t = @max(1, @round(rs.s));
        (Rect.Physical{ .x = @round(x - t / 2), .y = rs.r.y, .w = t, .h = h }).fill(.{}, .{ .color = look.plain(gold) });
        (Rect.Physical{ .x = rs.r.x, .y = @round(y - t / 2), .w = w, .h = t }).fill(.{}, .{ .color = look.plain(gold) });
    };
}

fn choose(ui: *Ui, what: Chosen) void {
    ui.host.later(.{ .do = "show", .part = @tagName(what) });
}

/// One kind of parts: its name at the left, then what `inside` draws.
const Row = struct {
    outer: *dvui.BoxWidget,
    inside: *dvui.FlexBoxWidget,

    fn init(r: *Row, ui: *Ui, name: []const u8, what: ?Chosen, id: usize) void {
        if (id != 0) look.line(@src(), id);
        // With another page below there is less height.
        const room: f32 = if (ui.now.page == .board) 14 else 6;
        r.outer = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = id, .expand = .horizontal, .padding = .{ .y = if (id == 0) 2 else room, .h = room } });
        var label = dvui.box(@src(), .{}, .{ .min_size_content = .{ .w = look.em(80), .h = 0 }, .max_size_content = .width(look.em(80)), .gravity_y = 0.5 });
        const tag = std.fmt.allocPrint(ui.arena, "part {s}", .{name}) catch "";
        if (what) |x| {
            if (look.link(@src(), name, .{ .font = look.strong(), .color = if (ui.now.chosen == x) look.c.chosen else look.c.ink, .tag = tag })) choose(ui, x);
        } else look.text(@src(), name, .{ .font = look.strong() });
        label.deinit();
        r.inside = dvui.flexbox(@src(), .{ .justify_content = .start }, .{ .expand = .horizontal, .gravity_y = 0.5 });
    }
    fn deinit(r: *Row) void {
        r.inside.deinit();
        r.outer.deinit();
    }
};

fn rows(ui: *Ui) void {
    const v = &ui.view;
    var n: usize = 0;
    if (ui.player.?.board) |b| {
        if (b.digits.len != 0) {
            var row: Row = undefined;
            row.init(ui, "Digits", .digits, n);
            defer row.deinit();
            n += 1;
            const count: f32 = @floatFromInt(b.digits.len);
            const s = look.em(1.22);
            var glass = dvui.box(@src(), .{}, .{ .min_size_content = .{ .w = count * 30 * s - 4, .h = 44 * s }, .padding = .{ .x = 13, .y = 11, .w = 11, .h = 11 }, .background = true, .color_fill = look.plain(look.glass), .border = .all(1), .color_border = look.plain(look.c.line), .corners = .all(5), .tag = "digits" });
            defer glass.deinit();
            const rs = glass.data().contentRectScale();
            for (0..b.digits.len) |k| {
                const i = b.digits.len - 1 - k;
                var one = rs;
                one.r = rs.rectToPhysical(.{ .x = @as(f32, @floatFromInt(k)) * 30 * s, .w = 28 * s, .h = 44 * s });
                one.s = rs.s * s;
                look.digit(one, v.digits[i]);
            }
        }
        if (b.leds.len != 0) {
            var row: Row = undefined;
            row.init(ui, "Lights", .lights, n);
            defer row.deinit();
            n += 1;
            const names = Names.of(b.leds);
            for (0..b.leds.len) |k| {
                const i = b.leds.len - 1 - k;
                lamp(b.leds[i].name, names.short(b.leds[i].name), v.leds[i], i);
            }
        }
        if (b.switches.len != 0) {
            var row: Row = undefined;
            row.init(ui, "Switches", .switches, n);
            defer row.deinit();
            n += 1;
            const names = Names.of(b.switches);
            for (0..b.switches.len) |k| {
                const i = b.switches.len - 1 - k;
                toggle(ui, b.switches[i].name, names.short(b.switches[i].name), b.buttons.len + i);
            }
        }
        if (b.buttons.len != 0 or b.reset != null) {
            var row: Row = undefined;
            row.init(ui, "Buttons", .buttons, n);
            defer row.deinit();
            n += 1;
            for (0..b.buttons.len) |k| {
                const i = b.buttons.len - 1 - k;
                push(ui, b.buttons[i].name, job(ui, &b.buttons[i]), i);
            }
            if (b.reset) |*r| push(ui, r.name, "reset", ui.player.?.controls.len - 1);
        }
    }
    var row: Row = undefined;
    row.init(ui, "More", null, n);
    defer row.deinit();
    for ([_]struct { Chosen, []const u8 }{ .{ .design, "Your design" }, .{ .screen, "Screen" }, .{ .clock, "Clock" } }, 0..) |x, i| {
        if (x[0] == .screen and v.picture.len == 0) continue;
        if (look.link(@src(), x[1], .{ .id = i, .pad = .{ .w = 20, .y = 4, .h = 4 }, .color = if (ui.now.chosen == x[0]) look.c.chosen else look.c.ink })) choose(ui, x[0]);
    }
}

/// What the design calls a button, if the board calls it something else.
fn job(ui: *Ui, p: *const board.Part) []const u8 {
    const name = portName(ui, true, p.pin, 0);
    return if (same(name, p.name)) "" else name;
}

/// KEY[0], KEY0 and key_0 are the same.
fn same(a: []const u8, b: []const u8) bool {
    var i: usize = 0;
    var j: usize = 0;
    while (true) {
        while (i < a.len and !std.ascii.isAlphanumeric(a[i])) i += 1;
        while (j < b.len and !std.ascii.isAlphanumeric(b[j])) j += 1;
        if (i == a.len or j == b.len) return i == a.len and j == b.len;
        if (std.ascii.toLower(a[i]) != std.ascii.toLower(b[j])) return false;
        i += 1;
        j += 1;
    }
}

/// Pressed for as long as it is held, like a real one.
fn push(ui: *Ui, name: []const u8, does: []const u8, i: usize) void {
    // Beside the waves there is less room, and five buttons should stay in one row.
    const tight = ui.now.page != .board;
    const side: f32 = if (tight) 6 else 10;
    var b: dvui.ButtonWidget = undefined;
    b.init(@src(), .{}, .{ .id_extra = i, .tag = name, .margin = .{ .w = if (tight) 6 else 10, .y = 3, .h = 3 }, .padding = .{ .x = side, .w = side, .y = 5, .h = 5 }, .min_size_content = .{ .w = look.em(if (tight) 42 else 46), .h = look.em(36) }, .border = .all(1), .color_border = look.plain(if (ui.view.controls[i]) look.c.chosen else look.c.edge) });
    defer b.deinit();
    b.processEvents();
    var opts = b.style();
    if (ui.view.controls[i]) opts = .{ .color_fill = look.plain(look.c.chosen), .color_text = look.plain(look.c.on_chosen) };
    b.data().borderAndBackground(.{ .fill_color = opts.color_fill });
    {
        var middle = dvui.box(@src(), .{ .dir = .vertical }, .{ .gravity_x = 0.5, .gravity_y = 0.5 });
        defer middle.deinit();
        const color = if (opts.color_text) |x| x.toColor() else look.c.ink;
        look.text(@src(), name, .{ .font = look.strong(), .color = color, .x = 0.5, .wide = true });
        if (does.len != 0) look.text(@src(), does, .{ .font = look.small(), .color = color, .x = 0.5, .wide = true });
    }
    b.drawFocus();
    // From the keyboard, a click has no length.  The player makes it last.
    if (b.clicked() and !ui.held[i] and !ui.keys[i]) {
        ui.set(i, true);
        ui.set(i, false);
    }
    const held = b.pressed();
    if (held != ui.held[i]) {
        ui.held[i] = held;
        if (!ui.keys[i]) ui.set(i, held);
    }
}

fn toggle(ui: *Ui, name: []const u8, short: []const u8, i: usize) void {
    const on = ui.view.controls[i];
    const c = look.c;
    var b: dvui.ButtonWidget = undefined;
    b.init(@src(), .{}, .{ .id_extra = i, .tag = name, .background = false, .margin = .{ .w = 4 }, .padding = .all(3) });
    defer b.deinit();
    b.processEvents();
    var middle = dvui.box(@src(), .{ .dir = .vertical }, .{ .min_size_content = .{ .w = look.em(26), .h = 0 } });
    {
        var track = dvui.box(@src(), .{}, .{ .min_size_content = .{ .w = look.em(18), .h = look.em(38) }, .padding = .all(1), .gravity_x = 0.5, .background = true, .color_fill = look.plain(if (on) c.chosen else c.input), .border = .all(1), .color_border = look.plain(if (on) c.chosen else if (b.hovered()) c.ink else c.edge), .corners = .all(4) });
        defer track.deinit();
        const rs = track.data().contentRectScale();
        var knob = rs.r;
        knob.h *= 0.46;
        if (!on) knob.y += rs.r.h - knob.h;
        knob.fill(look.round(2 * rs.s), .{ .color = look.plain(if (on) c.on_chosen else c.edge) });
    }
    look.text(@src(), short, .{ .font = look.smallMono(), .color = c.dim, .x = 0.5, .wide = true, .pad = .{ .y = 3 } });
    middle.deinit();
    b.drawFocus();
    if (b.clicked()) {
        ui.set(i, !on);
        choose(ui, .switches);
    }
}

fn lamp(name: []const u8, short: []const u8, on: bool, i: usize) void {
    var middle = dvui.box(@src(), .{ .dir = .vertical }, .{ .id_extra = i, .margin = .{ .w = 4 }, .padding = .all(3), .min_size_content = .{ .w = look.em(26), .h = 0 }, .tag = name });
    defer middle.deinit();
    _ = dvui.spacer(@src(), .{ .min_size_content = .{ .w = look.em(22), .h = look.em(12) }, .gravity_x = 0.5, .background = true, .color_fill = look.plain(if (on) look.lit else look.c.button), .corners = .all(3) });
    look.text(@src(), short, .{ .font = look.smallMono(), .color = look.c.dim, .x = 0.5, .wide = true, .pad = .{ .y = 3 } });
}

/// If all are called LEDR0, LEDR1, ... each one only needs its number.
const Names = struct {
    prefix: []const u8 = "",
    fn of(list: []const board.Part) Names {
        if (list.len < 2) return .{};
        const prefix = prefixOf(list[0].name);
        for (list) |p| if (!std.mem.eql(u8, prefixOf(p.name), prefix)) return .{};
        return .{ .prefix = prefix };
    }
    fn short(n: Names, name: []const u8) []const u8 {
        return name[n.prefix.len..];
    }
};

/// LEDR for LEDR3, and nothing for names without a number.
fn prefixOf(name: []const u8) []const u8 {
    const text = std.mem.trimEnd(u8, name, "0123456789");
    return if (text.len == name.len) "" else text;
}

/// The number at the end of a name: 2 for KEY2.
pub fn numberOf(name: []const u8) ?i32 {
    const digits = std.mem.trimStart(u8, name, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_[");
    return std.fmt.parseInt(i32, std.mem.trimEnd(u8, digits, "]"), 10) catch null;
}

// The chosen part

const Line = struct { name: []const u8, place: []const u8, value: []const u8 };

const Lines = struct {
    ui: *Ui,
    list: std.ArrayList(Line) = .empty,

    fn add(l: *Lines, name: []const u8, place: []const u8, value: []const u8) void {
        l.list.append(l.ui.arena, .{ .name = name, .place = place, .value = value }) catch {};
    }

    /// Every signal at these pins.  Many bits of one port become one line.
    fn pins(l: *Lines, input: bool, list: []const board.Pin) void {
        var i = list.len;
        while (i > 0) {
            i -= 1;
            var low = list[i];
            var bits = low.width;
            // Together with neighbours, which are in order.
            while (i > 0 and list[i - 1].port == low.port and list[i - 1].shift + list[i - 1].width == low.shift and list.len > 6) {
                i -= 1;
                low = list[i];
                bits += low.width;
            }
            l.pin(input, .{ .port = low.port, .shift = low.shift, .width = bits });
        }
    }

    fn pin(l: *Lines, input: bool, p: board.Pin) void {
        const a = l.ui.arena;
        const levels = if (input) l.ui.view.inputs else l.ui.view.outputs;
        const value = (levels[p.port] & p.mask()) >> p.shift;
        const text = if (p.width == 1) (if (value != 0) "1" else "0") else blk: {
            const digits = a.alloc(u8, p.width) catch return;
            for (digits, 0..) |*d, k| d.* = if (value >> @intCast(p.width - 1 - k) & 1 != 0) '1' else '0';
            break :blk digits;
        };
        l.add(portName(l.ui, input, p, null), l.places(input, p), text);
    }

    fn places(l: *Lines, input: bool, p: board.Pin) []const u8 {
        const b = l.ui.player.?.board.?;
        const a = l.ui.arena;
        const first = b.place(input, p.port, p.shift) orelse return if (p.width == 1) "pin" else std.fmt.allocPrint(a, "{d} pins", .{p.width}) catch "";
        if (p.width == 1) return first;
        if (p.width > 3) return std.fmt.allocPrint(a, "{d} pins", .{p.width}) catch "";
        var out: std.ArrayList(u8) = .empty;
        for (0..p.width) |k| out.print(a, "{s}{s}", .{ if (k == 0) "" else ", ", b.place(input, p.port, p.shift + @as(u32, @intCast(k))) orelse "?" }) catch {};
        return out.items;
    }
};

/// The name in the design: KEY[2], or only HS for a port with one bit.
fn portName(ui: *Ui, input: bool, p: board.Pin, _: ?u32) []const u8 {
    const player = ui.player.?;
    const name = (if (input) player.input_names else player.output_names)[p.port];
    const all = width(ui, input, p.port);
    if (all == p.width) return name;
    if (p.width == 1) return std.fmt.allocPrint(ui.arena, "{s}[{d}]", .{ name, p.shift }) catch name;
    return std.fmt.allocPrint(ui.arena, "{s}[{d}:{d}]", .{ name, p.shift + p.width - 1, p.shift }) catch name;
}

fn width(ui: *Ui, input: bool, port: u32) u32 {
    const n = ui.player.?.netlist orelse return 1;
    const name = (if (input) ui.player.?.input_names else ui.player.?.output_names)[port];
    for (n.ports) |*p| if (std.mem.eql(u8, p.name, name)) return @intCast(p.bits.len);
    return 1;
}

/// The names of the ports that belong to the chosen part, for the waves.
pub fn belongs(ui: *Ui, name: []const u8) bool {
    const b = ui.player.?.board orelse return false;
    const base = name[0 .. std.mem.indexOfScalar(u8, name, '[') orelse name.len];
    for (b.links) |l| {
        const p = ui.player.?;
        const port = (if (l.input) p.input_names else p.output_names)[l.pin.port];
        if (std.ascii.eqlIgnoreCase(port, base)) return ui.now.chosen == partOf(b, l.input, l.pin);
    }
    return false;
}

/// Chooses the part that a signal belongs to.
pub fn chooseSignal(ui: *Ui, name: []const u8) void {
    const p = ui.player.?;
    const base = name[0 .. std.mem.indexOfScalar(u8, name, '[') orelse name.len];
    if (p.board) |b| for (b.links) |l| {
        const port = (if (l.input) p.input_names else p.output_names)[l.pin.port];
        if (std.ascii.eqlIgnoreCase(port, base)) return choose(ui, partOf(b, l.input, l.pin));
    };
    choose(ui, .design);
}

fn partOf(b: *const board.Board, input: bool, pin: board.Pin) Chosen {
    if (input) {
        for (b.switches) |*x| if (x.pin.port == pin.port and x.pin.mask() & pin.mask() != 0) return .switches;
        for (b.clocks) |x| if (x == pin.port) return .clock;
        return .buttons;
    }
    for (b.leds) |*x| if (x.pin.port == pin.port and x.pin.mask() & pin.mask() != 0) return .lights;
    if (b.screen) |s| for ([_]board.Pin{ s.hsync, s.vsync, s.red, s.green, s.blue }) |x| if (x.port == pin.port and x.mask() & pin.mask() != 0) return .screen;
    return .digits;
}

fn details(ui: *Ui) void {
    const p = ui.player.?;
    const a = ui.arena;
    var l: Lines = .{ .ui = ui };
    var name: []const u8 = "Your design";
    var text: []const u8 = "";
    const b = p.board orelse {
        // Without a board, the ports are all there is.
        look.text(@src(), "No board yet", .{ .font = look.title() });
        look.paragraph(@src(), "Choose a board, then its screen, buttons and lights work here.", .{ .color = look.c.dim, .pad = .{ .y = 3, .h = 10 } });
        if (look.button(@src(), "Choose a board", .{ .chosen = true, .tag = "choose board" })) ui.act(.boards);
        _ = dvui.spacer(@src(), .{ .min_size_content = .height(12) });
        for (p.input_names, 0..) |x, i| l.add(x, "input", number(a, ui.view.inputs[i]));
        for (p.output_names, 0..) |x, i| l.add(x, "output", number(a, ui.view.outputs[i]));
        return table(ui, l.list.items);
    };
    switch (ui.now.chosen) {
        .design => {
            text = std.fmt.allocPrint(a, "{d} logic cells and {d} registers. It runs {s}. These signals are inside, without a pin.", .{ p.cells, p.registers, if (ui.now.gpu.len != 0) std.fmt.allocPrint(a, "on {s}", .{ui.now.gpu}) catch "" else if (std.mem.eql(u8, ui.now.mode, "compiled")) "as machine code on the processor" else "on the processor" }) catch "";
            if (ui.trace) |*t| for (t.names, t.signals) |x, *s| {
                if (isPort(ui, x)) continue;
                const i = std.math.clamp(ui.view.clock -| t.from, 0, t.clocks() -| 1);
                l.add(x, "inside", @import("dock.zig").valueText(a, s, @intCast(i)));
            };
        },
        .screen => {
            name = "Screen";
            text = std.fmt.allocPrint(a, "{d} x {d} pixels. It has drawn {d} pictures.", .{ screen.width, screen.height, ui.view.pictures }) catch "";
            if (b.screen) |s| for ([_]board.Pin{ s.hsync, s.vsync, s.red, s.green, s.blue }) |x| l.pin(false, x);
        },
        .clock => {
            name = "Clock";
            text = std.fmt.allocPrint(a, "{d} million clocks per second.", .{@as(f64, @floatFromInt(b.hz)) / 1e6}) catch "";
            for (b.clocks) |x| l.add(p.input_names[x], b.place(true, x, 0) orelse "pin", if (ui.view.paused) "stands still" else "runs");
        },
        .digits => {
            name = "Digits";
            const shared = b.digits.len != 0 and b.digits[0].select != null;
            text = if (shared) "They share their wires and light up in turn." else "Every digit has its own wires. The first segment is at the top.";
            var i = b.digits.len;
            while (i > 0) {
                i -= 1;
                const d = &b.digits[i];
                if (d.select) |s| l.pin(false, s.pin) else l.pins(false, if (d.separate.len != 0) d.separate else &.{d.pin});
            }
            if (shared) l.pins(false, if (b.digits[0].separate.len != 0) b.digits[0].separate else &.{b.digits[0].pin});
        },
        .lights => {
            name = "Lights";
            text = activeText(b.leds, "A light is on while its signal is 0.", "A light is on while its signal is 1.");
            l.pins(false, pinsOf(a, b.leds));
        },
        .switches => {
            name = "Switches";
            text = "Click one, or press Shift and its number.";
            l.pins(true, pinsOf(a, b.switches));
        },
        .buttons => {
            name = "Buttons";
            text = activeText(b.buttons, "Click one, or press its number. A button gives 0 while it is pressed.", "Click one, or press its number. A button gives 1 while it is pressed.");
            if (b.reset) |r| text = std.fmt.allocPrint(a, "{s} {s} gives {d}.", .{ text, r.name, @intFromBool(r.active == .high) }) catch text;
            l.pins(true, pinsOf(a, b.buttons));
            if (b.reset) |r| l.pin(true, r.pin);
        },
    }
    look.text(@src(), name, .{ .font = look.title(), .tag = "chosen" });
    look.paragraph(@src(), text, .{ .color = look.c.dim, .pad = .{ .y = 3, .h = 8 } });
    table(ui, l.list.items);
    corrections(ui, b);
    if (ui.now.chosen == .design) {
        look.line(@src(), 9999);
        _ = dvui.spacer(@src(), .{ .min_size_content = .height(10) });
        var row = dvui.flexbox(@src(), .{ .justify_content = .start }, .{ .expand = .horizontal });
        defer row.deinit();
        if (look.button(@src(), "Build again", .{ .small = true })) ui.act(.build);
        _ = dvui.spacer(@src(), .{ .min_size_content = .width(8) });
        if (look.button(@src(), "Open in my editor", .{ .small = true })) ui.act(.editor);
        _ = dvui.spacer(@src(), .{ .min_size_content = .width(8) });
        if (look.button(@src(), "Another board", .{ .small = true })) ui.act(.boards);
        if (b.missing.len != 0) look.paragraph(@src(), std.fmt.allocPrint(a, "Not used by this design: {s}", .{std.mem.join(a, ", ", b.missing) catch ""}) catch "", .{ .color = look.c.dim, .pad = .{ .y = 10 } });
    }
}

/// What a pin file does not say can be guessed wrong, and the person sees that at once.
fn corrections(ui: *Ui, b: *const board.Board) void {
    const a = ui.arena;
    const list: []const board.Part = switch (ui.now.chosen) {
        .buttons => b.buttons,
        .lights => b.leds,
        .digits => b.digits,
        else => return,
    };
    if (list.len == 0 and !(ui.now.chosen == .buttons and b.reset != null)) return;
    look.line(@src(), 9998);
    look.text(@src(), "Is something the wrong way round?", .{ .color = look.c.dim, .pad = .{ .y = 10, .h = 6 } });
    var row = dvui.flexbox(@src(), .{ .justify_content = .start }, .{ .expand = .horizontal });
    defer row.deinit();
    defer {
        _ = dvui.spacer(@src(), .{ .min_size_content = .width(8) });
        if (look.button(@src(), "Show all pins", .{ .small = true, .tag = "all pins" })) ui.act(.top);
    }
    if (ui.now.chosen == .digits) {
        if (list.len > 1 and look.button(@src(), "Turn the order around", .{ .small = true, .tag = "turn digits" }))
            ui.host.later(.{ .do = "correct_board", .first_digit = "other" });
        return;
    }
    if (list.len != 0) {
        const low = list[0].active == .low;
        const names = a.alloc([]const u8, list.len) catch return;
        for (names, list) |*n, *x| n.* = x.name;
        const all = std.mem.join(a, ",", names) catch return;
        const text = if (ui.now.chosen == .lights) (if (low) "Light them at 1" else "Light them at 0") else if (low) "Make buttons give 1" else "Make buttons give 0";
        if (look.button(@src(), text, .{ .small = true, .tag = "turn level" })) turn(ui, low, all);
        _ = dvui.spacer(@src(), .{ .min_size_content = .width(8) });
    }
    if (ui.now.chosen == .buttons) if (b.reset) |r| {
        const low = r.active == .low;
        const text = std.fmt.allocPrint(a, "Make {s} give {d}", .{ r.name, @intFromBool(low) }) catch return;
        if (look.button(@src(), text, .{ .small = true, .tag = "turn reset" })) turn(ui, low, r.name);
    };
}

fn turn(ui: *Ui, now_low: bool, names: []const u8) void {
    if (now_low) ui.host.later(.{ .do = "correct_board", .high = names }) else ui.host.later(.{ .do = "correct_board", .low = names });
}

fn isPort(ui: *Ui, name: []const u8) bool {
    const p = ui.player.?;
    for ([_][]const []const u8{ p.input_names, p.output_names }) |list| for (list) |x| if (std.mem.eql(u8, x, name)) return true;
    return false;
}

fn activeText(list: []const board.Part, low: []const u8, high: []const u8) []const u8 {
    return if (list.len != 0 and list[0].active == .low) low else high;
}

fn pinsOf(a: std.mem.Allocator, list: []const board.Part) []const board.Pin {
    const to = a.alloc(board.Pin, list.len) catch return &.{};
    for (to, list) |*x, *p| x.* = p.pin;
    return to;
}

fn number(a: std.mem.Allocator, v: u64) []const u8 {
    return std.fmt.allocPrint(a, "{d}", .{v}) catch "";
}

/// Signal, pin and value.
fn table(ui: *Ui, list: []const Line) void {
    _ = ui;
    const f = look.mono();
    const h = f.lineHeight() + 11;
    for (list, 0..) |x, i| {
        look.line(@src(), i);
        var row = dvui.box(@src(), .{}, .{ .id_extra = i, .expand = .horizontal, .min_size_content = .height(h) });
        defer row.deinit();
        const rs = row.data().contentRectScale();
        const w = row.data().contentRect().w;
        const wide = f.textSize(x.value).w;
        cell(rs, 0, w * 0.42 - 6, h, x.name, look.c.ink);
        cell(rs, w * 0.42, w * 0.58 - wide - 8, h, x.place, look.c.dim);
        cell(rs, w - wide - 2, wide + 2, h, x.value, look.c.signal);
    }
}

pub fn cell(rs: dvui.RectScale, x: f32, w: f32, h: f32, text: []const u8, color: dvui.Color) void {
    if (w <= 0 or text.len == 0) return;
    const f = look.mono();
    var short = text;
    var end: usize = 0;
    if (f.textSize(text).w > w + 1) {
        _ = f.textSizeEx(text, .{ .max_width = w, .end_idx = &end });
        short = text[0..end];
    }
    const place = rs.rectToPhysical(.{ .x = x, .y = (h - f.lineHeight()) / 2, .w = w + 2, .h = f.lineHeight() });
    dvui.renderText(.{ .font = f, .text = short, .rs = .{ .r = place, .s = rs.s }, .color = color }) catch {};
}

test "numbers of buttons" {
    try std.testing.expectEqual(2, numberOf("KEY2").?);
    try std.testing.expectEqual(3, numberOf("KEY[3]").?);
    try std.testing.expectEqual(null, numberOf("btnC"));
}

test "names that differ only in how they are written" {
    try std.testing.expect(same("KEY[0]", "key0"));
    try std.testing.expect(!same("left", "PB3"));
}
