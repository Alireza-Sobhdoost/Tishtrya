// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! The pages below the board: waves, memory, advice and the terminal.
const std = @import("std");
const dvui = @import("dvui");
const tishtrya = @import("tishtrya");
const look = @import("look.zig");
const parts = @import("parts.zig");
const signals = @import("signals.zig");
const Ui = @import("window.zig").Ui;
const words = tishtrya.words;
const Signal = tishtrya.history.Signal;

pub fn show(ui: *Ui, room: f32) !void {
    const share: f32 = switch (ui.now.page) {
        .terminal => 0.3,
        .memory => 0.56,
        else => 0.42,
    };
    const max_height: f32 = if (ui.now.page == .memory) 620 else 460;
    const h = std.math.clamp(room * share, 150, max_height);
    var box = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .horizontal, .min_size_content = .height(h), .max_size_content = .height(h), .background = true, .color_fill = look.plain(look.c.input.lerp(look.c.ground, 0.4)), .padding = .{ .x = 16, .y = 8, .w = 16, .h = 8 } });
    defer box.deinit();
    switch (ui.now.page) {
        .board => {},
        .waves => waves(ui),
        .memory => try @import("memory.zig").show(ui),
        .advice => advice(ui),
        .terminal => terminal(ui),
    }
}

// Waves

const colours = std.enums.values(tishtrya.player.Colour);

/// The part of the waves that is on the window.  Only the window knows it: the player gives
/// a much longer trace, so another place only has to be drawn.
pub const Place = struct {
    from: f64 = 0,
    clocks: f64 = 100,
    /// Where the design stood in the last frame.
    clock: ?u64 = null,
    /// What the player was asked for last.
    asked_from: u64 = 0,
    asked: u32 = 0,

    const fewest = 10;
    /// 10 milliseconds of a 25 MHz board.  A trace can be a little longer, because it begins at
    /// a whole clock.
    const most = 250_000;

    /// Shows `factor` times as many clocks.  What is at `at` stays where it is.
    fn zoom(p: *Place, factor: f64, at: f64) void {
        const clocks = std.math.clamp(p.clocks * factor, fewest, most);
        p.from = @max(0, at - (at - p.from) * clocks / p.clocks);
        p.clocks = clocks;
    }

    fn follow(p: *Place, clock: u64) void {
        if (p.clock == clock) return;
        p.clock = clock;
        const now: f64 = @floatFromInt(clock);
        // Much of the past, and a little of what comes if nobody touches anything.
        if (now < p.from or now + 1 > p.from + p.clocks) p.from = @max(0, now - @floor(p.clocks * 0.6));
    }

    pub fn covered(p: *const Place, t: *const tishtrya.player.Trace) bool {
        const first: f64 = @floatFromInt(t.from);
        return p.from >= first and p.from + p.clocks <= first + @as(f64, @floatFromInt(t.clocks()));
    }

    /// Asks for a longer trace, or one at another place, if this one does not reach.
    fn ask(p: *Place, h: *tishtrya.host.Host, t: *const tishtrya.player.Trace) void {
        if (p.covered(t)) {
            p.asked = 0;
            return;
        }
        const begun: f64 = @floatFromInt(p.asked_from);
        if (p.asked != 0 and p.from >= begun and p.from + p.clocks <= begun + @as(f64, @floatFromInt(p.asked))) return;
        // Some more on both sides, for the next steps.
        const clocks = std.math.clamp(p.clocks * 4, tishtrya.player.usual_span, tishtrya.player.most_span);
        p.asked = @intFromFloat(clocks);
        p.asked_from = @intFromFloat(@max(0, @floor(p.from - (clocks - p.clocks) / 2)));
        h.later(.{ .do = "span", .clocks = p.asked, .from = p.asked_from });
    }
};

