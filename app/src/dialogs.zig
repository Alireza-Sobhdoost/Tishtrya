// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! The questions that the window asks: a new project, boards, a board from a pin file, a
//! board of one's own, settings, the list of shortcuts, and who we are.
const std = @import("std");
const dvui = @import("dvui");
const tishtrya = @import("tishtrya");
const look = @import("look.zig");
const files = @import("files.zig");
const window = @import("window.zig");
const Ui = window.Ui;
const Example = tishtrya.template.Example;

pub const Kind = enum { none, new, entity, boards, import, new_board, settings, keys, update, about };

pub const State = struct {
    kind: Kind = .none,
    /// The first frame of this one.
    fresh: bool = false,
    name: [80]u8 = @splat(0),
    folder: [300]u8 = @splat(0),
    file: [600]u8 = @splat(0),
    mhz: [20]u8 = @splat(0),
    low: [200]u8 = @splat(0),
    editor: [200]u8 = @splat(0),
    counts: [4][8]u8 = @splat(@splat(0)),
    board: usize = 0,
    example: Example = .lights,
    screen: bool = true,
    buttons_low: bool = false,
    mode: usize = 0,
    /// The board that was just made.
    made: ?[]const u8 = null,
    report: []const u8 = "",
    problem: []const u8 = "",
    job: ?*tishtrya.host.Job = null,
    /// GHDL, Yosys and Zig, as the settings show them.
    tools: ?std.json.Parsed([]const ToolInfo) = null,
    /// What is in the folder that will be opened.
    survey: ?std.json.Parsed(Survey) = null,
    entity: usize = 0,
    /// Of the list of boards: 0 is what was found.
    pins: usize = 0,
    /// What was dropped or chosen, for "open".
    paths: []const []const u8 = &.{},
    /// The board of the chosen entity as a table, and what the person changed in it.
    sheet: Sheet = .{},
    rect: dvui.Rect = .{},
    id: dvui.Id = .zero,

    pub fn open(s: *State, ui: *Ui, kind: Kind) void {
        s.close(ui);
        s.kind = kind;
        s.fresh = true;
        put(&s.name, if (kind == .new) ui.host.place.freeName(ui.arena, "My project") catch "My project" else "");
        put(&s.editor, ui.now.settings.editor);
        put(&s.mhz, if (kind == .new_board) "50" else "");
        for (&s.counts, [_][]const u8{ "4", "8", "8", "4" }) |*c, x| put(c, x);
        s.mode = if (ui.now.settings.mode) |m| 1 + @as(usize, @intFromEnum(m)) else 0;
        ui.lists.old = true;
        dvui.refresh(null, @src(), null);
    }

    pub fn close(s: *State, ui: *Ui) void {
        ui.gpa.free(s.report);
        ui.gpa.free(s.problem);
        if (s.made) |m| ui.gpa.free(m);
        if (s.survey) |x| x.deinit();
        freeAll(ui.gpa, s.paths);
        s.sheet.deinit(ui);
        if (s.tools) |x| x.deinit();
        // An answer that still comes frees itself, see poll().
        if (s.job) |j| if (j.done.load(.acquire)) ui.host.finish(j);
        s.* = .{};
    }

    pub fn openSurvey(s: *State, ui: *Ui, paths: []const []const u8, answer_text: []const u8) void {
        s.open(ui, .entity);
        s.survey = std.json.parseFromSlice(Survey, ui.gpa, answer_text, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch return s.close(ui);
        s.paths = dupeAll(ui.gpa, paths);
        const folder = s.survey.?.value.folder;
        // The one that is open now
        for (s.survey.?.value.entities, 0..) |e, i| if (ui.working() and std.mem.eql(u8, folder, ui.now.folder) and std.ascii.eqlIgnoreCase(e.name, ui.now.top)) {
            s.entity = i;
        };
    }

    /// A pin file from somewhere else, for the folder that will be opened.
    pub fn addPins(s: *State, path: []const u8) void {
        put(&s.file, path);
        s.pins = 1;
    }

    pub fn setFolder(s: *State, path: []const u8) void {
        put(&s.folder, path);
    }

    pub fn setFile(s: *State, ui: *Ui, path: []const u8) void {
        _ = ui;
        put(&s.file, path);
        put(&s.name, std.fs.path.stem(path));
    }

    /// Another GHDL, Yosys or Zig.  "auto" is the one on PATH.
    pub fn setTool(s: *State, ui: *Ui, t: tishtrya.tools.Tool, path: []const u8) void {
        switch (t) {
            .ghdl => s.ask(ui, .{ .do = "settings", .ghdl = path }),
            .yosys => s.ask(ui, .{ .do = "settings", .yosys = path }),
            .zig => s.ask(ui, .{ .do = "settings", .zig = path }),
        }
    }

    fn ask(s: *State, ui: *Ui, command: anytype) void {
        if (s.job != null) return;
        ui.gpa.free(s.problem);
        s.problem = "";
        s.job = ui.host.begun(command);
    }

    const Answer = struct { ok: bool = false, @"error": []const u8 = "", board: []const u8 = "", report: []const u8 = "", tools: ?std.json.Value = null };

    /// The answer, once.
    fn answer(s: *State, ui: *Ui) ?Answer {
        const j = s.job orelse return null;
        if (!j.done.load(.acquire)) return null;
        s.job = null;
        defer ui.host.finish(j);
        ui.lists.old = true;
        const a = std.json.parseFromSliceLeaky(Answer, ui.arena, ui.arena.dupe(u8, j.answer) catch "", .{ .ignore_unknown_fields = true }) catch Answer{};
        if (!a.ok) s.problem = ui.gpa.dupe(u8, a.@"error") catch "";
        return a;
    }
};

pub fn dupeAll(gpa: std.mem.Allocator, list: []const []const u8) []const []const u8 {
    const to = gpa.alloc([]const u8, list.len) catch return &.{};
    for (to, list) |*x, from| x.* = gpa.dupe(u8, from) catch "";
    return to;
}

pub fn freeAll(gpa: std.mem.Allocator, list: []const []const u8) void {
    for (list) |x| gpa.free(x);
    gpa.free(list);
}

const Setup = tishtrya.project.Setup;

/// A design's board like a spreadsheet: a row for every port.
const Sheet = struct {
    const Found = struct { ok: bool = false, @"error": []const u8 = "", setup: Setup = .{} };

    job: ?*tishtrya.host.Job = null,
    found: ?std.json.Parsed(Found) = null,
    /// The entity and the board that it is about.
    of: ?[2]usize = null,
    /// For every row: null as it was found, or on at 0.
    low: []?bool = &.{},
    turned: bool = false,
    mhz: [20]u8 = @splat(0),
    was: [20]u8 = @splat(0),

    fn deinit(t: *Sheet, ui: *Ui) void {
        if (t.job) |j| if (j.done.load(.acquire)) ui.host.finish(j);
        t.forget(ui);
        t.* = .{};
    }

    fn forget(t: *Sheet, ui: *Ui) void {
        if (t.found) |x| x.deinit();
        ui.gpa.free(t.low);
        t.found = null;
        t.low = &.{};
    }

    /// Asks again after another choice.
    fn follow(t: *Sheet, ui: *Ui, now: [2]usize, paths: []const []const u8, top: []const u8, board: ?[]const u8) void {
        if (t.job) |j| {
            if (!j.done.load(.acquire)) return;
            t.job = null;
            defer ui.host.finish(j);
            t.forget(ui);
            t.found = std.json.parseFromSlice(Found, ui.gpa, j.answer, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch null;
            const x = if (t.found) |*f| &f.value.setup else return;
            t.low = ui.gpa.alloc(?bool, x.rows.len) catch &.{};
            @memset(t.low, null);
            t.turned = false;
            put(&t.mhz, "");
            for (x.rows) |r| if (r.hz) |hz| {
                put(&t.mhz, std.fmt.allocPrint(ui.arena, "{d}", .{@as(f64, @floatFromInt(hz)) / 1e6}) catch "");
                break;
            };
            t.was = t.mhz;
        }
        if (t.of) |of| if (of[0] == now[0] and of[1] == now[1]) return;
        t.of = now;
        t.job = ui.host.begun(.{ .do = "setup", .paths = paths, .top = top, .board = board });
    }

    fn newSpeed(t: *const Sheet) ?f64 {
        if (std.mem.eql(u8, get(&t.mhz), get(&t.was))) return null;
        return std.fmt.parseFloat(f64, get(&t.mhz)) catch null;
    }

    /// The ports that the person set to this level.
    fn changed(t: *const Sheet, a: std.mem.Allocator, low: bool) []const u8 {
        const f = if (t.found) |*x| &x.value.setup else return "";
        var text: []const u8 = "";
        for (f.rows, 0..) |r, i| if (i < t.low.len and t.low[i] != null and t.low[i].? == low and r.low != low) {
            text = std.fmt.allocPrint(a, "{s}{s}{s}", .{ text, if (text.len == 0) "" else ",", r.port }) catch return text;
        };
        return text;
    }

    fn firstDigit(t: *const Sheet) ?[]const u8 {
        const f = if (t.found) |*x| &x.value.setup else return null;
        if (!t.turned) return null;
        return if (f.first_digit == .left) "right" else "left";
    }

    const titles = [_][]const u8{ "Port", "Part", "Pins", "On at", "Where from" };
    const widths = [_]f32{ 0.25, 0.17, 0.24, 0.17, 0.17 };

    fn show(t: *Sheet, ui: *Ui, w: f32, h: f32) void {
        const c = look.c;
        const a = ui.arena;
        const found = if (t.found) |*x| &x.value else return look.text(@src(), "Reading the ports", .{ .color = c.dim });
        if (!found.ok) return look.paragraph(@src(), found.@"error", .{ .color = c.dim, .tag = "sheet problem" });
        const x = &found.setup;
        if (x.rows.len == 0) return look.paragraph(@src(), "This entity has no ports that a board could use.", .{ .color = c.dim });
        const bar = 12;
        {
            var head = dvui.box(@src(), .{ .dir = .horizontal }, .{ .border = .{ .x = 1, .y = 1 }, .color_border = look.plain(c.line) });
            defer head.deinit();
            for (titles, widths, 0..) |name, part, k| {
                var place = cell(k, (w - bar) * part, c.button);
                defer place.deinit();
                look.text(@src(), name, .{ .font = look.smallStrong(), .pad = pad });
            }
        }
        {
            var scroll = dvui.scrollArea(@src(), .{}, .{ .background = false, .padding = .{}, .min_size_content = .{ .w = w, .h = 0 }, .max_size_content = .{ .w = w, .h = h }, .tag = "sheet" });
            defer scroll.deinit();
            var clock = false;
            for (x.rows, 0..) |*r, i| {
                var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = i, .border = .{ .x = 1 }, .color_border = look.plain(c.line) });
                defer row.deinit();
                const mine = t.low.len > i and t.low[i] != null and t.low[i] != r.low or r.hz != null and t.newSpeed() != null;
                const has_value = r.low != null or r.hz != null;
                const quiet = r.part == .nothing;
                {
                    var place = cell(0, (w - bar) * widths[0], c.input);
                    defer place.deinit();
                    look.text(@src(), ends(a, r.port, ','), .{ .font = look.mono(), .color = if (quiet) c.dim else c.ink, .pad = pad });
                }
                {
                    var place = cell(1, (w - bar) * widths[1], c.input);
                    defer place.deinit();
                    look.text(@src(), switch (r.part) {
                        .clock => "Clock",
                        .reset => "Reset",
                        .button => "Button",
                        .@"switch" => "Switch",
                        .light => "Light",
                        .digit => "Digit",
                        .turn => "Digit select",
                        .screen => "Screen",
                        .nothing => "Not connected",
                    }, .{ .font = look.small(), .color = if (quiet) c.dim else c.ink, .pad = pad });
                }
                {
                    var place = cell(2, (w - bar) * widths[2], c.input);
                    defer place.deinit();
                    look.text(@src(), ends(a, r.pins, ' '), .{ .font = look.smallMono(), .color = c.dim, .pad = pad });
                }
                {
                    var place = cell(3, (w - bar) * widths[3], c.input);
                    defer place.deinit();
                    if (r.hz) |hz| {
                        if (!clock) {
                            clock = true;
                            var both = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both });
                            defer both.deinit();
                            var e = dvui.textEntry(@src(), .{ .text = .{ .buffer = &t.mhz } }, .{ .tag = "sheet mhz", .background = false, .border = .{}, .margin = .{}, .padding = pad, .min_size_content = .{ .w = look.em(34), .h = look.mono().lineHeight() }, .max_size_content = .{ .w = look.em(34), .h = look.mono().lineHeight() }, .gravity_y = 0.5, .font = look.mono() });
                            if (dvui.focusedWidgetId() == e.data().id) ui.typing = true;
                            e.deinit();
                            look.text(@src(), "MHz", .{ .font = look.small(), .color = c.dim });
                        } else look.text(@src(), std.fmt.allocPrint(a, "{d} MHz", .{t.newSpeed() orelse @as(f64, @floatFromInt(hz)) / 1e6}) catch "", .{ .font = look.mono(), .pad = pad });
                    } else if (r.low) |was| if (i < t.low.len) {
                        const low = t.low[i] orelse was;
                        var both = dvui.box(@src(), .{ .dir = .horizontal, .equal_space = true }, .{ .expand = .both });
                        defer both.deinit();
                        for ([_]bool{ true, false }, 0..) |side, k| if (level(r.port, k, side == low)) {
                            t.low[i] = side;
                        };
                    };
                }
                {
                    var place = cell(4, (w - bar) * widths[4], c.input);
                    defer place.deinit();
                    if (has_value) source(if (mine) .you else r.why);
                }
            }
        }
        if (x.digits.len > 1) {
            var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .margin = .{ .y = 14 } });
            defer row.deinit();
            {
                var panel = dvui.box(@src(), .{ .dir = .horizontal }, .{ .background = true, .color_fill = look.plain(look.glass), .corners = .all(5), .padding = .{ .x = 10, .y = 8, .w = 4, .h = 8 }, .tag = "digit order" });
                defer panel.deinit();
                const n = @min(x.digits.len, 8);
                for (0..n) |i| {
                    const left = (x.first_digit == .left) != t.turned;
                    var one = dvui.box(@src(), .{}, .{ .id_extra = i, .min_size_content = .{ .w = 24, .h = 32 } });
                    defer one.deinit();
                    var rs = one.data().contentRectScale();
                    rs.s *= 0.72;
                    look.digit(rs, shapes[(if (left) i else n - 1 - i) % 10]);
                }
            }
            _ = dvui.spacer(@src(), .{ .min_size_content = .width(12) });
            var words = dvui.box(@src(), .{ .dir = .vertical }, .{ .gravity_y = 0.5 });
            {
                const first = x.digits[if (t.turned) x.digits.len - 1 else 0];
                look.text(@src(), std.fmt.allocPrint(a, "{s} is on the left", .{first}) catch "", .{ .pad = .{ .h = 2 } });
                source(if (t.turned) .you else x.digits_why);
            }
            words.deinit();
            _ = dvui.spacer(@src(), .{ .min_size_content = .width(16) });
            if (look.button(@src(), "Turn around", .{ .small = true, .tag = "turn order" })) t.turned = !t.turned;
        }
        look.paragraph(@src(), "On at 0: the pin is 0 while the button is pressed or the light is lit. Check the guesses, your files do not say it.", .{ .font = look.small(), .color = c.dim, .pad = .{ .y = 12 } });
    }

    const pad: dvui.Rect = .{ .x = 8, .y = 5, .w = 6, .h = 5 };
    const shapes = [10]u8{ 0x3f, 0x06, 0x5b, 0x4f, 0x66, 0x6d, 0x7d, 0x07, 0x7f, 0x6f };

    fn cell(id: usize, w: f32, fill: dvui.Color) *dvui.BoxWidget {
        return dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = id, .background = true, .color_fill = look.plain(fill), .border = .{ .w = 1, .h = 1 }, .color_border = look.plain(look.c.line), .corners = .all(0), .expand = .vertical, .min_size_content = .{ .w = w - 1, .h = look.em(27) }, .max_size_content = .width(w - 1) });
    }

    /// 0 or 1 in a cell.
    fn level(port: []const u8, k: usize, now: bool) bool {
        const c = look.c;
        const a = dvui.currentWindow().arena();
        var b: dvui.ButtonWidget = undefined;
        b.init(@src(), .{}, .{ .id_extra = k, .tag = std.fmt.allocPrint(a, "level {s} {d}", .{ port, k }) catch "", .expand = .both, .margin = .{}, .padding = .{}, .border = .{}, .corners = .all(0), .color_fill = look.plain(if (now) c.edge.lerp(c.button, 0.55) else c.input), .color_fill_hover = look.plain(c.button) });
        defer b.deinit();
        b.processEvents();
        b.drawBackground();
        dvui.labelNoFmt(@src(), if (k == 0) "0" else "1", .{}, .{ .padding = .{}, .gravity_x = 0.5, .gravity_y = 0.5, .font = look.mono(), .color_text = look.plain(if (now) c.ink else c.dim) });
        b.drawFocus();
        return b.clicked();
    }

    fn source(from: Setup.Why) void {
        look.text(@src(), switch (from) {
            .you => "You",
            .file => "Pin file",
            .name => "Its name",
            .code => "The VHDL",
            .guess => "A guess",
            .known => "Known board",
            .last => "Last time",
            .board => "The board",
        }, .{ .font = if (from == .guess or from == .you) look.smallStrong() else look.small(), .color = switch (from) {
            .guess => look.c.chosen,
            .you => look.c.signal,
            else => look.c.dim,
        }, .pad = if (std.mem.eql(u8, dvui.parentGet().data().options.name orelse "", "Box") and dvui.parentGet().data().options.max_size_content != null) pad else .{} });
    }

    /// The first and the last of a long list.
    fn ends(a: std.mem.Allocator, list: []const u8, by: u8) []const u8 {
        const n = std.mem.count(u8, list, &.{by}) + 1;
        if (n <= 3) return list;
        const first = list[0..std.mem.indexOfScalar(u8, list, by).?];
        const last = list[std.mem.lastIndexOfScalar(u8, list, by).? + 1 ..];
        return std.fmt.allocPrint(a, "{s} … {s}", .{ first, last }) catch list;
    }
};

