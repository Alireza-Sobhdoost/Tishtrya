// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! How the window looks: colours, fonts, shapes and the few widgets that all pages use.
//! A colour always means something: gold is what is chosen, turquoise is a live signal.
const std = @import("std");
const dvui = @import("dvui");
const Rect = dvui.Rect;
const Color = dvui.Color;
const Options = dvui.Options;

pub const Colors = struct {
    ground: Color,
    panel: Color,
    input: Color,
    line: Color,
    ink: Color,
    dim: Color,
    /// Chosen, and the colour of text on it.
    chosen: Color,
    on_chosen: Color,
    signal: Color,
    bus: Color,
    button: Color,
    edge: Color,
    /// In the order of `Colour`.
    waves: [8]Color,
};

/// Gold is not one of them: it is what is chosen.
pub fn wave(colour: @import("tishtrya").player.Colour) Color {
    return c.waves[@intFromEnum(colour)];
}

const dark: Colors = colors: {
    @setEvalBranchQuota(10_000);
    break :colors .{
        .ground = .fromHex("#15171C"),
        .panel = .fromHex("#1C1F26"),
        .input = .fromHex("#101216"),
        .line = .fromHex("#343A46"),
        .ink = .fromHex("#E6E9EF"),
        .dim = .fromHex("#A9B1BF"),
        .chosen = .fromHex("#FFC24A"),
        .on_chosen = .fromHex("#1A1D24"),
        .signal = .fromHex("#4FDDD6"),
        .bus = .fromHex("#8FB8FF"),
        .button = .fromHex("#272B34"),
        .edge = .fromHex("#5A6373"),
        .waves = .{ .fromHex("#4FDDD6"), .fromHex("#8FB8FF"), .fromHex("#8CE07A"), .fromHex("#FF9F5A"), .fromHex("#FF7B72"), .fromHex("#FF9BD2"), .fromHex("#C4A1FF"), .fromHex("#C3CAD6") },
    };
};
const light: Colors = colors: {
    @setEvalBranchQuota(10_000);
    break :colors .{
        .ground = .fromHex("#F1F3F6"),
        .panel = .fromHex("#FFFFFF"),
        .input = .fromHex("#FFFFFF"),
        .line = .fromHex("#C9CED8"),
        .ink = .fromHex("#1B1F27"),
        .dim = .fromHex("#525B6A"),
        .chosen = .fromHex("#1F3BDB"),
        .on_chosen = .fromHex("#FFFFFF"),
        .signal = .fromHex("#0B716B"),
        .bus = .fromHex("#1F3BDB"),
        .button = .fromHex("#E6E9EF"),
        .edge = .fromHex("#7C8696"),
        .waves = .{ .fromHex("#0B716B"), .fromHex("#2A6CC0"), .fromHex("#2E7D1E"), .fromHex("#B04A08"), .fromHex("#C02626"), .fromHex("#B02A7C"), .fromHex("#6D3FC4"), .fromHex("#525B6A") },
    };
};
pub const lit: Color = .fromHex("#FF5A47");
pub const glass: Color = .fromHex("#0B0D14");
const unlit: Color = .fromHex("#241826");

/// The colours of this moment.
pub var c: *const Colors = &dark;
var size: f32 = 1;

const fonts: []const dvui.Font.Source = &.{
    .{ .family = dvui.Font.array("Fira Sans"), .bytes = @embedFile("fira_sans") },
    .{ .family = dvui.Font.array("Fira Sans"), .weight = .bold, .bytes = @embedFile("fira_sans_bold") },
    .{ .family = dvui.Font.array("Fira Mono"), .bytes = @embedFile("fira_mono") },
};

pub fn theme(is_light: bool, scale: f32) dvui.Theme {
    c = if (is_light) &light else &dark;
    size = std.math.clamp(scale, 0.7, 2);
    var t = dvui.Theme.builtin.adwaita_dark;
    t.name = if (is_light) "Tishtrya light" else "Tishtrya dark";
    t.dark = !is_light;
    t.embedded_fonts = fonts;
    t.font_body = body();
    t.font_heading = strong();
    t.font_title = title();
    t.font_mono = mono();
    t.focus = c.chosen;
    t.text_select = c.chosen;
    t.fill = c.ground;
    t.text = c.ink;
    t.border = c.line;
    t.corner = .round(5);
    t.window = .{ .fill = c.panel, .text = c.ink, .border = c.line };
    t.control = .{ .fill = c.button, .fill_hover = c.button.lerp(c.edge, 0.35), .fill_press = c.chosen, .text = c.ink, .text_press = c.on_chosen, .border = c.line };
    t.highlight = .{ .fill = c.chosen, .text = c.on_chosen, .border = c.chosen };
    return t;
}