fn waves(ui: *Ui) void {
    const c = look.c;
    const v = &ui.view;
    const h = ui.host;
    const t: ?*const tishtrya.player.Trace = if (ui.trace) |*x| (if (v.paused and (x.clocks() != 0 or x.names.len == 0)) x else null) else null;
    const cursor = ui.dragged orelse v.clock;
    const place = &ui.waves;
    if (t != null) place.follow(v.clock);
    {
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .margin = .{ .h = 6 } });
        defer row.deinit();
        look.text(@src(), "Waves", .{ .font = look.strong(), .pad = .{ .w = 14 } });
        const gap: dvui.Options = .{ .min_size_content = .width(8) };
        if (look.button(@src(), "Signals", .{ .small = true, .chosen = !ui.browser.hidden, .tag = "toggle signals" })) ui.browser.hidden = !ui.browser.hidden;
        _ = dvui.spacer(@src(), gap);
        if (look.button(@src(), "Clock before", .{ .small = true })) ui.act(.before);
        _ = dvui.spacer(@src(), gap);
        if (look.button(@src(), "Next clock", .{ .small = true })) ui.act(.after);
        _ = dvui.spacer(@src(), gap);
        if (look.button(@src(), "Next change", .{ .small = true, .off = t == null })) nextChange(ui, t.?, cursor -| t.?.from);
        _ = dvui.spacer(@src(), gap);
        // Around the cursor, or the middle if it is somewhere else.
        const now = @as(f64, @floatFromInt(cursor)) + 0.5;
        const at = if (now >= place.from and now <= place.from + place.clocks) now else place.from + place.clocks / 2;
        if (look.button(@src(), "Closer", .{ .small = true })) place.zoom(0.5, at);
        _ = dvui.spacer(@src(), gap);
        if (look.button(@src(), "Wider", .{ .small = true })) place.zoom(2, at);
        const where = if (!v.paused) "Pause to see where these clocks are" else if (v.position) |p|
            (if (p[0] < 640 and p[1] < 480) std.fmt.allocPrint(ui.arena, "Pixel {d}, line {d}: the gold cross in the picture", .{ p[0], p[1] }) catch "" else "Between two lines or two pictures")
        else
            "";
        look.text(@src(), where, .{ .color = c.dim, .pad = .{ .x = 16 }, .tag = "where" });
    }
    var both = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both });
    defer both.deinit();
    if (!ui.browser.hidden) {
        signals.show(ui, std.math.clamp(both.data().contentRect().w * 0.24, 180, 320));
        _ = dvui.separator(@src(), .{ .expand = .vertical, .color_fill = look.plain(c.line), .min_size_content = .width(1), .margin = .{ .x = 8, .w = 10 } });
    }
    var rest = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .both });
    defer rest.deinit();
    const x = t orelse {
        look.text(@src(), if (v.paused) "Calculating the waves" else "The board runs. Pause it, then you can walk through every clock.", .{ .color = c.dim, .x = 0.5, .pad = .all(20), .tag = "no waves" });
        if (!v.paused) {
            var row = dvui.box(@src(), .{}, .{ .gravity_x = 0.5 });
            defer row.deinit();
            if (look.button(@src(), "Pause", .{ .key = "Space", .tag = "pause for waves" })) ui.act(.pause);
        }
        return;
    };
    if (x.names.len == 0) {
        look.text(@src(), "Click signals on the left to see their waves.", .{ .color = c.dim, .x = 0.5, .pad = .all(20) });
        return;
    }
    drawWaves(ui, x, cursor);
    place.ask(h, x);
}

/// To the next clock where one of the shown signals is different.
fn nextChange(ui: *Ui, t: *const tishtrya.player.Trace, cursor: usize) void {
    var next: ?usize = null;
    for (t.signals) |*s| {
        if (isClock(ui, s)) continue;
        for (s.run(cursor) + 1..s.starts.len) |k| {
            if (next != null and s.starts[k] >= next.?) break;
            // To or from an unknown value is no change.
            if (s.known[k - 1] and s.known[k]) next = s.starts[k];
        }
    }
    if (next) |i| return ui.move(t.from + i);
    ui.say("Nothing changes in the clocks shown here. Wider shows more of them");
}