const Survey = tishtrya.project.Survey;
const ToolInfo = tishtrya.host.ToolInfo;

fn put(to: []u8, text: []const u8) void {
    @memset(to, 0);
    const n = @min(text.len, to.len - 1);
    @memcpy(to[0..n], text[0..n]);
}
fn get(from: []const u8) []const u8 {
    return std.mem.trim(u8, std.mem.sliceTo(from, 0), " ");
}
fn orNull(text: []const u8) ?[]const u8 {
    return if (text.len == 0) null else text;
}

pub fn show(ui: *Ui) void {
    const s = &ui.dialog;
    if (s.kind == .none) return;
    ui.lists.read(ui);
    const heading = switch (s.kind) {
        .none => unreachable,
        .new => "New project",
        .entity => "Open a design",
        .boards => "Boards",
        .import => "A board from a pin file",
        .new_board => "A board without a pin file",
        .settings => "Settings",
        .keys => "Keyboard shortcuts",
        .update => "A newer version",
        .about => "About Tishtrya",
    };
    const all = dvui.windowRect();
    const w = @min(all.w - 40, look.em(switch (s.kind) {
        .keys => 860,
        .entity => 1060,
        else => 600,
    }));
    var open = true;
    // Always in the middle, also when it grows.
    if (s.fresh) s.rect = .{} else if (dvui.minSizeGet(s.id)) |m| {
        s.rect.w = m.w;
        s.rect.h = @min(m.h, all.h - 20);
    }
    const high = @min(all.h - 40, s.rect.h);
    s.rect.x = (all.w - s.rect.w) / 2;
    s.rect.y = @max(10, (all.h - high) / 2.4);
    var fw = dvui.floatingWindow(@src(), .{ .modal = true, .modal_alpha = 150, .rect = &s.rect, .open_flag = &open, .resize = .none, .stay_above_parent_window = true }, .{
        .id_extra = @intFromEnum(s.kind),
        .min_size_content = .{ .w = w, .h = 0 },
        .max_size_content = .{ .w = w, .h = all.h - 60 },
        .padding = .{ .x = 22, .y = 16, .w = 22, .h = 18 },
        .corners = .all(8),
        .tag = "dialog",
        .color_text = look.plain(.black),
    });
    defer fw.deinit();
    s.id = fw.data().id;
    {
        var top = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .margin = .{ .h = 12 } });
        defer top.deinit();
        look.text(@src(), heading, .{ .font = look.title() });
        var right = dvui.box(@src(), .{}, .{ .gravity_x = 1 });
        defer right.deinit();
        if (look.button(@src(), "Close", .{ .key = "Esc", .small = true, .tag = "dialog close" })) open = false;
    }
    {
        var scroll = dvui.scrollArea(@src(), .{}, .{ .expand = .both, .background = false, .max_size_content = .height(all.h - 150) });
        defer scroll.deinit();
        switch (s.kind) {
            .none => {},
            .new => new(ui, s, &open),
            .entity => entity(ui, s, &open, w, all.h),
            .boards => boards(ui, s, &open),
            .import => import(ui, s, &open),
            .new_board => newBoard(ui, s),
            .settings => settings(ui, s),
            .keys => keys(ui),
            .update => update(ui, s, &open),
            .about => about(),
        }
        if (s.problem.len != 0) look.paragraph(@src(), s.problem, .{ .color = look.c.chosen, .pad = .{ .y = 10 }, .tag = "problem" });
    }
    s.fresh = false;
    if (!open and s.kind != .none) s.close(ui);
}

