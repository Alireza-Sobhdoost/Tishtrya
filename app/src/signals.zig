// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! The signals beside the waves: all parts of the design as a tree, and a search with regular
//! expressions.  A click shows a signal as waves, another one takes it away.
const std = @import("std");
const dvui = @import("dvui");
const tishtrya = @import("tishtrya");
const look = @import("look.zig");
const parts = @import("parts.zig");
const Ui = @import("window.zig").Ui;
const Allocator = std.mem.Allocator;
const Signal = tishtrya.netlist.Signal;
const Netlist = tishtrya.netlist.Netlist;

/// More would hardly fit below each other, and each one costs time.
const most_at_once = 64;

const Part = struct {
    /// Empty for the design itself.
    path: []const u8,
    parent: usize = 0,
    level: u32 = 0,
    open: bool = false,
    signals: []const Signal = &.{},

    fn name(p: *const Part) []const u8 {
        return p.path[if (std.mem.lastIndexOfScalar(u8, p.path, '.')) |i| i + 1 else 0..];
    }
};

const Row = struct {
    part: usize,
    level: u32,
    /// Those of the part, or the one in this row.
    signals: []const Signal,
    is_part: bool = false,
};

pub const Browser = struct {
    arena: std.heap.ArenaAllocator,
    /// The design that `parts` is made from.
    of: ?*const Netlist = null,
    parts: []Part = &.{},
    hidden: bool = false,
    find: [160]u8 = @splat(0),
    wants_find: bool = false,
    /// What is in `rows`, which live in `rows_arena`.
    rows_arena: std.heap.ArenaAllocator,
    rows: []const Row = &.{},
    found_for: [160]u8 = @splat(0),
    found: usize = 0,
    /// What is wrong with the text in the field.
    why: []const u8 = "",
    stale: bool = true,

    pub fn init(gpa: Allocator) Browser {
        return .{ .arena = .init(gpa), .rows_arena = .init(gpa) };
    }
    pub fn deinit(b: *Browser) void {
        b.arena.deinit();
        b.rows_arena.deinit();
    }
    /// Another design comes, or the same one again.  What is in the field stays.
    pub fn forget(b: *Browser) void {
        _ = b.arena.reset(.free_all);
        _ = b.rows_arena.reset(.free_all);
        b.of = null;
        b.parts = &.{};
        b.rows = &.{};
        b.stale = true;
    }

    fn text(b: *const Browser) []const u8 {
        return std.mem.sliceTo(&b.find, 0);
    }

    fn update(b: *Browser, n: *const Netlist) !void {
        if (b.of != n) {
            b.forget();
            b.parts = try split(b.arena.allocator(), n.signals);
            b.of = n;
        }
        if (!std.mem.eql(u8, &b.find, &b.found_for)) b.stale = true;
        if (!b.stale) return;
        b.stale = false;
        b.found_for = b.find;
        b.why = "";
        b.found = 0;
        b.rows = &.{};
        _ = b.rows_arena.reset(.retain_capacity);
        const arena = b.rows_arena.allocator();
        var rows: std.ArrayList(Row) = .empty;
        if (b.text().len == 0) {
            if (b.parts.len != 0) try tree(b.parts, arena, &rows, 0);
        } else {
            var regex = tishtrya.regex.init(arena, b.text(), &b.why) catch |e| return if (e == error.BadRegex) {} else e;
            for (b.parts, 0..) |*p, i| {
                var fit: std.ArrayList(Signal) = .empty;
                for (p.signals) |s| if (regex.matches(s.name)) try fit.append(arena, s);
                if (fit.items.len == 0) continue;
                b.found += fit.items.len;
                try rows.append(arena, .{ .part = i, .level = 0, .signals = fit.items, .is_part = true });
                for (0..fit.items.len) |k| try rows.append(arena, .{ .part = i, .level = 1, .signals = fit.items[k..][0..1] });
            }
        }
        b.rows = rows.items;
    }
};