/// The sizes below are pixels, DVUI counts differently.
const unit = 0.71;

pub fn body() dvui.Font {
    return .find(.{ .family = "Fira Sans", .size = 14 * unit * size });
}
pub fn strong() dvui.Font {
    return .find(.{ .family = "Fira Sans", .weight = .bold, .size = 14 * unit * size });
}
pub fn title() dvui.Font {
    return .find(.{ .family = "Fira Sans", .weight = .bold, .size = 16 * unit * size });
}
pub fn small() dvui.Font {
    return .find(.{ .family = "Fira Sans", .size = 12.5 * unit * size });
}
pub fn smallStrong() dvui.Font {
    return .find(.{ .family = "Fira Sans", .weight = .bold, .size = 12.5 * unit * size });
}
pub fn mono() dvui.Font {
    return .find(.{ .family = "Fira Mono", .size = 13 * unit * size });
}
pub fn smallMono() dvui.Font {
    return .find(.{ .family = "Fira Mono", .size = 12 * unit * size });
}
/// Lengths grow with the text.
pub fn em(x: f32) f32 {
    return x * size;
}

pub fn plain(color: Color) dvui.ColorOrGradient {
    return .{ .color = color };
}

pub const Text = struct { font: ?dvui.Font = null, color: ?Color = null, id: usize = 0, x: f32 = 0, y: ?f32 = null, wide: bool = false, pad: Rect = .{}, tag: ?[]const u8 = null };

/// In a row, everything stands in the middle.  In a column, one is below the other.
fn middle() f32 {
    const parent = dvui.parentGet();
    if (!std.mem.eql(u8, parent.data().options.name orelse "", "Box")) return 0;
    const box: *const dvui.BoxWidget = @ptrCast(@alignCast(parent.ptr));
    return if (box.init_opts.dir == .horizontal) 0.5 else 0;
}

pub fn round(r: f32) dvui.CornerRect.Physical {
    return .{ .tl = .round(r), .tr = .round(r), .br = .round(r), .bl = .round(r) };
}

pub fn text(src: std.builtin.SourceLocation, str: []const u8, o: Text) void {
    dvui.labelNoFmt(src, str, .{ .align_x = o.x }, .{
        .id_extra = o.id,
        .font = o.font orelse body(),
        .color_text = plain(o.color orelse c.ink),
        .padding = o.pad,
        .gravity_x = if (o.wide) null else o.x,
        .gravity_y = o.y orelse middle(),
        .expand = if (o.wide) .horizontal else null,
        .tag = o.tag,
    });
}

/// Text of more than one line, as wide as there is room.
pub fn paragraph(src: std.builtin.SourceLocation, str: []const u8, o: Text) void {
    var t = dvui.textLayout(src, .{ .break_lines = true }, .{ .id_extra = o.id, .background = false, .padding = o.pad, .margin = .{}, .border = .{}, .expand = .horizontal, .font = o.font orelse body(), .color_text = plain(o.color orelse c.ink), .tag = o.tag });
    t.addText(str, .{});
    t.deinit();
}

pub fn line(src: std.builtin.SourceLocation, id: usize) void {
    _ = dvui.separator(src, .{ .id_extra = id, .expand = .horizontal, .color_fill = plain(c.line), .min_size_content = .height(1) });
}

pub const Button = struct { key: []const u8 = "", chosen: bool = false, off: bool = false, id: usize = 0, tag: ?[]const u8 = null, wide: bool = false, least: f32 = 0, small: bool = false, focus: bool = false };