/// The name of a field, and the field at its right.
const Field = struct {
    row: *dvui.BoxWidget,
    fn init(name: []const u8, id: usize) Field {
        const row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = id, .expand = .horizontal, .margin = .{ .y = 5, .h = 5 } });
        var label = dvui.box(@src(), .{}, .{ .min_size_content = .{ .w = look.em(130), .h = 0 }, .gravity_y = 0.5 });
        look.text(@src(), name, .{ .color = look.c.dim });
        label.deinit();
        return .{ .row = row };
    }
    fn deinit(f: Field) void {
        f.row.deinit();
    }
};

fn entry(ui: *Ui, buffer: []u8, id: usize, tag: []const u8, hint: []const u8, wide: bool, first: bool) bool {
    var e = dvui.textEntry(@src(), .{ .text = .{ .buffer = buffer }, .placeholder = hint }, .{ .id_extra = id, .tag = tag, .expand = if (wide) .horizontal else null, .padding = .{ .x = 8, .y = 5, .w = 8, .h = 5 }, .min_size_content = .{ .w = look.em(90), .h = look.body().lineHeight() }, .margin = .{}, .gravity_y = 0.5, .color_fill = look.plain(look.c.input), .font = look.body() });
    defer e.deinit();
    if (first) dvui.focusWidget(e.data().id, null, null);
    if (dvui.focusedWidgetId() == e.data().id) ui.typing = true;
    return e.enter_pressed;
}

