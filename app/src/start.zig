//! What the window shows without an open project: three doors, and the projects from before.
const std = @import("std");
const dvui = @import("dvui");
const tishtrya = @import("tishtrya");
const look = @import("look.zig");
const Ui = @import("window.zig").Ui;

/// Projects and boards on the disk, read again when something changed.
pub const Lists = struct {
    arena: std.heap.ArenaAllocator,
    old: bool = true,
    recent: []const tishtrya.project.Recent = &.{},
    boards: []const tishtrya.project.BoardInfo = &.{},

    pub fn read(l: *Lists, ui: *Ui) void {
        if (!l.old) return;
        l.old = false;
        _ = l.arena.reset(.retain_capacity);
        const a = l.arena.allocator();
        l.recent = ui.host.place.recent(a) catch &.{};
        l.boards = ui.host.place.boards(a) catch &.{};
    }
};

pub fn show(ui: *Ui) void {
    const c = look.c;
    ui.lists.read(ui);
    var scroll = dvui.scrollArea(@src(), .{}, .{ .expand = .both, .background = false });
    defer scroll.deinit();
    const w = scroll.data().contentRect().w;
    const narrow = w < 900;
    var middle = dvui.box(@src(), .{ .dir = if (narrow) .vertical else .horizontal }, .{ .gravity_x = 0.5, .gravity_y = 0.5, .padding = .all(20) });
    defer middle.deinit();
    {
        var left = dvui.box(@src(), .{ .dir = .vertical }, .{ .gravity_y = 0.5, .min_size_content = .{ .w = look.em(260), .h = 0 }, .max_size_content = .width(look.em(300)), .margin = .{ .w = if (narrow) 0 else 70, .h = if (narrow) 24 else 0 } });
        defer left.deinit();
        look.logo(@src(), look.em(if (narrow) 90 else 190));
        const f = look.title();
        look.text(@src(), "Tishtrya", .{ .font = f.withSize(f.size * 2.4), .pad = .{ .y = 14, .h = 4 } });
        look.paragraph(@src(), "Write VHDL and see it run on a board that you do not need to own.", .{ .color = c.dim, .font = f.withSize(f.size * 1.06).withWeight(.normal) });
    }
    var right = dvui.box(@src(), .{ .dir = .vertical }, .{ .gravity_y = 0.5, .min_size_content = .{ .w = look.em(560), .h = 0 }, .max_size_content = .width(look.em(560)) });
    defer right.deinit();
    if (ui.now.phase == .working) return working(ui);
    {
        var doors = dvui.box(@src(), .{ .dir = .horizontal }, .{});
        defer doors.deinit();
        if (door("New project", "Ctrl+N", .plus, 158, 132, false, 0)) ui.act(.new);
        if (door("Open VHDL files", "Ctrl+O", .folder, 190, 160, true, 1)) ui.act(.open);
        if (door("Choose a pin file", "Ctrl+Shift+O", .chip, 158, 132, false, 2)) ui.act(.pins);
    }
    look.text(@src(), "You can also drop files anywhere in this window.", .{ .color = c.dim, .pad = .{ .y = 12, .h = 6 } });
    if (ui.now.phase == .failed) trouble(ui);

    if (ui.lists.recent.len != 0) {
        look.text(@src(), "Your projects", .{ .font = look.title(), .pad = .{ .y = 22, .h = 8 } });
        for (ui.lists.recent, 0..) |*r, i| {
            if (i == 8) break;
            look.line(@src(), i);
            project(ui, r, i);
        }
    }
    look.text(@src(), "Or in a terminal:", .{ .color = c.dim, .pad = .{ .y = 26, .h = 6 } });
    var frame = dvui.box(@src(), .{}, .{ .expand = .horizontal, .background = true, .color_fill = look.plain(c.input), .border = .all(1), .color_border = look.plain(c.line), .corners = .all(5), .padding = .all(12) });
    defer frame.deinit();
    look.text(@src(), "tishtrya open ball.vhd --board logix1.ucf", .{ .font = look.mono() });
}

fn working(ui: *Ui) void {
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{});
    dvui.spinner(@src(), .{ .min_size_content = .all(28), .gravity_y = 0.5, .color_text = look.plain(look.c.chosen) });
    look.text(@src(), ui.now.message, .{ .font = look.title(), .pad = .{ .x = 14 } });
    row.deinit();
}