pub fn button(src: std.builtin.SourceLocation, str: []const u8, o: Button) bool {
    var b: dvui.ButtonWidget = undefined;
    b.init(src, .{}, .{
        .id_extra = o.id,
        .tag = o.tag orelse str,
        .border = .all(1),
        .color_border = plain(if (o.chosen) c.chosen else c.line),
        .color_fill = if (o.chosen) plain(c.chosen) else null,
        .color_fill_hover = if (o.chosen) plain(c.chosen.lerp(c.ink, 0.15)) else null,
        .color_text = plain(if (o.chosen) c.on_chosen else if (o.off) c.edge else c.ink),
        .padding = .{ .x = em(12), .w = em(12), .y = if (o.small) em(4) else em(7), .h = if (o.small) em(4) else em(7) },
        .margin = .{},
        .gravity_y = middle(),
        .expand = if (o.wide) .horizontal else null,
        .min_size_content = .{ .w = o.least, .h = 0 },
    });
    defer b.deinit();
    if (o.focus) dvui.focusWidget(b.data().id, null, null);
    b.processEvents();
    b.drawBackground();
    const style = b.style();
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_x = 0.5, .gravity_y = 0.5 });
    dvui.labelNoFmt(@src(), str, .{}, .{ .padding = .{}, .font = if (o.small) smallStrong() else strong(), .color_text = style.color_text, .gravity_y = 0.5 });
    if (o.key.len != 0) dvui.labelNoFmt(@src(), o.key, .{}, .{ .padding = .{ .x = em(8) }, .font = smallMono(), .color_text = plain(if (o.chosen) c.on_chosen else c.dim), .gravity_y = 0.5 });
    row.deinit();
    b.drawFocus();
    return b.clicked() and !o.off;
}

/// Words that can be clicked, without a frame.
pub fn link(src: std.builtin.SourceLocation, str: []const u8, o: Text) bool {
    var b: dvui.ButtonWidget = undefined;
    b.init(src, .{}, .{ .id_extra = o.id, .tag = o.tag orelse str, .background = false, .padding = o.pad, .margin = .{}, .gravity_y = o.y orelse middle(), .gravity_x = o.x, .expand = if (o.wide) .horizontal else null });
    defer b.deinit();
    b.processEvents();
    const color = o.color orelse c.ink;
    dvui.labelNoFmt(@src(), str, .{}, .{ .padding = .{}, .font = o.font orelse body(), .color_text = plain(if (b.hovered()) color.lerp(c.chosen, 0.6) else color) });
    b.drawFocus();
    return b.clicked();
}

// Shapes

const Point = dvui.Point.Physical;

fn at(rs: dvui.RectScale, x: f32, y: f32) Point {
    return rs.pointToPhysical(.{ .x = x, .y = y });
}

/// A doorway of the Tachara palace in Persepolis: a plain rectangle under a fluted
/// cornice that opens outwards.  `w` and `h` in the units of `rs`.
pub fn door(rs: dvui.RectScale, w: f32, h: f32, large: bool, fill: Color, ink: Color) void {
    var p: dvui.Path.Builder = .init(dvui.currentWindow().lifo());
    defer p.deinit();
    const k: f32 = if (large) 9 else 6;
    const top: f32 = if (large) 7 else 5;
    const bend: f32 = if (large) 11 else 8;
    const low: f32 = if (large) 25 else 16;
    p.addPoint(at(rs, 0, 0));
    p.addPoint(at(rs, w, 0));
    p.addQuadBezier(at(rs, w, top), at(rs, w - k * 0.8, bend), at(rs, w - k, low));
    p.addPoint(at(rs, w - k, h));
    p.addPoint(at(rs, k, h));
    p.addQuadBezier(at(rs, k, low), at(rs, k * 0.8, bend), at(rs, 0, top));
    dvui.Path.fill(&.{p.build()}, .{ .color = plain(fill), .fade = 1 });
    const flute = ink.opacity(0.45);
    const step: f32 = if (large) 6 else 4;
    const from: f32 = if (large) 9 else 6.5;
    const to: f32 = if (large) 20 else 13;
    var x: f32 = if (large) 14 else 9;
    while (x <= w - (if (large) @as(f32, 13) else 7)) : (x += step) stroke(rs, &.{ .{ x, from }, .{ x, to } }, 1.3, flute);
    stroke(rs, &.{ .{ k, low + 1.5 }, .{ w - k, low + 1.5 } }, 1.4, flute);
}

