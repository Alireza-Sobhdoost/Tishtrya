// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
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
    arrows(ui);
    var scroll = dvui.scrollArea(@src(), .{}, .{ .expand = .both, .background = false });
    defer scroll.deinit();
    const all = scroll.data().contentRect();
    const narrow = all.w < look.em(1000);
    // At the same place whatever stands below the doors.
    const top = std.math.clamp((all.h - look.em(480)) / 2, look.em(28), look.em(170));
    var middle = dvui.box(@src(), .{ .dir = if (narrow) .vertical else .horizontal }, .{ .gravity_x = 0.5, .padding = .{ .x = 20, .y = top, .w = 20, .h = 20 } });
    defer middle.deinit();
    {
        // Everything on one axis, and as high as the doors with the line below them.
        var left = dvui.box(@src(), .{ .dir = .vertical }, .{ .gravity_x = if (narrow) 0.5 else 0, .min_size_content = .{ .w = look.em(290), .h = 0 }, .margin = .{ .w = if (narrow) 0 else look.em(60), .h = if (narrow) look.em(34) else 0 } });
        defer left.deinit();
        look.logo(@src(), look.em(if (narrow) 100 else 170));
        const f = look.title();
        look.text(@src(), "Tishtrya", .{ .font = f.withSize(f.size * 2.4), .x = 0.5, .pad = .{ .y = 10, .h = 6 } });
        const quiet = f.withSize(f.size * 1.06).withWeight(.normal);
        look.text(@src(), "Write VHDL and see it run on", .{ .color = c.dim, .font = quiet, .x = 0.5 });
        look.text(@src(), "a board that you do not need to own.", .{ .color = c.dim, .font = quiet, .x = 0.5, .pad = .{ .y = 3 } });
    }
    var right = dvui.box(@src(), .{ .dir = .vertical }, .{ .gravity_x = if (narrow) 0.5 else 0, .min_size_content = .{ .w = look.em(560), .h = 0 }, .max_size_content = .width(look.em(560)) });
    defer right.deinit();
    if (ui.now.phase == .working) return working(ui);
    {
        // Room above for the one that grows.
        var doors = dvui.box(@src(), .{ .dir = .horizontal }, .{ .margin = .{ .y = look.em(18) } });
        defer doors.deinit();
        var large: ?usize = null;
        const names = [_]struct { []const u8, []const u8, look.Icon, @EnumLiteral() }{ .{ "New project", "Ctrl+N", .plus, .new }, .{ "Open a folder", "Ctrl+O", .folder, .open }, .{ "Choose a pin file", "Ctrl+Shift+O", .chip, .pins } };
        inline for (names, 0..) |x, i| if (door(ui, x[0], x[1], x[2], i, &large)) ui.act(x[3]);
        if (large != ui.door) {
            ui.door = large;
            dvui.refresh(null, @src(), null);
        }
    }
    look.text(@src(), "You can also drop a folder or files anywhere in this window.", .{ .color = c.dim, .pad = .{ .y = 16, .h = 6 } });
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
    look.text(@src(), "tishtrya open my-game --board logix1.ucf", .{ .font = look.mono() });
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
    if (ui.needsTool()) {
        _ = dvui.spacer(@src(), .{ .min_size_content = .height(8) });
        if (look.button(@src(), "Settings", .{ .small = true, .chosen = true, .tag = "trouble settings" })) ui.dialog.open(ui, .settings);
    }
}

/// The end of a path says more than its beginning.
fn short(ui: *Ui, path: []const u8) []const u8 {
    const most = 34;
    const home = tishtrya.system.home(ui.host.environ);
    const from = if (home.len > 1 and std.mem.startsWith(u8, path, home)) std.fmt.allocPrint(ui.arena, "~{s}", .{path[home.len..]}) catch path else path;
    if (from.len <= most) return from;
    const cut = std.mem.indexOfScalarPos(u8, from, from.len - most, '/') orelse from.len - most;
    return std.fmt.allocPrint(ui.arena, "...{s}", .{from[cut..]}) catch from;
}