fn isClock(ui: *Ui, s: *const Signal) bool {
    const b = ui.player.?.board orelse return false;
    const t = &ui.trace.?;
    const i = (@intFromPtr(s) - @intFromPtr(t.signals.ptr)) / @sizeOf(Signal);
    for (b.clocks) |c| if (std.mem.eql(u8, ui.player.?.input_names[c], t.names[i])) return true;
    return false;
}

fn drawWaves(ui: *Ui, t: *const tishtrya.player.Trace, cursor: u64) void {
    const c = look.c;
    const f = look.mono();
    // Whole pixels, so that all lines look the same.
    const scale = dvui.parentGet().screenRectScale(.{}).s;
    const row_h = @round((f.lineHeight() + 7) * scale) / scale;
    const info: *dvui.ScrollInfo = dvui.dataGetPtrDefault(null, dvui.parentGet().extendId(@src(), 0), "scroll", dvui.ScrollInfo, .{});
    var scroll = dvui.scrollArea(@src(), .{ .scroll_info = info }, .{ .expand = .both, .background = false });
    defer scroll.deinit();
    // A new signal comes at the end, and should be seen.
    const size = info.virtual_size.h;
    const old_size = dvui.dataGet(null, scroll.data().id, "size", f32) orelse size;
    if (size != old_size) dvui.refresh(null, @src(), null);
    if (old_size != 0 and size > old_size) info.scrollToFraction(.vertical, 1);
    dvui.dataSet(null, scroll.data().id, "size", size);
    const total: f32 = @as(f32, @floatFromInt(t.names.len + 1)) * row_h;
    var box = dvui.box(@src(), .{}, .{ .expand = .horizontal, .min_size_content = .height(total), .tag = "waves" });
    defer box.deinit();
    const rs = box.data().contentRectScale();
    const w = box.data().contentRect().w;
    if (w < 200) return;
    const name_w = std.math.clamp(w * 0.25, 120, 280);
    const value_w = std.math.clamp(w * 0.08, 70, 130);
    const x0 = name_w + value_w + 12;
    const wave_w = w - x0 - 2;
    const place = &ui.waves;

    // The whole field of waves is one handle for the clock.
    const field = rs.rectToPhysical(.{ .x = x0, .w = wave_w, .h = total });
    for (dvui.events()) |*e| {
        if (!dvui.eventMatch(e, .{ .id = box.data().id, .r = field })) continue;
        if (e.evt != .mouse) continue;
        const m = e.evt.mouse;
        // The clock under the mouse
        const at = place.from + place.clocks * std.math.clamp((m.p.x - field.x) / field.w, 0, 1);
        const last = t.from + t.clocks() - 1;
        const clock = std.math.clamp(@as(u64, @intFromFloat(at)), t.from, last);
        switch (m.action) {
            // One click of the wheel is a quarter more or less.
            .wheel_y => |y| {
                e.handle(@src(), box.data());
                place.zoom(std.math.pow(f64, 0.8, y / dvui.scroll_speed), at);
                dvui.refresh(null, @src(), null);
            },
            .wheel_x => |x| {
                e.handle(@src(), box.data());
                place.from = @max(0, place.from + x / field.w * rs.s * place.clocks);
                dvui.refresh(null, @src(), null);
            },
            else => {},
        }
        if (m.action == .press and m.button.pointer()) {
            e.handle(@src(), box.data());
            dvui.captureMouse(box.data(), e.num);
            ui.dragged = clock;
        } else if (m.action == .motion and dvui.captured(box.data().id)) {
            e.handle(@src(), box.data());
            ui.dragged = clock;
        } else if (m.action == .release and dvui.captured(box.data().id)) {
            e.handle(@src(), box.data());
            dvui.captureMouse(null, e.num);
        }
    }
    if (ui.dragged) |to| {
        // The design follows as fast as it can.
        ui.move(to);
        if (!dvui.captured(box.data().id) and ui.view.clock == to) ui.dragged = null;
        dvui.refresh(null, @src(), null);
    }

    var mesh: look.Mesh = .{};
    // The first line: where the cursor is
    const step: f32 = @floatCast(wave_w / place.clocks);
    const now: f32 = @floatCast((@as(f64, @floatFromInt(cursor)) + 0.5 - place.from) / place.clocks * wave_w);
    const here = now >= 0 and now <= wave_w;
    const index: usize = @intCast(std.math.clamp(cursor, t.from, t.from + t.clocks() - 1) - t.from);
    parts.cell(rs, 0, name_w, row_h, "Clock", c.dim);
    const clock_text = std.fmt.allocPrint(ui.arena, "{d}", .{cursor}) catch "";
    parts.cell(rs, name_w + value_w - f.textSize(clock_text).w, value_w, row_h, clock_text, c.ink);
    const bar = rs.rectToPhysical(.{ .x = x0, .y = row_h / 2 - 3, .w = wave_w, .h = 6 });
    bar.fill(look.round(3 * rs.s), .{ .color = look.plain(c.button) });
    var done = bar;
    done.w = std.math.clamp(now, 0, wave_w) * rs.s;
    done.fill(look.round(3 * rs.s), .{ .color = look.plain(c.chosen) });
    const knob = 6.5 * rs.s;
    if (here) (dvui.Rect.Physical{ .x = bar.x + done.w - knob, .y = bar.y + bar.h / 2 - knob, .w = 2 * knob, .h = 2 * knob }).fill(look.round(knob), .{ .color = look.plain(c.chosen), .fade = 1 });

    for (t.names, t.signals, 0..) |name, *s, k| {
        const y = @as(f32, @floatFromInt(k + 1)) * row_h;
        var top = rs;
        top.r = rs.rectToPhysical(.{ .y = y, .w = w, .h = row_h });
        (dvui.Rect.Physical{ .x = top.r.x, .y = top.r.y, .w = top.r.w, .h = @max(1, rs.s) }).fill(.{}, .{ .color = look.plain(c.line.lerp(c.ground, 0.4)) });
        {
            var b: dvui.ButtonWidget = undefined;
            const tag = std.fmt.allocPrint(ui.arena, "signal {s}", .{name}) catch "";
            b.init(@src(), .{}, .{ .id_extra = k, .rect = .{ .y = y, .w = name_w + value_w, .h = row_h }, .background = false, .margin = .{}, .padding = .{}, .tag = tag });
            defer b.deinit();
            b.processEvents();
            const color = look.wave(t.colours[k]);
            const mouse = b.data().contentRectScale().pointFromPhysical(dvui.currentWindow().mouse_pt);
            if (ui.colouring == k) {
                // The colours, instead of the name.  A click beside them changes nothing.
                const step_w = @min(22, (name_w + value_w) / colours.len);
                for (colours, 0..) |x, i| signals.mark(top, step_w * @as(f32, @floatFromInt(i)) + 1, row_h, look.wave(x));
                if (b.clicked()) {
                    ui.colouring = null;
                    const i: usize = @intFromFloat(@max(0, mouse.x / step_w));
                    if (i < colours.len) ui.host.later(.{ .do = "watch", .signals = &[_][]const u8{name}, .add = true, .colour = @tagName(colours[i]) });
                }
            } else {
                signals.mark(top, 1, row_h, color);
                var room = name_w - 18;
                if (b.hovered()) {
                    // Under the mouse, a cross takes it away.
                    room -= 18;
                    const m = b.data().contentRectScale();
                    var cross = m;
                    cross.r = m.rectToPhysical(.{ .x = name_w - 15, .y = row_h / 2 - 5, .w = 10, .h = 10 });
                    look.stroke(cross, &.{ .{ 0, 0 }, .{ 10, 10 } }, 1.5, c.dim);
                    look.stroke(cross, &.{ .{ 10, 0 }, .{ 0, 10 } }, 1.5, c.dim);
                }
                // Its own name first: the part before it is the same for many.
                const part = tishtrya.player.partOf(name);
                const own = if (part.len == 0) name else name[part.len + 1 ..];
                parts.cell(top, 18, room, row_h, own, if (parts.belongs(ui, name)) c.chosen else c.ink);
                const own_w = f.textSize(own).w + 8;
                const digit = f.textSize("0").w;
                const letters: usize = @intFromFloat(@max(0, @floor((room - own_w) / digit)));
                const short = if (part.len <= letters) part else if (letters < 5) "" else std.fmt.allocPrint(ui.arena, "{s}…", .{part[0 .. letters - 1]}) catch "";
                parts.cell(top, 18 + own_w, room - own_w, row_h, short, c.edge);
                const value = valueText(ui.arena, s, index);
                const vw = f.textSize(value).w;
                parts.cell(top, name_w + @max(0, value_w - vw), value_w, row_h, value, color);
                if (b.clicked()) {
                    ui.colouring = null;
                    if (mouse.x < 16) ui.colouring = k else if (mouse.x > name_w - 18 and mouse.x < name_w + 2) ui.host.later(.{ .do = "watch", .signals = &[_][]const u8{name}, .remove = true }) else parts.chooseSignal(ui, name);
                }
            }
        }
        const lane = rs.rectToPhysical(.{ .x = x0, .y = y + 4, .w = wave_w, .h = row_h - 7 });
        wave(ui, &mesh, lane, rs.s, s, t.from, step * rs.s, look.wave(t.colours[k]));
    }
    {
        const all = dvui.clip(field);
        defer dvui.clipSet(all);
        mesh.draw();
    }
    if (!here) return;
    var line = rs.rectToPhysical(.{ .x = x0 + now, .y = row_h - 4, .w = 0, .h = total - row_h + 4 });
    line.w = @max(1, @round(1.5 * rs.s));
    line.x = @round(line.x - line.w / 2);
    line.fill(.{}, .{ .color = look.plain(c.chosen) });
}