/// The parts inside come first, because there are few, and a design can have many signals.
fn tree(all: []const Part, arena: Allocator, rows: *std.ArrayList(Row), i: usize) !void {
    const p = &all[i];
    try rows.append(arena, .{ .part = i, .level = p.level, .signals = p.signals, .is_part = true });
    if (!p.open) return;
    for (all[i + 1 ..], i + 1..) |*x, k| if (x.parent == i) try tree(all, arena, rows, k);
    for (0..p.signals.len) |k| try rows.append(arena, .{ .part = i, .level = p.level + 1, .signals = p.signals[k..][0..1] });
}

/// Finds the parts in the names of the signals.  Each one stands after the part that it is in.
fn split(arena: Allocator, signals: []const Signal) ![]Part {
    var lists: std.StringArrayHashMapUnmanaged(std.ArrayList(Signal)) = .empty;
    try lists.put(arena, "", .empty);
    for (signals) |s| {
        var path = tishtrya.player.partOf(s.name);
        try (try lists.getOrPutValue(arena, path, .empty)).value_ptr.append(arena, s);
        // A part can have no signals of its own.
        while (path.len != 0) {
            path = tishtrya.player.partOf(path);
            _ = try lists.getOrPutValue(arena, path, .empty);
        }
    }
    const made = try arena.alloc(Part, lists.count());
    for (made, lists.keys(), lists.values()) |*p, path, *list| {
        std.mem.sort(Signal, list.items, {}, struct {
            fn before(_: void, a: Signal, b: Signal) bool {
                return std.ascii.lessThanIgnoreCase(a.name, b.name);
            }
        }.before);
        p.* = .{ .path = path, .signals = list.items, .level = if (path.len == 0) 0 else @intCast(1 + std.mem.count(u8, path, ".")) };
    }
    std.mem.sort(Part, made, {}, struct {
        fn before(_: void, a: Part, b: Part) bool {
            return std.ascii.lessThanIgnoreCase(a.path, b.path);
        }
    }.before);
    for (made[1..], 1..) |*p, i| {
        const outer = tishtrya.player.partOf(p.path);
        p.parent = for (made[0..i], 0..) |*x, k| {
            if (std.mem.eql(u8, x.path, outer)) break k;
        } else 0;
    }
    made[0].open = true;
    return made;
}

pub fn watchedAs(ui: *const Ui, name: []const u8) ?tishtrya.player.Colour {
    for (ui.view.watched) |*x| if (std.ascii.eqlIgnoreCase(x.name, name)) return x.colour;
    return null;
}

fn watch(ui: *Ui, signals: []const Signal, on: bool) void {
    var names: std.ArrayList([]const u8) = .empty;
    for (signals) |*s| {
        if ((watchedAs(ui, s.name) != null) == on) continue;
        if (on and names.items.len == most_at_once) {
            ui.say(std.fmt.allocPrint(ui.arena, "Only the first {d} were added, more is too much at once", .{most_at_once}) catch "");
            break;
        }
        names.append(ui.arena, s.name) catch return;
    }
    if (names.items.len == 0) return;
    ui.host.later(.{ .do = "watch", .signals = names.items, .add = on, .remove = !on });
    if (names.items.len == 1) ui.say(std.fmt.allocPrint(ui.arena, "{s} is {s} the waves now", .{ names.items[0], if (on) "in" else "not in" }) catch "");
}