/// One of several, side by side.
fn choice(names: []const []const u8, now: usize, tag: []const u8) ?usize {
    var row = dvui.flexbox(@src(), .{ .justify_content = .start }, .{ .expand = .horizontal, .gravity_y = 0.5 });
    defer row.deinit();
    var got: ?usize = null;
    const a = dvui.currentWindow().arena();
    for (names, 0..) |x, i| {
        if (i != 0) _ = dvui.spacer(@src(), .{ .id_extra = i, .min_size_content = .width(6) });
        if (look.button(@src(), x, .{ .id = i, .chosen = i == now, .small = true, .tag = std.fmt.allocPrint(a, "{s} {s}", .{ tag, x }) catch x })) got = i;
    }
    return got;
}

fn end() *dvui.BoxWidget {
    return dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_x = 1, .margin = .{ .y = 16 } });
}

fn boardNames(ui: *Ui) []const []const u8 {
    const names = ui.arena.alloc([]const u8, ui.lists.boards.len) catch return &.{};
    for (names, ui.lists.boards) |*n, *b| n.* = b.name;
    return names;
}

fn new(ui: *Ui, s: *State, open: *bool) void {
    var go = false;
    {
        const f = Field.init("Name", 0);
        defer f.deinit();
        go = entry(ui, &s.name, 0, "name", "", true, s.fresh);
    }
    const names = boardNames(ui);
    if (names.len != 0) {
        const f = Field.init("Board", 1);
        defer f.deinit();
        s.board = @min(s.board, names.len - 1);
        _ = dvui.dropdown(@src(), names, .{ .choice = &s.board }, .{}, .{ .expand = .horizontal, .margin = .{}, .font = look.body(), .tag = "board list" });
    }
    {
        const f = Field.init("Begin with", 2);
        defer f.deinit();
        const titles = [_][]const u8{ "Lights", "Screen", "Nothing" };
        if (choice(&titles, @intFromEnum(s.example), "example")) |i| s.example = @enumFromInt(i);
    }
    look.paragraph(@src(), switch (s.example) {
        .lights => "A counter that shows its number with the lights and digits of the board.",
        .screen => "A square on the screen that you move with the buttons.",
        .empty => "Only the inputs and outputs of the board, ready for your code.",
    }, .{ .color = look.c.dim, .pad = .{ .x = look.em(130), .h = 6 } });
    {
        const f = Field.init("Folder", 3);
        defer f.deinit();
        _ = entry(ui, &s.folder, 3, "folder", "Tishtrya in your home folder", true, false);
        _ = dvui.spacer(@src(), .{ .min_size_content = .width(8) });
        if (look.button(@src(), "Choose", .{ .small = true, .tag = "choose folder" })) files.choose(.folder, if (get(&s.folder).len != 0) get(&s.folder) else ui.host.place.projects(ui.arena) catch "");
    }
    var row = end();
    defer row.deinit();
    if (look.button(@src(), "Create project", .{ .chosen = true, .tag = "create" }) or go) {
        ui.host.later(.{ .do = "new", .name = get(&s.name), .board = if (ui.lists.boards.len == 0) null else @as(?[]const u8, ui.lists.boards[s.board].id), .folder = orNull(get(&s.folder)), .example = @tagName(s.example) });
        open.* = false;
    }
}