fn project(ui: *Ui, r: *const tishtrya.project.Recent, i: usize) void {
    const c = look.c;
    const h = look.body().lineHeight() + look.small().lineHeight() + 16;
    var row = dvui.box(@src(), .{}, .{ .id_extra = i, .expand = .horizontal, .min_size_content = .height(h) });
    defer row.deinit();
    const w = row.data().contentRect().w;
    // Two folders can have a design of the same name.
    const unique = for (ui.lists.recent[0..i]) |x| {
        if (std.mem.eql(u8, x.name, r.name)) break std.fs.path.basename(r.dir);
    } else r.name;
    const tag = std.fmt.allocPrint(ui.arena, "project {s}", .{unique}) catch "";
    var b: dvui.ButtonWidget = undefined;
    b.init(@src(), .{}, .{ .rect = .{ .w = @max(1, w - 74), .h = h }, .background = false, .margin = .{}, .padding = .{}, .tag = tag });
    b.processEvents();
    const color = if (b.hovered()) c.chosen else c.ink;
    var columns = [_]struct { f32, f32, []const u8, dvui.Color, dvui.Font }{
        .{ 0, 0.44, r.name, color, look.strong() },
        .{ 0.44, 0.37, std.fmt.allocPrint(ui.arena, "{s}{s}{d} MHz", .{ r.board, if (r.board.len == 0) "" else ", ", @as(f64, @floatFromInt(r.hz)) / 1e6 }) catch "", c.dim, look.small() },
        .{ 0.81, 0.19, "", c.signal, look.small() },
    };
    if (r.hz == 0) columns[1][2] = "no board";
    if (r.speed > 0 and r.hz != 0) {
        const times = @as(f64, @floatFromInt(r.hz)) / r.speed;
        columns[2][2] = if (times < 1.03) "Real speed" else std.fmt.allocPrint(ui.arena, "{d:.1} times slower", .{times}) catch "";
    }
    for (columns, 0..) |x, k| {
        var cell = dvui.box(@src(), .{}, .{ .id_extra = k, .rect = .{ .x = x[0] * (w - 74), .w = @max(1, x[1] * (w - 74) - 6), .h = h } });
        defer cell.deinit();
        if (k != 0) {
            look.text(@src(), x[2], .{ .y = 0.5, .font = x[4], .color = x[3] });
            continue;
        }
        var lines = dvui.box(@src(), .{ .dir = .vertical }, .{ .gravity_y = 0.5 });
        defer lines.deinit();
        look.text(@src(), x[2], .{ .font = x[4], .color = x[3] });
        look.text(@src(), short(ui, if (r.folder.len != 0) r.folder else r.dir), .{ .font = look.small(), .color = c.dim, .pad = .{ .y = 2 } });
    }
    b.drawFocus();
    if (b.clicked()) ui.host.later(.{ .do = "open", .paths = &[_][]const u8{r.dir} });
    b.deinit();
    if (look.link(@src(), "Remove", .{ .x = 1, .y = 0.5, .font = look.small(), .color = c.edge, .tag = std.fmt.allocPrint(ui.arena, "forget {s}", .{unique}) catch "" })) {
        ui.host.later(.{ .do = "forget", .name = r.dir });
        ui.lists.old = true;
        ui.say("Removed from this list. The files are still there");
    }
}

/// Left and right go from door to door.
fn arrows(ui: *Ui) void {
    if (ui.dialog.kind != .none) return;
    for (dvui.events()) |*e| {
        if (e.handled or e.evt != .key or e.evt.key.action == .up) continue;
        const step: usize = switch (e.evt.key.code) {
            .left => 2,
            .right => 1,
            else => continue,
        };
        const next = if (ui.door) |d| (d + step) % 3 else if (step == 1) @as(usize, 0) else 2;
        const id = ui.doors[next] orelse continue;
        e.handled = true;
        dvui.focusWidget(id, null, null);
        ui.door = next;
    }
}

const door_w = 176;
const door_h = 142;

/// The one under the mouse, or else the one with the keyboard, is larger, bold and yellow.
/// It grows out of its place, so nothing else moves.
fn door(ui: *Ui, comptime name: []const u8, key: []const u8, icon: look.Icon, comptime id: usize, large: *?usize) bool {
    const c = look.c;
    var b: dvui.ButtonWidget = undefined;
    b.init(@src(), .{}, .{ .id_extra = id, .tag = "door " ++ name, .background = false, .margin = .{ .w = if (id == 2) 0 else look.em(16) }, .padding = .{}, .min_size_content = .{ .w = look.em(door_w), .h = look.em(door_h) } });
    defer b.deinit();
    b.processEvents();
    ui.doors[id] = b.data().id;
    if (b.hovered() or large.* == null and dvui.focusedWidgetId() == b.data().id) large.* = id;
    const me = ui.door == id;
    const grown = dvui.hoverFade(b.data().id, me);
    const size = 1 + 0.12 * grown;
    const w = look.em(door_w) * size;
    const h = look.em(door_h) * size;
    var place = dvui.box(@src(), .{ .dir = .vertical }, .{ .rect = .{ .x = (look.em(door_w) - w) / 2, .y = look.em(door_h) - h, .w = w, .h = h } });
    defer place.deinit();
    var rs = place.data().contentRectScale();
    rs.s *= look.em(size);
    const ink = c.ink.lerp(c.on_chosen, grown);
    look.door(rs, door_w, door_h, true, c.button.lerp(c.chosen, grown), ink);
    var at = rs;
    at.r = rs.rectToPhysical(.{ .x = door_w / 2 - 13, .y = 48, .w = 26, .h = 26 });
    look.icon(at, icon, ink);
    _ = dvui.spacer(@src(), .{ .min_size_content = .height(look.em(80) * size) });
    const font = look.body();
    look.text(@src(), name, .{ .font = if (me) look.strong().withSize(font.size * 1.12) else font.withSize(font.size * 1.04), .color = ink, .x = 0.5, .wide = true });
    look.text(@src(), key, .{ .font = look.smallMono(), .color = ink.opacity(0.85), .x = 0.5, .wide = true, .pad = .{ .y = 5 } });
    return b.clicked();
}