/// Draws what is on the window, `step` pixels for a clock.  It goes from change to change, and
/// where there are many in one pixel, from pixel to pixel.  So a wide view costs no more.
fn wave(ui: *Ui, mesh: *look.Mesh, r: dvui.Rect.Physical, scale: f32, s: *const Signal, first: u64, step: f32, color: dvui.Color) void {
    const c = look.c;
    const thick = @max(1, @round(1.4 * scale));
    const bit = s.width == 1;
    const bottom = r.y + r.h;
    // The left side, counted from the first clock of the trace.
    const from = ui.waves.from - @as(f64, @floatFromInt(first));
    const length: f64 = @floatFromInt(s.length);
    const last = @min(from + ui.waves.clocks, length);
    if (last <= 0 or from >= length) return;
    const old_clip = dvui.clip(r);
    defer dvui.clipSet(old_clip);
    if (bit and isClock(ui, s)) {
        const x0: f32 = r.x + @as(f32, @floatCast(@max(0, -from) * step));
        // Its level is always the same when the design is looked at, but a person knows
        // a clock by its edges.
        if (step < 4 * scale) return mesh.rect(x0, r.y, r.x + @as(f32, @floatCast((last - from) * step)) - x0, r.h, color.opacity(0.35));
        var i = @floor(@max(0, from));
        while (i < last) : (i += 1) {
            const x = r.x + @as(f32, @floatCast((i - from) * step));
            mesh.rect(x, r.y, step / 2, thick, color);
            mesh.rect(x + step / 2, bottom - thick, step / 2, thick, color);
            mesh.rect(x, r.y, thick, r.h, color);
            mesh.rect(x + step / 2, r.y, thick, r.h, color);
        }
        return;
    }
    const f = look.smallMono();
    const digit = f.textSize("0").w * scale;
    var k = s.run(@intFromFloat(@max(0, from)));
    while (k < s.starts.len) {
        const start: f64 = @floatFromInt(s.starts[k]);
        if (start >= last) break;
        const end: f64 = if (k + 1 < s.starts.len) @floatFromInt(s.starts[k + 1]) else length;
        // Far outside, a number for the graphics card would be too large.
        const x = r.x + @as(f32, @floatCast(@max(-50, (start - from) * step)));
        const right = r.x + @as(f32, @floatCast(@min(r.w + 50, (end - from) * step)));
        const w = right - x;
        if (w < 1) {
            // At least one pixel, and then what comes after it.
            const next = s.run(@intFromFloat(@min(length - 1, start + 1 / step)));
            mesh.rect(x, r.y, 1, r.h, if (bit) color else if (s.known[k]) color.opacity(0.4) else c.edge.opacity(0.35));
            k = @max(k + 1, next);
            continue;
        }
        defer k += 1;
        const v = s.value(k) orelse {
            mesh.rect(x, r.y, w, r.h, c.edge.opacity(0.35));
            continue;
        };
        if (bit) {
            const high = v[0] & 1 != 0;
            mesh.rect(x, if (high) r.y else bottom - thick, w, thick, color);
            if (k != 0) mesh.rect(x, r.y, thick, r.h, color);
            continue;
        }
        // Too narrow to see each value
        if (w < 3 * scale) {
            mesh.rect(x, r.y, w, r.h, color.opacity(0.4));
            continue;
        }
        const slope = @min(w / 2 - 0.5, 3.5 * scale);
        const mid = r.y + r.h / 2;
        mesh.rect(x + slope, r.y, w - 2 * slope + thick, thick, color);
        mesh.rect(x + slope, bottom - thick, w - 2 * slope + thick, thick, color);
        mesh.slant(x, mid, x + slope, r.y, thick, color);
        mesh.slant(x, mid, x + slope, bottom, thick, color);
        mesh.slant(x + w - slope, r.y, x + w, mid, thick, color);
        mesh.slant(x + w - slope, bottom, x + w, mid, thick, color);
        if (w - 2 * slope < digit + 4 * scale) continue;
        // Its beginning may be left of what is shown.
        const seen = @max(x + slope, r.x);
        const text = valueOf(ui.arena, s, k);
        const need = f.textSize(text);
        if (need.w * scale < right - slope - seen - 4 * scale) dvui.renderText(.{
            .font = f,
            .text = text,
            .rs = .{ .r = .{ .x = seen + 3 * scale, .y = mid - need.h * scale / 2, .w = w, .h = need.h * scale }, .s = scale },
            .color = color,
        }) catch {};
    }
}