/// `path` as it is seen from the folder.
fn within(folder: []const u8, path: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, path, folder)) std.mem.trimStart(u8, path[folder.len..], "/") else path;
}

fn entity(ui: *Ui, s: *State, open: *bool, w: f32, room: f32) void {
    const c = look.c;
    const found = (s.survey orelse return).value;
    const a = ui.arena;
    look.paragraph(@src(), found.folder, .{ .font = look.smallMono(), .color = c.dim, .pad = .{ .h = 10 }, .tag = "survey folder" });
    var columns = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
    const left = (w - 24) * 0.27;
    {
        var side = dvui.box(@src(), .{ .dir = .vertical }, .{ .min_size_content = .width(left), .max_size_content = .width(left) });
        defer side.deinit();
        look.text(@src(), "The whole design", .{ .font = look.strong(), .pad = .{ .h = 8 } });
        var scroll = dvui.scrollArea(@src(), .{}, .{ .expand = .horizontal, .background = false, .max_size_content = .height(@max(160, room - look.em(300))) });
        defer scroll.deinit();
        var parts = false;
        for (found.entities, 0..) |*e, i| {
            if (e.part and !parts) {
                parts = true;
                look.text(@src(), "Parts of other entities", .{ .font = look.small(), .color = c.dim, .pad = .{ .y = 14, .h = 4 } });
            }
            const now = i == s.entity;
            var b: dvui.ButtonWidget = undefined;
            b.init(@src(), .{}, .{ .id_extra = i, .tag = std.fmt.allocPrint(a, "entity {s}", .{e.name}) catch "", .expand = .horizontal, .margin = .{ .h = 4 }, .padding = .{ .x = look.em(12), .w = look.em(12), .y = look.em(7), .h = look.em(7) }, .border = .all(1), .color_border = look.plain(if (now) c.chosen else c.line), .color_fill = look.plain(if (now) c.chosen else c.panel), .color_fill_hover = look.plain(if (now) c.chosen else c.button) });
            defer b.deinit();
            b.processEvents();
            b.drawBackground();
            {
                var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
                defer row.deinit();
                var texts = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .horizontal });
                look.text(@src(), e.name, .{ .font = look.strong(), .color = if (now) c.on_chosen else c.ink });
                look.text(@src(), within(found.folder, e.file), .{ .font = look.smallMono(), .color = if (now) c.on_chosen else c.dim, .pad = .{ .y = 2 } });
                texts.deinit();
                if (left > look.em(240)) look.text(@src(), if (e.files == 1) "1 file" else std.fmt.allocPrint(a, "{d} files", .{e.files}) catch "", .{ .font = look.small(), .color = if (now) c.on_chosen else c.dim, .x = 1 });
            }
            b.drawFocus();
            if (b.clicked()) s.entity = i;
        }
    }
    const e = &found.entities[@min(s.entity, found.entities.len - 1)];
    // What stands in the list, and what it means for "open"
    var names: std.ArrayList([]const u8) = .empty;
    var values: std.ArrayList(?[]const u8) = .empty;
    const Add = struct {
        fn add(at: std.mem.Allocator, n: *std.ArrayList([]const u8), v: *std.ArrayList(?[]const u8), name: []const u8, value: ?[]const u8) void {
            n.append(at, name) catch return;
            v.append(at, value) catch {};
        }
    };
    Add.add(a, &names, &values, if (e.board) |x|
        std.fmt.allocPrint(a, "{s}, like last time", .{x}) catch ""
    else if (e.pins) |x|
        within(found.folder, x)
    else
        "None", null);
    const own = get(&s.file);
    if (own.len != 0) Add.add(a, &names, &values, within(found.folder, own), own);
    for (found.pins) |x| if (e.board != null or !std.mem.eql(u8, x, e.pins orelse "")) Add.add(a, &names, &values, within(found.folder, x), x);
    for (ui.lists.boards) |*b| Add.add(a, &names, &values, b.name, b.id);
    if (e.board != null or e.pins != null) Add.add(a, &names, &values, "None", "");
    s.pins = @min(s.pins, names.items.len - 1);
    _ = dvui.spacer(@src(), .{ .min_size_content = .width(24) });
    {
        var side = dvui.box(@src(), .{ .dir = .vertical }, .{ .min_size_content = .width(w - left - 24), .max_size_content = .width(w - left - 24) });
        defer side.deinit();
        look.text(@src(), "The board", .{ .font = look.strong(), .pad = .{ .h = 8 } });
        {
            var f = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .margin = .{ .h = 10 } });
            defer f.deinit();
            _ = dvui.dropdown(@src(), names.items, .{ .choice = &s.pins }, .{}, .{ .expand = .horizontal, .margin = .{}, .font = look.body(), .tag = "pins list" });
            _ = dvui.spacer(@src(), .{ .min_size_content = .width(8) });
            if (look.button(@src(), "Choose a pin file", .{ .small = true, .tag = "choose pins" })) files.choose(.pins, found.folder);
        }
        s.sheet.follow(ui, .{ s.entity, s.pins }, s.paths, e.name, values.items[s.pins]);
        s.sheet.show(ui, w - left - 24, @max(150, room - look.em(430)));
    }
    columns.deinit();
    var row = end();
    defer row.deinit();
    if (look.button(@src(), std.fmt.allocPrint(a, "Open {s}", .{e.name}) catch "Open", .{ .chosen = true, .tag = "open entity", .focus = s.fresh })) {
        ui.host.later(.{ .do = "open", .paths = s.paths, .top = e.name, .board = values.items[s.pins], .low = s.sheet.changed(a, true), .high = s.sheet.changed(a, false), .first_digit = s.sheet.firstDigit(), .mhz = s.sheet.newSpeed() });
        open.* = false;
    }
}

