// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Address-space browser. One cell is one synthesized word, not one byte.
const std = @import("std");
const dvui = @import("dvui");
const player = @import("tishtrya").player;
const look = @import("look.zig");
const Ui = @import("window.zig").Ui;

pub const Browser = struct {
    address: [24]u8 = @splat(0),
    problem: []const u8 = "",

    fn request(b: *Browser, ui: *Ui, index: u32, address: u32) void {
        b.problem = "";
        ui.host.later(.{ .do = "memory_view", .index = index, .address = address });
    }

    fn jump(b: *Browser, ui: *Ui, page: player.MemoryPage, info: player.MemoryInfo) void {
        const input = std.mem.trim(u8, std.mem.sliceTo(&b.address, 0), " \t");
        const address = std.fmt.parseInt(u32, input, 0) catch {
            b.problem = "Use a decimal address or hex with a 0x prefix.";
            return;
        };
        if (address < info.offset or address - info.offset >= info.size) {
            b.problem = "That address is outside the selected memory.";
            return;
        }
        b.request(ui, page.index, address);
    }
};

/// Call under the player lock. The debugger draws from a frame-local copy, so
/// a new sample may replace the old one while the grid is being drawn.
pub fn copy(arena: std.mem.Allocator, from: *const player.View, to: *player.View) !void {
    const memories = try arena.dupe(player.MemoryInfo, from.memories);
    for (memories) |*m| m.name = try arena.dupe(u8, m.name);
    to.memories = memories;
    if (from.memory) |snapshot| {
        const values = try arena.alloc([]const u8, snapshot.values.len);
        for (values, snapshot.values) |*dst, src| dst.* = try arena.dupe(u8, src);
        var page = snapshot;
        page.values = values;
        to.memory = page;
    }
}

pub fn show(ui: *Ui) !void {
    const v = &ui.view;
    {
        var heading = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .padding = .{ .h = 6 } });
        defer heading.deinit();
        look.text(@src(), "Memory", .{ .font = look.strong(), .wide = true });
        if (v.memory) |page| {
            const status = try std.fmt.allocPrint(ui.arena, "Snapshot · clock {d} · {s}", .{ page.clock, if (v.paused) "Paused" else "Live" });
            look.text(@src(), status, .{ .font = look.smallMono(), .color = if (v.paused) look.c.dim else look.c.signal, .tag = "memory clock" });
        }
    }
    if (v.memories.len == 0) {
        look.paragraph(@src(), "No inferred RAM or ROM survived synthesis. Cache data and tag arrays appear here if synthesis leaves them as memories.", .{ .color = look.c.dim, .pad = .{ .y = 12 }, .tag = "no memories" });
        return;
    }
    const page = v.memory orelse {
        look.text(@src(), "Waiting for the first snapshot…", .{ .color = look.c.dim, .tag = "memory loading" });
        return;
    };
    const info = v.memories[page.index];
    clockControls(ui, page.clock);
    try bank(ui, page, info);
    navigation(ui, page, info);
    if (ui.memory_browser.problem.len != 0) look.text(@src(), ui.memory_browser.problem, .{ .font = look.small(), .color = look.c.chosen, .tag = "memory problem" });
    look.line(@src(), 0);
    try grid(ui, page, info);
}

fn clockControls(ui: *Ui, clock: u64) void {
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .padding = .{ .h = 5 } });
    defer row.deinit();
    if (!ui.view.paused) {
        if (look.button(@src(), "Pause to step", .{ .small = true, .tag = "memory pause" })) ui.act(.pause);
        return;
    }
    if (look.button(@src(), "−1 clock", .{ .small = true, .off = clock == 0, .tag = "memory clock back" })) ui.stepMemory(false);
    _ = dvui.spacer(@src(), .{ .min_size_content = .width(6) });
    if (look.button(@src(), "+1 clock", .{ .small = true, .tag = "memory clock next" })) ui.stepMemory(true);
}

fn bank(ui: *Ui, page: player.MemoryPage, info: player.MemoryInfo) !void {
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .padding = .{ .h = 6 } });
    defer row.deinit();
    const names = try ui.arena.alloc([]const u8, ui.view.memories.len);
    for (names, ui.view.memories) |*name, m| name.* = m.name;
    var choice: usize = page.index;
    const max_width = look.em(380);
    _ = dvui.dropdown(@src(), names, .{ .choice = &choice }, .{}, .{ .expand = .horizontal, .max_size_content = .width(max_width), .font = look.mono(), .tag = "memory list" });
    if (choice != page.index) {
        ui.memory_browser.address = @splat(0);
        ui.memory_browser.request(ui, @intCast(choice), ui.view.memories[choice].offset);
    }
    const detail = try std.fmt.allocPrint(ui.arena, "{s}  /  {d} words × {d} bits", .{ if (info.writable) "RAM" else "ROM", info.size, info.width });
    look.text(@src(), detail, .{ .font = look.small(), .color = look.c.dim, .pad = .{ .x = 10 } });
}