/// Decimal, or hexadecimal if it is longer than 64 bits.
pub fn valueText(a: std.mem.Allocator, s: *const Signal, i: usize) []const u8 {
    return if (i >= s.length) "" else valueOf(a, s, s.run(i));
}

fn valueOf(a: std.mem.Allocator, s: *const Signal, number: usize) []const u8 {
    const v = s.value(number) orelse return "?";
    if (v.len == 1) return std.fmt.allocPrint(a, "{d}", .{v[0]}) catch "";
    var out: std.ArrayList(u8) = .empty;
    var k = v.len;
    while (k > 0) {
        k -= 1;
        (if (k == v.len - 1) out.print(a, "x{x}", .{v[k]}) else out.print(a, "{x:0>16}", .{v[k]})) catch {};
    }
    return out.items;
}

// Advice

fn advice(ui: *Ui) void {
    const c = look.c;
    const list = ui.player.?.advice;
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both });
    defer row.deinit();
    const h = row.data().contentRect().h;
    if (row.data().contentRect().w > 760 and h > 60) {
        const light = ui.now.settings.light;
        const bytes: []const u8 = if (light) @embedFile("figure_light") else @embedFile("figure_dark");
        // It must not make the row higher than it is.
        var place = dvui.box(@src(), .{}, .{ .min_size_content = .{ .w = h * 250 / 620, .h = 0 }, .expand = .vertical, .margin = .{ .w = 28 } });
        defer place.deinit();
        _ = dvui.image(@src(), .{ .source = .{ .imageFile = .{ .bytes = bytes, .name = "Tishtrya" } }, .shrink = .ratio }, .{ .rect = .{ .w = h * 250 / 620, .h = h }, .label = .{ .text = "Tishtrya with a bow and arrows" } });
    }
    var column = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .both });
    defer column.deinit();
    look.text(@src(), "Tishtrya looked at your design", .{ .font = look.title(), .tag = "advice" });
    var better: usize = 0;
    for (list) |*x| if (x.kind != .note) {
        better += 1;
    };
    const stuck = for (list) |*x| {
        if (x.stuck) break true;
    } else false;
    const verdict = if (stuck) "It runs, but a part of it stands still." else switch (better) {
        0 => "It works, and there is nothing to improve.",
        1 => "It works. One thing could be better.",
        else => std.fmt.allocPrint(ui.arena, "It works. {d} things could be better.", .{better}) catch "",
    };
    look.text(@src(), verdict, .{ .color = c.dim, .pad = .{ .y = 2, .h = 8 } });
    var scroll = dvui.scrollArea(@src(), .{}, .{ .expand = .both, .background = false });
    defer scroll.deinit();
    for (list, 0..) |*x, i| {
        look.line(@src(), i);
        var one = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = i, .expand = .horizontal, .padding = .{ .y = 7, .h = 7 } });
        defer one.deinit();
        {
            var kind = dvui.box(@src(), .{}, .{ .min_size_content = .{ .w = look.em(104), .h = 0 }, .gravity_y = 0.5 });
            defer kind.deinit();
            look.text(@src(), x.kind.title(), .{ .font = look.strong(), .color = if (x.kind == .note) c.signal else c.chosen });
        }
        {
            var texts = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .horizontal, .gravity_y = 0.5 });
            defer texts.deinit();
            look.paragraph(@src(), x.text, .{});
            const place = std.fmt.allocPrint(ui.arena, "{s}{s}{s}", .{ x.file, if (x.file.len != 0) "  " else "", std.mem.join(ui.arena, ", ", x.signals) catch "" }) catch "";
            if (place.len != 0) look.paragraph(@src(), place, .{ .font = look.smallMono(), .color = c.dim, .pad = .{ .y = 2 } });
        }
        if (x.file.len != 0) {
            _ = dvui.spacer(@src(), .{ .min_size_content = .width(16) });
            if (look.button(@src(), "Open in my editor", .{ .small = true, .id = i, .tag = if (i == 0) "advice editor" else "" }))
                ui.edit(std.fmt.allocPrint(ui.arena, "{s}:{d}", .{ x.file, x.line }) catch "");
        }
    }
}