pub fn show(ui: *Ui, wide: f32) void {
    const c = look.c;
    const b = &ui.browser;
    var column = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .vertical, .min_size_content = .width(wide), .max_size_content = .width(wide), .tag = "signals" });
    defer column.deinit();
    var entry = dvui.textEntry(@src(), .{ .text = .{ .buffer = &b.find }, .placeholder = "find, like ^u_.*state$" }, .{ .expand = .horizontal, .min_size_content = .height(look.mono().lineHeight()), .font = look.mono(), .margin = .{ .h = 4 }, .padding = .{ .x = 8, .y = 5, .w = 8, .h = 5 }, .tag = "find", .color_fill = look.plain(c.input) });
    const id = entry.data().id;
    const enter = entry.enter_pressed;
    entry.deinit();
    if (b.wants_find) dvui.focusWidget(id, null, null);
    b.wants_find = false;
    if (dvui.focusedWidgetId() == id) {
        ui.typing = true;
        for (dvui.events()) |*e| if (!e.handled and e.evt == .key and e.evt.key.action == .down and e.evt.key.code == .escape and ui.dialog.kind == .none) {
            e.handled = true;
            b.find = @splat(0);
            dvui.refresh(null, @src(), null);
        };
    }
    const n = ui.player.?.netlist orelse return;
    b.update(n) catch return;
    // Enter takes the first one that was found.
    if (enter and b.text().len != 0) for (b.rows) |*r| if (!r.is_part) {
        watch(ui, r.signals, true);
        break;
    };
    if (b.why.len != 0) {
        look.paragraph(@src(), std.fmt.allocPrint(ui.arena, "Not complete: {s}", .{b.why}) catch "", .{ .color = c.chosen, .font = look.small() });
        return;
    }
    if (b.text().len != 0) look.text(@src(), if (b.found == 0) "No signal has such a name" else std.fmt.allocPrint(ui.arena, "{d} found. Esc shows all again", .{b.found}) catch "", .{ .font = look.small(), .color = c.dim, .pad = .{ .h = 3 }, .tag = "found" });

    const f = look.mono();
    const row_h = @round(f.lineHeight() + 6);
    var scroll = dvui.scrollArea(@src(), .{}, .{ .expand = .both, .background = false });
    defer scroll.deinit();
    const total = row_h * @as(f32, @floatFromInt(b.rows.len));
    var box = dvui.box(@src(), .{}, .{ .expand = .horizontal, .min_size_content = .height(total) });
    defer box.deinit();
    const w = box.data().contentRect().w;
    const rs = box.data().contentRectScale();
    const seen = dvui.clipGet();
    for (b.rows, 0..) |*r, i| {
        const y = row_h * @as(f32, @floatFromInt(i));
        const place = rs.rectToPhysical(.{ .y = y, .w = w, .h = row_h });
        // A design can have thousands of them.
        if (place.y + place.h < seen.y or place.y > seen.y + seen.h) continue;
        row(ui, r, i, .{ .y = y, .w = w, .h = row_h });
    }
}