fn boards(ui: *Ui, s: *State, open: *bool) void {
    const c = look.c;
    _ = s.answer(ui);
    const now = if (ui.player) |p| if (p.board) |b| b.name else "" else "";
    look.paragraph(@src(), if (ui.working()) "Click a board to put this design on it." else "These boards are ready. More come from the pin file of your board.", .{ .color = c.dim, .pad = .{ .h = 10 } });
    for (ui.lists.boards, 0..) |*b, i| {
        look.line(@src(), i);
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = i, .expand = .horizontal, .padding = .{ .y = 8, .h = 8 } });
        defer row.deinit();
        {
            var texts = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .horizontal });
            defer texts.deinit();
            look.text(@src(), b.name, .{ .font = look.strong(), .color = if (std.mem.eql(u8, b.name, now)) c.chosen else c.ink });
            var out: std.ArrayList(u8) = .empty;
            const a = ui.arena;
            out.print(a, "{d} MHz", .{@as(f64, @floatFromInt(b.hz)) / 1e6}) catch {};
            for ([_]struct { usize, []const u8 }{ .{ b.buttons, "buttons" }, .{ b.switches, "switches" }, .{ b.leds, "lights" }, .{ b.digits, "digits" } }) |x| if (x[0] != 0) out.print(a, ", {d} {s}", .{ x[0], x[1] }) catch {};
            if (b.screen) out.appendSlice(a, ", screen") catch {};
            look.text(@src(), out.items, .{ .font = look.small(), .color = c.dim, .pad = .{ .y = 2 } });
        }
        if (!b.built_in) {
            if (look.link(@src(), "Remove", .{ .font = look.small(), .color = c.edge, .pad = .{ .x = 10, .w = 10 }, .tag = std.fmt.allocPrint(ui.arena, "remove {s}", .{b.id}) catch "" })) s.ask(ui, .{ .do = "remove_board", .name = b.id });
        }
        if (ui.working() and look.button(@src(), "Use", .{ .small = true, .chosen = std.mem.eql(u8, b.name, now), .tag = std.fmt.allocPrint(ui.arena, "use {s}", .{b.id}) catch "" })) {
            ui.host.later(.{ .do = "use_board", .name = b.id });
            open.* = false;
        }
    }
    var row = end();
    defer row.deinit();
    if (look.button(@src(), "Make one without a pin file", .{ .tag = "new board" })) return s.open(ui, .new_board);
    _ = dvui.spacer(@src(), .{ .min_size_content = .width(8) });
    if (look.button(@src(), "From a pin file", .{ .chosen = true, .tag = "import board" })) files.choose(.pins, ui.folder());
}

fn import(ui: *Ui, s: *State, open: *bool) void {
    const c = look.c;
    if (s.answer(ui)) |a| if (a.ok) {
        s.made = ui.gpa.dupe(u8, a.board) catch null;
        // Its last lines are about options of the command line.
        const end_of = std.mem.indexOf(u8, a.report, "\nPlease check the active levels") orelse a.report.len;
        s.report = ui.gpa.dupe(u8, std.mem.trim(u8, a.report[0..end_of], "\n")) catch "";
    };
    if (s.made) |id| {
        look.text(@src(), "The board is ready.", .{ .font = look.strong(), .color = c.signal, .tag = "board made" });
        look.paragraph(@src(), s.report, .{ .font = look.smallMono(), .color = c.dim, .pad = .{ .y = 8 } });
        look.paragraph(@src(), "A pin file does not say whether a button gives 0 or 1. If something works the wrong way round, choose the file again and fill in \"Give 0 when on\".", .{ .color = c.dim, .pad = .{ .y = 8 } });
        var row = end();
        defer row.deinit();
        if (ui.working() and look.button(@src(), "Use it for the open design", .{ .tag = "use made" })) {
            ui.host.later(.{ .do = "use_board", .name = id });
            open.* = false;
        }
        _ = dvui.spacer(@src(), .{ .min_size_content = .width(8) });
        if (look.button(@src(), "Open VHDL files for it", .{ .chosen = true, .tag = "open for made" })) files.choose(.vhdl, std.fs.path.dirname(get(&s.file)) orelse ui.folder());
        return;
    }
    look.paragraph(@src(), std.fmt.allocPrint(ui.arena, "Tishtrya finds the screen, buttons and lights of the board in {s}.", .{std.fs.path.basename(get(&s.file))}) catch "", .{ .color = c.dim, .pad = .{ .h = 8 } });
    var go = false;
    {
        const f = Field.init("Name", 0);
        defer f.deinit();
        go = entry(ui, &s.name, 0, "name", "", true, s.fresh);
    }
    {
        const f = Field.init("Clock, in MHz", 1);
        defer f.deinit();
        go = entry(ui, &s.mhz, 1, "mhz", "from the file", false, false) or go;
    }
    {
        const f = Field.init("Give 0 when on", 2);
        defer f.deinit();
        go = entry(ui, &s.low, 2, "low", "for example KEY,LED (usually found by itself)", true, false) or go;
    }
    var row = end();
    defer row.deinit();
    if (look.button(@src(), "Make the board", .{ .chosen = true, .tag = "make" }) or go) {
        const mhz: ?f64 = if (get(&s.mhz).len == 0) null else std.fmt.parseFloat(f64, get(&s.mhz)) catch return complain(ui, s, "The clock is a number, such as 50");
        s.ask(ui, .{ .do = "import_board", .file = get(&s.file), .name = orNull(get(&s.name)), .mhz = mhz, .low = get(&s.low), .replace = true });
    }
}

fn complain(ui: *Ui, s: *State, text: []const u8) void {
    ui.gpa.free(s.problem);
    s.problem = ui.gpa.dupe(u8, text) catch "";
}