// Terminal

fn terminal(ui: *Ui) void {
    const c = look.c;
    const f = look.mono();
    look.text(@src(), "Terminal", .{ .font = look.strong(), .pad = .{ .h = 4 } });
    {
        var info: *dvui.ScrollInfo = dvui.dataGetPtrDefault(null, dvui.parentGet().extendId(@src(), 0), "scroll", dvui.ScrollInfo, .{});
        var scroll = dvui.scrollArea(@src(), .{ .scroll_info = info }, .{ .expand = .both, .background = false });
        defer scroll.deinit();
        if (ui.now.log.len == 0) {
            look.text(@src(), "What you type below, or in any terminal, happens on this board:", .{ .color = c.dim });
            look.text(@src(), "tishtrya press KEY1 --for 200ms", .{ .font = f, .pad = .{ .y = 4 } });
            look.text(@src(), "An agent gets this board with:", .{ .color = c.dim, .pad = .{ .y = 8 } });
            if (look.link(@src(), @import("window.zig").connect_command, .{ .font = f, .pad = .{ .y = 4 }, .tag = "connect" })) ui.act(.connect);
        }
        for (ui.now.log, 0..) |*e, i| {
            var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = i, .expand = .horizontal, .padding = .{ .y = 2 } });
            look.text(@src(), if (e.who == .agent) "agent " else "$ ", .{ .font = f, .color = c.chosen, .y = 0 });
            look.text(@src(), words.describe(ui.arena, e.text) catch e.text, .{ .font = f, .y = 0 });
            row.deinit();
            const said = answerText(ui.arena, e);
            if (said.len != 0) look.paragraph(@src(), said, .{ .id = i, .font = f, .color = c.dim });
        }
        if (ui.said != ui.now.log.len) {
            // The newest is at the end.
            ui.said = ui.now.log.len;
            info.scrollToFraction(.vertical, 1);
            dvui.refresh(null, @src(), null);
        } else if (info.virtual_size.h > info.viewport.h and dvui.dataGet(null, scroll.data().id, "size", f32) != info.virtual_size.h) {
            dvui.dataSet(null, scroll.data().id, "size", info.virtual_size.h);
            info.scrollToFraction(.vertical, 1);
            dvui.refresh(null, @src(), null);
        }
    }
    if (ui.line_problem.len != 0) look.paragraph(@src(), ui.line_problem, .{ .font = look.smallMono(), .color = c.chosen, .pad = .{ .y = 4 } });
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .margin = .{ .y = 6 } });
    defer row.deinit();
    look.text(@src(), "$", .{ .font = f, .color = c.chosen, .pad = .{ .w = 8 } });
    var entry = dvui.textEntry(@src(), .{ .text = .{ .buffer = &ui.line }, .placeholder = "press KEY1 --for 200ms" }, .{ .expand = .horizontal, .font = f, .margin = .{}, .padding = .{ .x = 8, .y = 5, .w = 8, .h = 5 }, .color_fill = look.plain(c.input), .tag = "command" });
    const id = entry.data().id;
    const enter = entry.enter_pressed;
    entry.deinit();
    if (dvui.focusedWidgetId() == id) ui.typing = true;
    if (enter) typed(ui);
}