fn row(ui: *Ui, r: *const Row, i: usize, rect: dvui.Rect) void {
    const c = look.c;
    const b = &ui.browser;
    const part = &b.parts[r.part];
    const f = look.mono();
    const left = 14 * @as(f32, @floatFromInt(r.level));
    const searching = b.text().len != 0;
    const with_all = r.is_part and r.signals.len != 0 and (searching or part.open);
    const right: f32 = if (with_all) f.textSize("- all").w + 12 else 0;
    if (with_all) {
        const on = for (r.signals[0..@min(r.signals.len, most_at_once)]) |*s| {
            if (watchedAs(ui, s.name) == null) break true;
        } else false;
        var a: dvui.ButtonWidget = undefined;
        a.init(@src(), .{}, .{ .id_extra = i, .rect = .{ .x = rect.w - right, .y = rect.y, .w = right, .h = rect.h }, .background = false, .margin = .{}, .padding = .{}, .tag = std.fmt.allocPrint(ui.arena, "all {s}", .{part.path}) catch "" });
        defer a.deinit();
        a.processEvents();
        parts.cell(a.data().contentRectScale(), 6, right, rect.h, if (on) "+ all" else "- all", if (a.hovered()) c.chosen else c.dim);
        a.drawFocus();
        if (a.clicked()) watch(ui, r.signals, on);
    }
    const s: ?*const Signal = if (r.is_part) null else &r.signals[0];
    const tag = if (s) |x| std.fmt.allocPrint(ui.arena, "found {s}", .{x.name}) catch "" else std.fmt.allocPrint(ui.arena, "part {s}", .{part.path}) catch "";
    var button: dvui.ButtonWidget = undefined;
    button.init(@src(), .{}, .{ .id_extra = i, .rect = .{ .y = rect.y, .w = rect.w - right, .h = rect.h }, .background = false, .margin = .{}, .padding = .{}, .tag = tag });
    defer button.deinit();
    button.processEvents();
    const rs = button.data().contentRectScale();
    const w = rect.w - right;
    if (button.hovered()) rs.r.fill(look.round(3 * rs.s), .{ .color = look.plain(c.button.opacity(0.7)) });
    if (s) |x| {
        const colour = watchedAs(ui, x.name);
        mark(rs, left + 1, rect.h, if (colour) |k| look.wave(k) else null);
        const bits = std.fmt.allocPrint(ui.arena, "{d}", .{x.bits.len}) catch "";
        const bits_w = if (x.bits.len == 1) 0 else f.textSize(bits).w + 8;
        const name = x.name[if (part.path.len == 0) 0 else part.path.len + 1..];
        parts.cell(rs, left + 18, w - left - 18 - bits_w, rect.h, name, if (colour != null) c.ink else c.dim);
        if (bits_w != 0) parts.cell(rs, w - bits_w + 2, bits_w, rect.h, bits, c.edge);
        if (button.clicked()) watch(ui, r.signals, colour == null);
    } else {
        const my = rect.h / 2;
        if (part.open or searching)
            look.stroke(rs, &.{ .{ left + 2, my - 2 }, .{ left + 6, my + 2 }, .{ left + 10, my - 2 } }, 1.5, c.dim)
        else
            look.stroke(rs, &.{ .{ left + 4, my - 4 }, .{ left + 8, my }, .{ left + 4, my + 4 } }, 1.5, c.dim);
        // In a search the place in the design is not seen otherwise.
        const name = if (part.path.len == 0) ui.player.?.design else if (searching) part.path else part.name();
        parts.cell(rs, left + 18, w - left - 18, rect.h, name, c.ink);
        if (button.clicked() and !searching) {
            part.open = !part.open;
            b.stale = true;
            dvui.refresh(null, @src(), null);
        }
    }
    button.drawFocus();
}

/// Filled with the colour of its waves, or empty.
pub fn mark(rs: dvui.RectScale, x: f32, h: f32, color: ?dvui.Color) void {
    const side = 10;
    const r = rs.rectToPhysical(.{ .x = x, .y = (h - side) / 2, .w = side, .h = side });
    if (color) |k| return r.fill(look.round(2.5 * rs.s), .{ .color = look.plain(k), .fade = 1 });
    const y = (h - side) / 2;
    look.stroke(rs, &.{ .{ x, y }, .{ x + side, y }, .{ x + side, y + side }, .{ x, y + side }, .{ x, y } }, 1, look.c.edge);
}

test "a tree of parts" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    var signals: [6]Signal = undefined;
    for (&signals, [_][]const u8{ "clk", "u_b.x", "u_a_b.y", "u_a.u_c.deep.z", "u_a.q", "u_a.a" }) |*s, name| s.* = .{ .name = name, .bits = &.{} };
    const all = try split(arena, &signals);
    var names: std.ArrayList(u8) = .empty;
    for (all) |*p| try names.print(arena, "{s}:{d}:{s}:{d} ", .{ p.path, p.level, all[p.parent].path, p.signals.len });
    try std.testing.expectEqualStrings(":0::1 u_a:1::2 u_a.u_c:2:u_a:0 u_a.u_c.deep:3:u_a.u_c:1 u_a_b:1::1 u_b:1::1 ", names.items);
    for (all) |*p| p.open = true;
    var rows: std.ArrayList(Row) = .empty;
    try tree(all, arena, &rows, 0);
    var order: std.ArrayList(u8) = .empty;
    for (rows.items) |*r| try order.print(arena, "{s} ", .{if (r.is_part) all[r.part].name() else r.signals[0].name});
    try std.testing.expectEqualStrings(" u_a u_c deep u_a.u_c.deep.z u_a.a u_a.q u_a_b u_a_b.y u_b u_b.x clk ", order.items);
    // No signals at all
    try std.testing.expectEqual(1, (try split(arena, &.{})).len);
}