/// The flutes of a doorway as a line above something that needs to be read.
pub fn cornice(src: std.builtin.SourceLocation) void {
    var place = dvui.box(src, .{}, .{ .expand = .horizontal, .min_size_content = .height(12), .margin = .{ .x = -16, .w = -16 } });
    defer place.deinit();
    const rs = place.data().contentRectScale();
    const w = place.data().contentRect().w;
    rs.rectToPhysical(.{ .w = w, .h = 12 }).fill(.{}, .{ .color = plain(c.chosen) });
    var x: f32 = 5;
    while (x < w - 2) : (x += 6) stroke(rs, &.{ .{ x, 3 }, .{ x, 9 } }, 1.3, c.on_chosen.opacity(0.45));
}

pub fn stroke(rs: dvui.RectScale, points: []const [2]f32, thickness: f32, color: Color) void {
    var buffer: [40]Point = undefined;
    for (points, buffer[0..points.len]) |p, *to| to.* = at(rs, p[0], p[1]);
    dvui.Path.stroke(.{ .points = buffer[0..points.len] }, .{ .thickness = thickness * rs.s, .color = plain(color) });
}

pub const Icon = enum { board, waves, memory, advice, terminal, plus, folder, chip };

/// Line drawings on a field of 24 x 24.
pub fn icon(rs: dvui.RectScale, which: Icon, color: Color) void {
    const t = 1.7;
    switch (which) {
        .board => {
            stroke(rs, &.{ .{ 3, 4 }, .{ 21, 4 }, .{ 21, 16 }, .{ 3, 16 }, .{ 3, 3.2 } }, t, color);
            stroke(rs, &.{ .{ 12, 16 }, .{ 12, 20 } }, t, color);
            stroke(rs, &.{ .{ 7.5, 20 }, .{ 16.5, 20 } }, t, color);
        },
        .waves => stroke(rs, &.{ .{ 2, 17 }, .{ 6, 17 }, .{ 6, 7 }, .{ 10, 7 }, .{ 10, 17 }, .{ 14, 17 }, .{ 14, 7 }, .{ 18, 7 }, .{ 18, 17 }, .{ 22, 17 } }, t, color),
        .memory => {
            stroke(rs, &.{ .{ 3, 5 }, .{ 21, 5 }, .{ 21, 19 }, .{ 3, 19 }, .{ 3, 4.2 } }, t, color);
            stroke(rs, &.{ .{ 3, 12 }, .{ 21, 12 } }, t, color);
            for ([_]f32{ 9, 15 }) |x| stroke(rs, &.{ .{ x, 5 }, .{ x, 19 } }, t, color);
        },
        .advice => {
            var bulb: [21][2]f32 = undefined;
            for (&bulb, 0..) |*p, i| {
                const a = std.math.pi * (0.75 + 1.5 * @as(f32, @floatFromInt(i)) / 20);
                p.* = .{ 12 + 6 * @cos(a), 9 + 6 * @sin(a) };
            }
            stroke(rs, &bulb, t, color);
            stroke(rs, &.{ bulb[0], .{ 9.5, 16.5 }, .{ 14.5, 16.5 }, bulb[20] }, t, color);
            stroke(rs, &.{ .{ 9.8, 20 }, .{ 14.2, 20 } }, t, color);
        },
        .terminal => {
            stroke(rs, &.{ .{ 3, 4 }, .{ 21, 4 }, .{ 21, 20 }, .{ 3, 20 }, .{ 3, 3.2 } }, t, color);
            stroke(rs, &.{ .{ 7, 9 }, .{ 10, 12 }, .{ 7, 15 } }, t, color);
            stroke(rs, &.{ .{ 12.5, 15 }, .{ 17, 15 } }, t, color);
        },
        .plus => {
            stroke(rs, &.{ .{ 12, 5 }, .{ 12, 19 } }, t, color);
            stroke(rs, &.{ .{ 5, 12 }, .{ 19, 12 } }, t, color);
        },
        .folder => stroke(rs, &.{ .{ 3, 19 }, .{ 3, 5 }, .{ 9, 5 }, .{ 11, 8 }, .{ 21, 8 }, .{ 21, 19 }, .{ 2.2, 19 } }, t, color),
        .chip => {
            stroke(rs, &.{ .{ 7, 7 }, .{ 17, 7 }, .{ 17, 17 }, .{ 7, 17 }, .{ 7, 6.2 } }, t, color);
            for ([_]f32{ 10, 14 }) |x| {
                stroke(rs, &.{ .{ x, 3 }, .{ x, 7 } }, t, color);
                stroke(rs, &.{ .{ x, 17 }, .{ x, 21 } }, t, color);
                stroke(rs, &.{ .{ 3, x }, .{ 7, x } }, t, color);
                stroke(rs, &.{ .{ 17, x }, .{ 21, x } }, t, color);
            }
        },
    }
}