fn trouble(ui: *Ui) void {
    const c = look.c;
    var box = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .horizontal, .background = true, .color_fill = look.plain(c.panel), .border = .all(1), .color_border = look.plain(c.chosen), .corners = .all(5), .padding = .all(12), .margin = .{ .y = 8 }, .tag = "trouble" });
    defer box.deinit();
    look.text(@src(), "That did not work", .{ .font = look.strong(), .color = c.chosen, .pad = .{ .h = 6 } });
    var scroll = dvui.scrollArea(@src(), .{}, .{ .expand = .horizontal, .background = false, .max_size_content = .height(look.em(170)) });
    defer scroll.deinit();
    look.paragraph(@src(), ui.now.message, .{ .font = look.smallMono() });
}

fn project(ui: *Ui, r: *const tishtrya.project.Recent, i: usize) void {
    const c = look.c;
    const h = look.body().lineHeight() + 14;
    var row = dvui.box(@src(), .{}, .{ .id_extra = i, .expand = .horizontal, .min_size_content = .height(h) });
    defer row.deinit();
    const w = row.data().contentRect().w;
    const tag = std.fmt.allocPrint(ui.arena, "project {s}", .{r.name}) catch "";
    var b: dvui.ButtonWidget = undefined;
    b.init(@src(), .{}, .{ .rect = .{ .w = @max(1, w - 74), .h = h }, .background = false, .margin = .{}, .padding = .{}, .tag = tag });
    b.processEvents();
    const color = if (b.hovered()) c.chosen else c.ink;
    var columns = [_]struct { f32, f32, []const u8, dvui.Color, dvui.Font }{
        .{ 0, 0.42, r.name, color, look.strong() },
        .{ 0.42, 0.36, std.fmt.allocPrint(ui.arena, "{s}{s}{d} MHz", .{ r.board, if (r.board.len == 0) "" else ", ", @as(f64, @floatFromInt(r.hz)) / 1e6 }) catch "", c.dim, look.small() },
        .{ 0.78, 0.22, "", c.signal, look.small() },
    };
    if (r.hz == 0) columns[1][2] = "no board";
    if (r.speed > 0 and r.hz != 0) {
        const times = @as(f64, @floatFromInt(r.hz)) / r.speed;
        columns[2][2] = if (times < 1.03) "Real speed" else std.fmt.allocPrint(ui.arena, "{d:.1} times slower", .{times}) catch "";
    }
    for (columns, 0..) |x, k| {
        var cell = dvui.box(@src(), .{}, .{ .id_extra = k, .rect = .{ .x = x[0] * (w - 74), .w = @max(1, x[1] * (w - 74) - 6), .h = h } });
        defer cell.deinit();
        look.text(@src(), x[2], .{ .y = 0.5, .font = x[4], .color = x[3] });
    }
    b.drawFocus();
    if (b.clicked()) ui.host.later(.{ .do = "open", .paths = &[_][]const u8{r.dir} });
    b.deinit();
    if (look.link(@src(), "Remove", .{ .x = 1, .y = 0.5, .font = look.small(), .color = c.edge, .tag = std.fmt.allocPrint(ui.arena, "forget {s}", .{r.name}) catch "" })) {
        ui.host.later(.{ .do = "forget", .name = r.dir });
        ui.lists.old = true;
        ui.say("Removed from this list. The files are still there");
    }
}

fn door(name: []const u8, key: []const u8, icon: look.Icon, w: f32, h: f32, main: bool, id: usize) bool {
    const c = look.c;
    const s = look.em(1);
    var b: dvui.ButtonWidget = undefined;
    b.init(@src(), .{}, .{ .id_extra = id, .tag = name, .background = false, .margin = .{ .w = 14 }, .padding = .{}, .gravity_y = 1, .min_size_content = .{ .w = w * s, .h = h * s } });
    defer b.deinit();
    b.processEvents();
    var rs = b.data().contentRectScale();
    rs.s *= s;
    const fill = if (main) c.chosen else c.button;
    const ink = if (main) c.on_chosen else c.ink;
    look.door(rs, w, h, true, if (b.hovered()) fill.lerp(if (main) c.ink else c.edge, 0.2) else fill, ink);
    const top = h * 0.36;
    var place = rs;
    place.r = rs.rectToPhysical(.{ .x = w / 2 - 12, .y = top, .w = 24, .h = 24 });
    look.icon(place, icon, ink);
    var column = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .horizontal });
    defer column.deinit();
    _ = dvui.spacer(@src(), .{ .min_size_content = .height((top + 29) * s) });
    look.text(@src(), name, .{ .font = look.strong(), .color = ink, .x = 0.5, .wide = true });
    look.text(@src(), key, .{ .font = look.smallMono(), .color = ink.opacity(0.85), .x = 0.5, .wide = true, .pad = .{ .y = 4 } });
    b.drawFocus();
    return b.clicked();
}