fn newBoard(ui: *Ui, s: *State) void {
    if (s.answer(ui)) |a| if (a.ok) {
        ui.say(std.fmt.allocPrint(ui.arena, "The board {s} is in the list now", .{a.board}) catch "");
        return s.open(ui, .boards);
    };
    look.paragraph(@src(), "For a design of your own that has no real board yet. The new project then has these inputs and outputs.", .{ .color = look.c.dim, .pad = .{ .h = 8 } });
    {
        const f = Field.init("Name", 0);
        defer f.deinit();
        _ = entry(ui, &s.name, 0, "name", "My board", true, s.fresh);
    }
    {
        const f = Field.init("Clock, in MHz", 1);
        defer f.deinit();
        _ = entry(ui, &s.mhz, 1, "mhz", "", false, false);
    }
    const names = [_][]const u8{ "Buttons", "Switches", "Lights", "Digits" };
    const tags = [_][]const u8{ "count buttons", "count switches", "count lights", "count digits" };
    for (names, tags, &s.counts, 0..) |n, t, *x, i| {
        const f = Field.init(n, 2 + i);
        defer f.deinit();
        _ = entry(ui, x, 2 + i, t, "0", false, false);
    }
    {
        const f = Field.init("Screen", 6);
        defer f.deinit();
        if (choice(&.{ "Yes", "No" }, if (s.screen) 0 else 1, "screen")) |i| s.screen = i == 0;
    }
    {
        const f = Field.init("A pressed button", 7);
        defer f.deinit();
        if (choice(&.{ "gives 1", "gives 0" }, if (s.buttons_low) 1 else 0, "button")) |i| s.buttons_low = i == 1;
    }
    var row = end();
    defer row.deinit();
    if (look.button(@src(), "Make the board", .{ .chosen = true, .tag = "make" })) {
        var n: [4]u32 = undefined;
        for (&n, &s.counts) |*to, *x| to.* = if (get(x).len == 0) 0 else std.fmt.parseInt(u32, get(x), 10) catch return complain(ui, s, "How many buttons, switches, lights and digits? These are numbers");
        const mhz = std.fmt.parseFloat(f64, get(&s.mhz)) catch return complain(ui, s, "The clock is a number, such as 50");
        s.ask(ui, .{ .do = "new_board", .name = orNull(get(&s.name)) orelse "My board", .mhz = mhz, .buttons = n[0], .switch_count = n[1], .leds = n[2], .digits = n[3], .screen = s.screen, .low = if (s.buttons_low) "btn" else "" });
    }
}

/// ~ for the person's own folder
fn short(ui: *Ui, path: []const u8) []const u8 {
    const home = tishtrya.system.home(ui.host.environ);
    if (home.len < 2 or !std.mem.startsWith(u8, path, home) or path.len == home.len or path[home.len] != '/') return path;
    return std.fmt.allocPrint(ui.arena, "~{s}", .{path[home.len..]}) catch path;
}

fn settings(ui: *Ui, s: *State) void {
    const now = &ui.now.settings;
    const h = ui.host;
    {
        const f = Field.init("Colours", 0);
        defer f.deinit();
        if (choice(&.{ "Dark", "Light" }, if (now.light) 1 else 0, "colours")) |i| h.later(.{ .do = "settings", .light = i == 1 });
    }
    {
        const f = Field.init("Size", 1);
        defer f.deinit();
        const sizes = [_]f32{ 0.85, 1, 1.15, 1.35 };
        var nearest: usize = 0;
        for (sizes, 0..) |x, i| if (@abs(x - now.sizes) < @abs(sizes[nearest] - now.sizes)) {
            nearest = i;
        };
        if (choice(&.{ "Small", "Normal", "Large", "Very large" }, nearest, "size")) |i| h.later(.{ .do = "settings", .sizes = sizes[i] });
    }
    {
        const f = Field.init("Runs on", 2);
        defer f.deinit();
        const Mode = @TypeOf(now.mode.?);
        const list = [_]?Mode{ null, .gpu, .compiled, .changed };
        var at: usize = 0;
        for (list, 0..) |m, i| if (std.meta.eql(m, now.mode)) {
            at = i;
        };
        if (choice(&.{ "The fastest", "Graphics card", "Processor", "Processor, no Zig" }, at, "mode")) |i| {
            if (list[i]) |m| h.later(.{ .do = "settings", .mode = @tagName(m) }) else h.later(.{ .do = "settings", .automatic = true });
            ui.say("From the next build on");
        }
    }
    if (s.answer(ui)) |a| {
        if (a.tools) |list| {
            if (s.tools) |x| x.deinit();
            s.tools = std.json.parseFromValue([]const ToolInfo, ui.gpa, list, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch null;
        } else if (a.ok) {
            // Another one was chosen.
            s.ask(ui, .{ .do = "tools" });
            ui.say(if (ui.working()) "From the next build on. Reload reads the code with it" else "Now open your project again");
        }
    }
    if (s.tools == null and s.job == null and s.problem.len == 0) s.ask(ui, .{ .do = "tools" });
    if (s.tools) |list| for (list.value, 0..) |*x, i| {
        const t = std.meta.stringToEnum(tishtrya.tools.Tool, x.name) orelse continue;
        const f = Field.init(switch (t) {
            .ghdl => "GHDL",
            .yosys => "Yosys",
            .zig => "Zig",
        }, 20 + i);
        defer f.deinit();
        // One below the other: a path can be long.
        var column = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .horizontal });
        defer column.deinit();
        look.paragraph(@src(), if (x.path.len == 0) "not on PATH" else short(ui, x.path), .{ .font = look.smallMono(), .color = if (x.path.len == 0) look.c.chosen else look.c.ink });
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .margin = .{ .y = 4 } });
        defer row.deinit();
        if (look.button(@src(), "Change folder", .{ .small = true, .tag = std.fmt.allocPrint(ui.arena, "change {s}", .{x.name}) catch "" }))
            files.choose(switch (t) {
                inline else => |y| @field(files.Why, @tagName(y)),
            }, std.fs.path.dirname(x.path) orelse "");
        if (x.chosen) {
            _ = dvui.spacer(@src(), .{ .min_size_content = .width(6) });
            if (look.button(@src(), "Use the one on PATH", .{ .small = true, .tag = std.fmt.allocPrint(ui.arena, "path {s}", .{x.name}) catch "" })) s.setTool(ui, t, "auto");
        }
        // "GHDL 5.0.1 (Ubuntu ...) [Dunoon edition]": the first two words say enough.
        const space = std.mem.indexOfScalarPos(u8, x.version, @min(x.version.len, (std.mem.indexOfScalar(u8, x.version, ' ') orelse 0) + 1), ' ') orelse x.version.len;
        look.text(@src(), x.version[0..space], .{ .font = look.small(), .color = look.c.dim, .pad = .{ .x = 10 } });
    };
    if (files.can_add_icon) {
        const f = Field.init("Among my programs", 7);
        defer f.deinit();
        if (look.button(@src(), "Add Tishtrya with its icon", .{ .small = true, .tag = "add icon" }))
            ui.say(if (files.addToApps(ui.io, ui.arena, h.environ)) "Added. The next window has its icon in the dock" else |_| "Tishtrya could not be added");
    }
    const gpus = ui.gpus orelse gpus: {
        ui.gpus = tishtrya.vulkan.choices(std.heap.smp_allocator) catch &.{};
        break :gpus ui.gpus.?;
    };
    if (gpus.len > 1) {
        const f = Field.init("Graphics card", 5);
        defer f.deinit();
        var at: usize = 0;
        for (gpus, 0..) |x, i| if (std.ascii.eqlIgnoreCase(x, now.gpu)) {
            at = i;
        };
        if (choice(gpus, at, "gpu")) |i| {
            h.later(.{ .do = "settings", .gpu = if (i == 0) "auto" else gpus[i] });
            ui.say("From the next build on");
        }
    }
    {
        const f = Field.init("Editor", 3);
        defer f.deinit();
        if (entry(ui, &s.editor, 3, "editor", "found by itself, or for example code", true, false)) h.later(.{ .do = "settings", .editor = get(&s.editor) });
        _ = dvui.spacer(@src(), .{ .min_size_content = .width(8) });
        if (look.button(@src(), "Keep", .{ .small = true, .tag = "keep editor" })) {
            h.later(.{ .do = "settings", .editor = get(&s.editor) });
            ui.say("The editor is kept");
        }
    }
    {
        const f = Field.init("New versions", 8);
        defer f.deinit();
        if (choice(&.{ "look once a day", "only when I ask" }, if (now.updates) 0 else 1, "updates")) |i| h.later(.{ .do = "settings", .updates = i == 0 });
    }
    {
        const f = Field.init("An agent may", 4);
        defer f.deinit();
        if (choice(&.{ "only look", "press and change" }, if (now.agent_may_press) 1 else 0, "agent may")) |i| h.later(.{ .do = "settings", .agent_may_press = i == 1 });
    }
}