pub fn logo(src: std.builtin.SourceLocation, height: f32) void {
    var place = dvui.box(src, .{}, .{ .min_size_content = .all(height), .gravity_x = 0.5, .label = .{ .text = "Tishtrya" } });
    defer place.deinit();
    dvui.renderImage(.{ .imageFile = .{ .bytes = @embedFile("logo"), .name = "logo" } }, place.data().contentRectScale(), .{}) catch {};
}

/// The seven segments and the point on a field of 28 x 44.
pub fn digit(rs: dvui.RectScale, segments: u8) void {
    const bars = [8]Rect{
        .{ .x = 4, .y = 0, .w = 16, .h = 4 },
        .{ .x = 20, .y = 3, .w = 4, .h = 17 },
        .{ .x = 20, .y = 24, .w = 4, .h = 17 },
        .{ .x = 4, .y = 40, .w = 16, .h = 4 },
        .{ .x = 0, .y = 24, .w = 4, .h = 17 },
        .{ .x = 0, .y = 3, .w = 4, .h = 17 },
        .{ .x = 4, .y = 20, .w = 16, .h = 4 },
        .{ .x = 25.5, .y = 40, .w = 3, .h = 4 },
    };
    for (bars, 0..) |bar, k| {
        const on = segments >> @intCast(k) & 1 != 0;
        // Most boards have no point, so only a lit one is shown.
        if (k == 7 and !on) continue;
        rs.rectToPhysical(bar).fill(round(rs.s), .{ .color = plain(if (on) lit else unlit) });
    }
}

/// Many small shapes of one picture, drawn at once.
pub const Mesh = struct {
    vertexes: std.ArrayList(dvui.Vertex) = .empty,
    indices: std.ArrayList(dvui.Vertex.Index) = .empty,

    pub fn quad(m: *Mesh, points: [4]Point, color: Color) void {
        const a = dvui.currentWindow().arena();
        const n = m.vertexes.items.len;
        if (n + 4 > std.math.maxInt(dvui.Vertex.Index)) {
            // Full.  Draw it and begin a new one.
            m.draw();
            m.* = .{};
            return m.quad(points, color);
        }
        const pma: Color.PMA = .fromColor(color);
        m.vertexes.ensureUnusedCapacity(a, 4) catch return;
        m.indices.ensureUnusedCapacity(a, 6) catch return;
        for (points) |p| m.vertexes.appendAssumeCapacity(.{ .pos = p, .col = pma });
        for ([_]usize{ 0, 3, 2, 0, 2, 1 }) |k| m.indices.appendAssumeCapacity(@intCast(n + k));
    }

    pub fn rect(m: *Mesh, x: f32, y: f32, w: f32, h: f32, color: Color) void {
        m.quad(.{ .{ .x = x, .y = y }, .{ .x = x + w, .y = y }, .{ .x = x + w, .y = y + h }, .{ .x = x, .y = y + h } }, color);
    }

    /// A slanted line, `t` wide in x.
    pub fn slant(m: *Mesh, x0: f32, y0: f32, x1: f32, y1: f32, t: f32, color: Color) void {
        if (y0 < y1)
            m.quad(.{ .{ .x = x0, .y = y0 }, .{ .x = x0 + t, .y = y0 }, .{ .x = x1 + t, .y = y1 }, .{ .x = x1, .y = y1 } }, color)
        else
            m.slant(x1, y1, x0, y0, t, color);
    }

    pub fn draw(m: *Mesh) void {
        if (m.indices.items.len == 0) return;
        var bounds: Rect.Physical = .{ .x = std.math.floatMax(f32), .y = std.math.floatMax(f32) };
        var right: f32 = 0;
        var low: f32 = 0;
        for (m.vertexes.items) |v| {
            bounds.x = @min(bounds.x, v.pos.x);
            bounds.y = @min(bounds.y, v.pos.y);
            right = @max(right, v.pos.x);
            low = @max(low, v.pos.y);
        }
        bounds.w = right - bounds.x;
        bounds.h = low - bounds.y;
        dvui.renderTriangles(.{ .vertexes = m.vertexes.items, .indices = m.indices.items, .bounds = bounds }, null) catch {};
    }
};