fn navigation(ui: *Ui, page: player.MemoryPage, info: player.MemoryInfo) void {
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .padding = .{ .h = 7 } });
    defer row.deinit();
    const b = &ui.memory_browser;
    const end = @as(u64, info.offset) + info.size;
    const next = @as(u64, page.first) + page.values.len;
    if (look.button(@src(), "Previous", .{ .small = true, .off = page.first == info.offset, .tag = "memory previous" })) {
        b.request(ui, page.index, @max(info.offset, page.first -| player.memory_page_words));
    }
    _ = dvui.spacer(@src(), .{ .min_size_content = .width(6) });
    if (look.button(@src(), "Next", .{ .small = true, .off = next >= end or next > std.math.maxInt(u32), .tag = "memory next" })) {
        b.request(ui, page.index, @intCast(next));
    }
    _ = dvui.spacer(@src(), .{ .min_size_content = .width(14) });
    var entry = dvui.textEntry(@src(), .{ .text = .{ .buffer = &b.address }, .placeholder = "0x… or decimal" }, .{
        .font = look.smallMono(),
        .min_size_content = .width(look.em(104)),
        .max_size_content = .width(look.em(150)),
        .color_fill = look.plain(look.c.input),
        .gravity_y = 0.5,
        .tag = "memory address",
    });
    const entered = entry.enter_pressed;
    if (dvui.focusedWidgetId() == entry.data().id) ui.typing = true;
    entry.deinit();
    if (look.button(@src(), "Go to address", .{ .small = true, .tag = "memory go" }) or entered) b.jump(ui, page, info);
}

fn grid(ui: *Ui, page: player.MemoryPage, info: player.MemoryInfo) !void {
    // Pad the address gutter and the data cells to keep the column headings aligned.
    const address_w = look.em(101);
    const cell_w = look.em(12 + @max(5, @ceil(@as(f32, @floatFromInt(info.width)) / 4)) * 8);
    const room = dvui.parentGet().data().contentRect().w - address_w - look.em(20);
    const columns: usize = @intFromFloat(std.math.clamp(@floor(room / (cell_w + 6)), 1, 16));
    // Changing bank or address begins at the top; new live samples do not move the scroll.
    var scroll = dvui.scrollArea(@src(), .{ .horizontal = .auto }, .{
        .id_extra = @truncate(@as(u64, page.index) *% 0x9E3779B9 +% page.first),
        .expand = .both,
        .background = false,
        .tag = "memory grid",
    });
    defer scroll.deinit();
    {
        var heading = dvui.box(@src(), .{ .dir = .horizontal }, .{ .padding = .{ .y = 4, .h = 4 } });
        defer heading.deinit();
        gutter("WORD ADDR", address_w, null);
        for (0..@min(columns, page.values.len)) |i| {
            const label = try std.fmt.allocPrint(ui.arena, "+{X}", .{i});
            cell(label, cell_w, i, .heading);
        }
    }
    var offset: usize = 0;
    while (offset < page.values.len) : (offset += columns) {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = offset });
        defer row.deinit();
        const address = try std.fmt.allocPrint(ui.arena, "0x{X:0>8}", .{@as(u64, page.first) + offset});
        gutter(address, address_w, if (offset == 0) "memory row address" else null);
        for (page.values[offset..][0..@min(columns, page.values.len - offset)], 0..) |value, i| {
            cell(value, cell_w, i, if (offset == 0 and i == 0) .first else .word);
        }
    }
}

fn gutter(label: []const u8, width: f32, tag: ?[]const u8) void {
    var box = dvui.box(@src(), .{}, .{ .min_size_content = .width(width), .gravity_y = 0.5 });
    defer box.deinit();
    look.text(@src(), label, .{ .font = look.smallMono(), .color = look.c.dim, .tag = tag });
}

fn cell(label: []const u8, width: f32, column: usize, style: enum { heading, first, word }) void {
    var box = dvui.box(@src(), .{}, .{
        .id_extra = column,
        .min_size_content = .width(width),
        .margin = .{ .w = 6, .h = 3 },
        .padding = .{ .y = 4, .h = 4 },
        .border = if (style == .heading) .{} else .all(1),
        .color_border = look.plain(look.c.line),
        .background = style != .heading,
        .color_fill = look.plain(look.c.panel),
        .tag = if (style == .first) "memory word" else null,
    });
    defer box.deinit();
    look.text(@src(), label, .{ .font = if (style == .heading) look.smallMono() else look.mono(), .color = if (style == .heading) look.c.dim else look.c.ink, .x = 0.5 });
}