fn answerText(a: std.mem.Allocator, e: *const tishtrya.host.Entry) []const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    _ = words.show(a, &out.writer, words.verbOf(a, e.text), e.answer) catch return "";
    const all = std.mem.trimEnd(u8, out.written(), "\n");
    // A list of a thousand signals is for a real terminal.
    var lines: usize = 0;
    for (all, 0..) |x, i| if (x == '\n') {
        lines += 1;
        if (lines == 12) return std.fmt.allocPrint(a, "{s}\n...", .{all[0..i]}) catch all[0..i];
    };
    return if (std.mem.eql(u8, all, "Done")) "" else all;
}

fn typed(ui: *Ui) void {
    const line = std.mem.trim(u8, std.mem.sliceTo(&ui.line, 0), " ");
    if (line.len == 0) return;
    ui.gpa.free(ui.line_problem);
    ui.line_problem = "";
    var problem: tishtrya.netlist.Problem = .{};
    const list = words.split(ui.arena, line) catch return;
    if (list.len == 1 and std.mem.eql(u8, list[0], "help")) {
        ui.line_problem = ui.gpa.dupe(u8, "open, new, build, boards, board add, state, press, release, run, until, play, back, remember, go-back, look, signals, read, waves, watch, picture, window, advice, show, theme. In a terminal, \"tishtrya help\" explains them.") catch "";
        ui.line = @splat(0);
        return;
    }
    const steps = words.translate(ui.io, ui.arena, list, &problem) catch {
        ui.line_problem = ui.gpa.dupe(u8, problem.text) catch "";
        return;
    };
    for (steps) |s| ui.host.typed(s.json);
    ui.line = @splat(0);
}