fn keys(ui: *Ui) void {
    _ = ui;
    var flow = dvui.flexbox(@src(), .{ .justify_content = .start }, .{ .expand = .horizontal });
    defer flow.deinit();
    const Menu = @FieldType(window.Item, "menu");
    for (std.enums.values(Menu), 0..) |m, i| {
        if (m == .Agent) continue;
        var column = dvui.box(@src(), .{ .dir = .vertical }, .{ .id_extra = i, .min_size_content = .{ .w = look.em(250), .h = 0 }, .margin = .{ .w = 24, .h = 16 } });
        defer column.deinit();
        look.text(@src(), @tagName(m), .{ .font = look.strong(), .color = look.c.dim, .pad = .{ .h = 4 } });
        for (&window.items, 0..) |*x, k| if (x.menu == m and x.keys.len != 0) key(x.name, x.keys, k);
        if (m == .Run) {
            key("Hold a button", "0 to 9", 1000);
            key("Turn a switch", "Shift+0 to 9", 1001);
        }
    }
}

fn key(name: []const u8, which: []const u8, id: usize) void {
    var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = id, .expand = .horizontal, .padding = .{ .y = 3, .h = 3 } });
    defer row.deinit();
    look.text(@src(), name, .{});
    look.text(@src(), which, .{ .font = look.smallMono(), .color = look.c.dim, .x = 1 });
}

fn update(ui: *Ui, s: *State, open: *bool) void {
    const n = &ui.newer;
    const c = look.c;
    const step = n.step.load(.acquire);
    switch (step) {
        .nothing => return,
        .looking, .installing => {
            var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .tag = "update waits" });
            defer row.deinit();
            dvui.spinner(@src(), .{ .min_size_content = .all(20), .gravity_y = 0.5, .color_text = look.plain(c.chosen) });
            look.text(@src(), if (step == .looking) "Asking GitHub for the newest version" else "Downloading and installing. You can go on with your work", .{ .pad = .{ .x = 10 } });
            return;
        },
        .failed => {
            look.paragraph(@src(), n.problem.text, .{ .color = c.chosen, .tag = "update failed" });
            var row = end();
            defer row.deinit();
            if (look.button(@src(), "Try again", .{ .chosen = true, .tag = "update look" })) n.look(ui.io, ui.host.environ);
        },
        .looked => {
            const f = &n.found;
            const text = tishtrya.update.describe(ui.arena, f) catch "";
            if (f.old.len == 0) return look.paragraph(@src(), text, .{ .tag = "update none" });
            look.text(@src(), std.fmt.allocPrint(ui.arena, "Tishtrya {s} is there. You have {s}.", .{ f.newest, tishtrya.system.version }) catch "", .{ .font = look.strong(), .tag = "update there" });
            look.text(@src(), "It replaces:", .{ .color = c.dim, .pad = .{ .y = 10, .h = 3 } });
            for (f.old, 0..) |p, i| look.paragraph(@src(), short(ui, p.path), .{ .id = i, .font = look.smallMono() });
            var row = end();
            defer row.deinit();
            if (f.page.len != 0) {
                if (look.button(@src(), "What is new", .{ .tag = "update page" })) _ = dvui.openURL(.{ .url = f.page });
                _ = dvui.spacer(@src(), .{ .min_size_content = .width(8) });
            }
            if (look.button(@src(), "Update", .{ .chosen = true, .tag = "update install" })) n.install(ui.io, ui.host.environ);
        },
        .installed => {
            look.paragraph(@src(), n.said, .{ .tag = "update done" });
            look.paragraph(@src(), "This window is still the old one. Open it again to use the new one.", .{ .color = c.dim, .pad = .{ .y = 8 } });
            var row = end();
            defer row.deinit();
            if (look.button(@src(), "Later", .{ .tag = "update later" })) open.* = false;
            _ = dvui.spacer(@src(), .{ .min_size_content = .width(8) });
            if (look.button(@src(), "Open it again", .{ .chosen = true, .tag = "update again" })) {
                ui.again = true;
                ui.leave = true;
            }
        },
    }
    _ = s;
}

fn about() void {
    look.logo(@src(), look.em(110));
    look.paragraph(@src(), "Tishtrya runs your VHDL on a virtual board, as fast as a real one.\n\nIn old Iran, Tishtrya is the star Sirius, who brings the rain. GHDL and Yosys read the VHDL, and your graphics card or processor does the work.", .{ .pad = .{ .y = 14, .h = 8 } });
    look.text(@src(), "Version " ++ tishtrya.system.version, .{ .font = look.strong(), .pad = .{ .h = 8 } });
    look.paragraph(@src(), "The letters are Fira Sans and Fira Mono, under the SIL Open Font License.", .{ .color = look.c.dim });
}
