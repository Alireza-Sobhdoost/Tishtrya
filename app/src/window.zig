// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! The window.  It shows the board that host.zig runs, and everything a person does here
//! becomes a command for it, the same ones that the command line and agents send.  That is
//! why this window also shows what they do.
//!
//!   tishtrya-window [FILE...] [options]
//!
//! This file has the frame around the pages: menus, title, the row of pages at the left,
//! the line at the bottom, and the keyboard.  The pages are in start.zig, parts.zig and
//! dock.zig, the questions in dialogs.zig, colours and shapes in look.zig.
const std = @import("std");
const dvui = @import("dvui");
const Backend = @import("sdl-backend");
const tishtrya = @import("tishtrya");
const look = @import("look.zig");
const start = @import("start.zig");
const parts = @import("parts.zig");
const dock = @import("dock.zig");
const dialogs = @import("dialogs.zig");
const memory = @import("memory.zig");
const files = @import("files.zig");
const trouble = @import("trouble.zig");
const Host = tishtrya.host.Host;
const Player = tishtrya.player.Player;
const View = tishtrya.player.View;
const screen = tishtrya.screen;

const usage =
    \\usage: tishtrya-window [FILE...] [options]
    \\
    \\Show a design on a virtual board.  FILE is VHDL, a folder with VHDL, a project, a pin
    \\file with its VHDL, or a netlist (.json).  Without FILE, choose in the window.
    \\
    \\  --board FILE     the board: its name, a .zon file or a pin file
    \\  --pins FILE      your .qsf, .xdc, .ucf, .lpf or .pcf file, if your names differ
    \\  --top NAME       the entity that is the whole design
    \\  --mode MODE      gpu, compiled, changed or everything; without it the fastest
    \\  --clock NAME     input that is the clock, without a board
    \\
    \\"tishtrya help" shows the commands that work on this window from a terminal.
    \\
;

pub var window: *dvui.Window = undefined;

pub fn refresh() void {
    dvui.refresh(window, @src(), null);
}

pub const panic = std.debug.FullPanic(trouble.panic);

pub fn main(init: std.process.Init) u8 {
    trouble.begin(init.io, init.arena.allocator(), init.environ_map);
    tishtrya.tools.useOwn(init.io, init.arena.allocator(), init.environ_map);
    return show(init) catch |e| {
        trouble.failed(e);
        return 1;
    };
}

fn show(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len == 2 and std.mem.eql(u8, args[1], "--version")) {
        try std.Io.File.stdout().writeStreamingAll(init.io, "Tishtrya " ++ tishtrya.system.version ++ "\n");
        return 0;
    }
    tishtrya.update.tidy(init.io, arena);
    const opening = parse(init.io, arena, args[1..]) catch {
        std.debug.print("{s}", .{usage});
        return 2;
    };

    Host.awake_target = refresh;
    // It lives until the program ends.
    const host = try arena.create(Host);
    host.* = try .init(init.io, std.heap.smp_allocator, arena, init.environ_map, true, refresh);

    files.name();
    var backend = try Backend.initWindow(.{
        .io = init.io,
        .environ_map = init.environ_map,
        .size = .{ .w = 1280, .h = 820 },
        .min_size = .{ .w = 640, .h = 520 },
        .vsync = true,
        .title = "Tishtrya",
        .org = "tishtrya",
        .icon = @embedFile("logo"),
    });
    defer backend.deinit();
    var open = true;
    var win = try dvui.Window.init(@src(), init.gpa, backend.backend(), .{ .open_flag = &open, .theme = look.theme(host.settings.light, host.settings.sizes) });
    defer win.deinit();
    window = &win;
    files.init(init.io, backend.window);

    var ui: Ui = try .init(init.io, init.gpa, host);
    defer ui.deinit();
    try host.start(arena);
    if (opening.paths.len != 0) host.later(opening);

    var interrupted = false;
    while (open and !ui.leave) {
        try win.begin(win.beginWait(interrupted));
        try backend.addAllEvents(&win);
        try ui.frame();
        const end = try ui.finish(&win, &backend);
        // Nothing may come any more that ends the waiting.
        if (ui.leave) break;
        interrupted = try backend.waitEventTimeout(win.waitTime(end));
    }
    host.leaveWindow();
    if (ui.again) again: {
        const argv = [_][]const u8{ ui.newer.program, ui.now.dir };
        _ = std.process.spawn(init.io, .{ .argv = argv[0..if (ui.now.dir.len != 0) 2 else 1], .stdin = .ignore, .pgid = tishtrya.system.own_group }) catch break :again;
    }
    // Other threads still wait for commands, or build machine code.  An unfinished build
    // leaves nothing in the cache.
    std.process.exit(0);
}

pub const Opening = struct {
    do: []const u8 = "open",
    paths: []const []const u8 = &.{},
    board: ?[]const u8 = null,
    pins: ?[]const u8 = null,
    top: ?[]const u8 = null,
    mode: ?[]const u8 = null,
    clock: ?[]const u8 = null,
};

pub fn parse(io: std.Io, arena: std.mem.Allocator, args: []const [:0]const u8) !Opening {
    var o: Opening = .{};
    var paths: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    next: while (i < args.len) : (i += 1) {
        const a = args[i];
        if (!std.mem.startsWith(u8, a, "--")) {
            try paths.append(arena, try tishtrya.project.absolute(io, arena, a));
            continue;
        }
        inline for (@typeInfo(Opening).@"struct".fields) |f| if (f.type == ?[]const u8 and std.mem.eql(u8, a[2..], f.name)) {
            i += 1;
            if (i == args.len) return error.Usage;
            const is_file = comptime std.mem.eql(u8, f.name, "board") or std.mem.eql(u8, f.name, "pins");
            @field(o, f.name) = if (is_file and tishtrya.project.exists(io, args[i])) try tishtrya.project.absolute(io, arena, args[i]) else args[i];
            continue :next;
        };
        return error.Usage;
    }
    o.paths = paths.items;
    return o;
}

/// Everything a menu or a shortcut can do.
pub const Do = enum { new, open, open_files, top, pins, boards, save_picture, save_recording, close, quit, editor, build, copy_picture, find, settings, pause, next, before, after, remember, back, reset, board, waves, memory, advice, terminal, theme, larger, smaller, agent, connect, keys, update, about };

pub const Item = struct {
    menu: enum { File, Edit, Run, View, Agent, Help },
    name: []const u8,
    do: Do,
    keys: []const u8 = "",
    key: dvui.enums.Key = .unknown,
    ctrl: bool = false,
    shift: bool = false,
    /// Only while a project is open.
    open: bool = true,
    /// A line above it: something else begins here.
    begins: bool = false,
};
pub const items = [_]Item{
    .{ .menu = .File, .name = "New project", .do = .new, .keys = "Ctrl+N", .key = .n, .ctrl = true, .open = false },
    .{ .menu = .File, .name = "Open a folder", .do = .open, .keys = "Ctrl+O", .key = .o, .ctrl = true, .open = false },
    .{ .menu = .File, .name = "Open VHDL files", .do = .open_files, .open = false },
    .{ .menu = .File, .name = "Top entity and board", .do = .top, .begins = true },
    .{ .menu = .File, .name = "Choose a pin file", .do = .pins, .keys = "Ctrl+Shift+O", .key = .o, .ctrl = true, .shift = true, .open = false },
    .{ .menu = .File, .name = "Boards", .do = .boards, .open = false },
    .{ .menu = .File, .name = "Save picture", .do = .save_picture, .keys = "Ctrl+S", .key = .s, .ctrl = true, .begins = true },
    .{ .menu = .File, .name = "Save recording", .do = .save_recording, .keys = "Ctrl+Shift+S", .key = .s, .ctrl = true, .shift = true },
    .{ .menu = .File, .name = "Close project", .do = .close, .keys = "Ctrl+W", .key = .w, .ctrl = true, .begins = true },
    .{ .menu = .File, .name = "Quit", .do = .quit, .keys = "Ctrl+Q", .key = .q, .ctrl = true, .open = false },
    .{ .menu = .Edit, .name = "Open code in my editor", .do = .editor, .keys = "Ctrl+E", .key = .e, .ctrl = true },
    .{ .menu = .Edit, .name = "Reload the code", .do = .build, .keys = "Ctrl+R", .key = .r, .ctrl = true },
    .{ .menu = .Edit, .name = "Find a signal", .do = .find, .keys = "Ctrl+F", .key = .f, .ctrl = true, .begins = true },
    .{ .menu = .Edit, .name = "Copy picture", .do = .copy_picture, .keys = "Ctrl+Shift+C", .key = .c, .ctrl = true, .shift = true },
    .{ .menu = .Edit, .name = "Settings", .do = .settings, .keys = "Ctrl+,", .key = .comma, .ctrl = true, .open = false, .begins = true },
    .{ .menu = .Run, .name = "Pause", .do = .pause, .keys = "Space", .key = .space },
    .{ .menu = .Run, .name = "Next picture", .do = .next, .keys = "N", .key = .n },
    .{ .menu = .Run, .name = "Clock before", .do = .before, .keys = "←", .key = .left },
    .{ .menu = .Run, .name = "Next clock", .do = .after, .keys = "→", .key = .right },
    .{ .menu = .Run, .name = "Remember this moment", .do = .remember, .keys = "F5", .key = .f5, .begins = true },
    .{ .menu = .Run, .name = "Go back to it", .do = .back, .keys = "F9", .key = .f9 },
    .{ .menu = .Run, .name = "Reset the board", .do = .reset, .keys = "R", .key = .r, .begins = true },
    .{ .menu = .View, .name = "Board", .do = .board, .keys = "Ctrl+1", .key = .one, .ctrl = true },
    .{ .menu = .View, .name = "Waves", .do = .waves, .keys = "Ctrl+2", .key = .two, .ctrl = true },
    .{ .menu = .View, .name = "Memory", .do = .memory, .keys = "Ctrl+5", .key = .five, .ctrl = true },
    .{ .menu = .View, .name = "Advice", .do = .advice, .keys = "Ctrl+3", .key = .three, .ctrl = true },
    .{ .menu = .View, .name = "Terminal", .do = .terminal, .keys = "Ctrl+4", .key = .four, .ctrl = true },
    .{ .menu = .View, .name = "Light theme", .do = .theme, .keys = "Ctrl+Shift+L", .key = .l, .ctrl = true, .shift = true, .open = false, .begins = true },
    .{ .menu = .View, .name = "Larger", .do = .larger, .keys = "Ctrl++", .key = .equal, .ctrl = true, .open = false, .begins = true },
    .{ .menu = .View, .name = "Smaller", .do = .smaller, .keys = "Ctrl+-", .key = .minus, .ctrl = true, .open = false },
    .{ .menu = .Agent, .name = "Let it press buttons", .do = .agent, .open = false },
    .{ .menu = .Agent, .name = "Copy the command to connect one", .do = .connect, .open = false },
    .{ .menu = .Help, .name = "Keyboard shortcuts", .do = .keys, .keys = "F1", .key = .f1, .open = false },
    .{ .menu = .Help, .name = "Look for a newer version", .do = .update, .open = false },
    .{ .menu = .Help, .name = "About Tishtrya", .do = .about, .open = false, .begins = true },
};

/// The command that gives an agent this board.
pub const connect_command = "claude mcp add tishtrya -- tishtrya mcp";

pub const Ui = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    host: *Host,
    /// Lives for one frame.
    arena: std.mem.Allocator = undefined,
    leave: bool = false,
    /// Then the window opens again, for a new version.
    again: bool = false,
    newer: @import("newer.zig").Newer = .{},
    daily: @import("newer.zig").Daily = .{},

    // Copied from the player, so that it never waits for drawing.
    player: ?*Player = null,
    view: View = .{},
    /// `view.watched` lives here, longer than one frame.
    watched_arena: std.heap.ArenaAllocator,
    pixels: []dvui.Color.PMA = &.{},
    texture: ?dvui.Texture = null,
    texture_version: u64 = 0,
    ready: bool = false,
    trace: ?tishtrya.player.Trace = null,
    trace_version: u64 = 0,
    /// The clocks of the trace that are on the window.
    waves: @import("dock.zig").Place = .{},
    /// Which controls the mouse or the keyboard holds now.
    held: []bool = &.{},
    keys: []bool = &.{},
    message_number: u64 = 0,
    /// The changes that were read and closed.
    changes_read: u64 = 0,

    // Copied from the host.
    now: Now = .{},
    now_arena: std.heap.ArenaAllocator,
    version: u64 = std.math.maxInt(u64),

    // What only the window knows.
    /// To say when the design runs.
    news: []const u8 = "",
    note: []const u8 = "",
    note_new: bool = false,
    /// This error was read and closed.
    dismissed: u64 = 0,
    /// A text field has the keyboard.
    typing: bool = false,
    /// The signals beside the waves.
    browser: @import("signals.zig").Browser,
    /// The colours to choose from are shown for this one, a number in the trace.
    colouring: ?usize = null,
    /// Going to another clock.
    moving: ?*tishtrya.host.Job = null,
    /// The clock under the mouse, while it is held.
    dragged: ?u64 = null,
    memory_browser: memory.Browser = .{},
    line: [400]u8 = @splat(0),
    line_problem: []const u8 = "",
    said: usize = 0,
    dialog: dialogs.State = .{},
    /// Looking for the entities of a folder.
    survey: ?*tishtrya.host.Job = null,
    /// It is already open, so the person wants to choose in any case.
    survey_asks: bool = false,
    /// The warning that the person has read, see stuck().
    stuck_read: u64 = 0,
    survey_paths: []const []const u8 = &.{},
    /// The door that is large, and all three for the arrow keys.
    door: ?usize = null,
    doors: [3]?dvui.Id = @splat(null),
    lists: start.Lists,
    /// The GPUs to choose from, once somebody opens the settings
    gpus: ?[]const []const u8 = null,

    pub const Now = struct {
        phase: @FieldType(Host, "phase") = .empty,
        message: []const u8 = "",
        name: []const u8 = "",
        dir: []const u8 = "",
        /// Where the person has its VHDL
        folder: []const u8 = "",
        top: []const u8 = "",
        files: []const []const u8 = &.{},
        mode: []const u8 = "",
        gpu: []const u8 = "",
        old: bool = false,
        changes: ?[]const tishtrya.project.Change = null,
        changes_number: u64 = 0,
        agents: u32 = 0,
        settings: tishtrya.project.Settings = .{},
        page: tishtrya.host.Page = .board,
        chosen: tishtrya.host.Chosen = .buttons,
        /// About its board
        note: []const u8 = "",
        log: []const tishtrya.host.Entry = &.{},
    };

    pub fn init(io: std.Io, gpa: std.mem.Allocator, host: *Host) !Ui {
        return .{ .io = io, .gpa = gpa, .host = host, .now_arena = .init(gpa), .lists = .{ .arena = .init(gpa) }, .browser = .init(gpa), .watched_arena = .init(gpa) };
    }

    pub fn deinit(ui: *Ui) void {
        ui.forget();
        ui.now_arena.deinit();
        ui.lists.arena.deinit();
        ui.dialog.close(ui);
        ui.browser.deinit();
        ui.watched_arena.deinit();
        if (ui.survey) |j| if (j.done.load(.acquire)) ui.host.finish(j);
        dialogs.freeAll(ui.gpa, ui.survey_paths);
    }

    fn forget(ui: *Ui) void {
        const gpa = ui.gpa;
        gpa.free(ui.view.picture);
        gpa.free(ui.view.leds);
        gpa.free(ui.view.digits);
        gpa.free(ui.view.controls);
        gpa.free(ui.view.inputs);
        gpa.free(ui.view.outputs);
        gpa.free(ui.pixels);
        gpa.free(ui.held);
        gpa.free(ui.keys);
        if (ui.trace) |*t| t.arena.deinit();
        ui.trace = null;
        ui.trace_version = 0;
        ui.view = .{};
        ui.pixels = &.{};
        ui.held = &.{};
        ui.keys = &.{};
        ui.ready = false;
        ui.message_number = 0;
        ui.texture_version = 0;
        ui.dragged = null;
        ui.colouring = null;
        ui.waves = .{};
        ui.memory_browser = .{};
        ui.browser.forget();
    }

    /// Copies what the host and the player have now.
    fn copy(ui: *Ui) !void {
        const h = ui.host;
        h.take();
        const p = blk: {
            h.lock.lockUncancelable(h.io);
            defer h.lock.unlock(h.io);
            if (h.ends) ui.leave = true;
            if (ui.version != h.version) {
                ui.version = h.version;
                const dir = ui.arena.dupe(u8, ui.now.dir) catch "";
                const number = ui.now.changes_number;
                _ = ui.now_arena.reset(.retain_capacity);
                const a = ui.now_arena.allocator();
                ui.now = .{ .phase = h.phase, .message = try a.dupe(u8, h.message), .old = h.old, .agents = h.agents, .settings = h.settings, .page = h.page, .chosen = h.chosen };
                ui.now.settings.editor = try a.dupe(u8, h.settings.editor);
                if (h.project) |*x| {
                    ui.now.note = try a.dupe(u8, x.note);
                    ui.now.name = try a.dupe(u8, x.file.name);
                    ui.now.dir = try a.dupe(u8, x.dir);
                    ui.now.top = try a.dupe(u8, x.file.top);
                    ui.now.folder = try a.dupe(u8, try x.folder(a));
                    const list = try a.alloc([]const u8, x.file.files.len);
                    for (list, x.file.files) |*to, from| to.* = try x.path(a, from);
                    ui.now.files = list;
                }
                ui.now.settings.gpu = try a.dupe(u8, h.settings.gpu);
                if (h.holder) |x| {
                    ui.now.mode = @tagName(x.options.mode);
                    ui.now.gpu = try a.dupe(u8, x.player.gpu_name);
                }
                ui.now.changes_number = h.changes_number;
                if (h.changes) |from| {
                    const list = try a.dupe(tishtrya.project.Change, from);
                    for (list) |*x| x.file = try a.dupe(u8, x.file);
                    ui.now.changes = list;
                    if (number != h.changes_number and !h.old) {
                        // Whoever just reloaded knows what they changed.
                        const again = std.mem.eql(u8, dir, ui.now.dir);
                        if (again or list.len == 0) ui.changes_read = h.changes_number;
                        ui.news = if (list.len == 0) "The code is the same as last time" else if (again) "Reloaded with your changes" else "";
                    }
                }
                const log = try a.alloc(tishtrya.host.Entry, h.log.items.len);
                for (log, h.log.items) |*to, e| to.* = .{ .who = e.who, .text = try a.dupe(u8, e.text), .answer = try a.dupe(u8, e.answer) };
                ui.now.log = log;
                ui.lists.old = true;
            }
            break :blk h.player;
        };
        if (p != ui.player) {
            ui.forget();
            ui.player = p;
            if (p != null) ui.say(if (ui.now.note.len != 0) ui.now.note else ui.news);
            ui.news = "";
        }
        try ui.copyView(p orelse return);
    }

    fn copyView(ui: *Ui, p: *Player) !void {
        const gpa = ui.gpa;
        p.lock.lockUncancelable(p.io);
        defer p.lock.unlock(p.io);
        const v = &p.view;
        if (v.phase == .ready and !ui.ready) {
            ui.view.picture = try gpa.alloc(u8, v.picture.len);
            ui.view.leds = try gpa.alloc(bool, v.leds.len);
            ui.view.digits = try gpa.alloc(u8, v.digits.len);
            ui.view.controls = try gpa.alloc(bool, v.controls.len);
            ui.view.inputs = try gpa.alloc(u64, v.inputs.len);
            ui.view.outputs = try gpa.alloc(u64, v.outputs.len);
            ui.pixels = try gpa.alloc(dvui.Color.PMA, v.picture.len / 3);
            ui.held = try gpa.alloc(bool, v.controls.len);
            ui.keys = try gpa.alloc(bool, v.controls.len);
            @memset(ui.held, false);
            @memset(ui.keys, false);
            ui.view.picture_version = std.math.maxInt(u64);
            ui.ready = true;
        }
        var to = v.*;
        to.message = try ui.arena.dupe(u8, v.message);
        to.trace = null;
        to.memories = &.{};
        to.memory = null;
        if (ui.now.page == .memory) try memory.copy(ui.arena, v, &to);
        ui.view.watched = &.{};
        _ = ui.watched_arena.reset(.retain_capacity);
        const watched = try ui.watched_arena.allocator().dupe(tishtrya.player.Watched, v.watched);
        for (watched) |*x| x.name = try ui.watched_arena.allocator().dupe(u8, x.name);
        to.watched = watched;
        inline for (.{ "picture", "leds", "digits", "controls", "inputs", "outputs" }) |name| @field(to, name) = @field(ui.view, name);
        if (ui.ready) {
            if (v.picture_version != ui.view.picture_version) @memcpy(to.picture, v.picture);
            inline for (.{ "leds", "digits", "controls", "inputs", "outputs" }) |name| @memcpy(@field(to, name), @field(v, name));
        }
        ui.view = to;
        if (v.trace_version != ui.trace_version) {
            ui.trace_version = v.trace_version;
            if (ui.trace) |*t| t.arena.deinit();
            ui.trace = null;
            ui.colouring = null;
            if (v.trace) |from| {
                var t: tishtrya.player.Trace = .{ .arena = .init(gpa), .from = from.from };
                errdefer t.arena.deinit();
                const a = t.arena.allocator();
                const names = try a.alloc([]const u8, from.names.len);
                for (names, from.names) |*x, y| x.* = try a.dupe(u8, y);
                const signals = try a.dupe(tishtrya.history.Signal, from.signals);
                for (signals) |*s| {
                    s.starts = try a.dupe(u32, s.starts);
                    s.values = try a.dupe(u64, s.values);
                    s.known = try a.dupe(bool, s.known);
                }
                t.names = names;
                t.colours = try a.dupe(tishtrya.player.Colour, from.colours);
                t.signals = signals;
                ui.trace = t;
            }
        }
    }

    /// A board is on the window.
    pub fn working(ui: *const Ui) bool {
        return ui.player != null and ui.ready;
    }

    pub fn frame(ui: *Ui) !void {
        ui.arena = dvui.currentWindow().arena();
        try ui.copy();
        dvui.themeSet(look.theme(ui.now.settings.light, ui.now.settings.sizes));
        ui.typing = false;
        // Whoever just clicked a button of the board wants to pause with the space bar, not
        // to press it again.  In a dialog, it presses what is focused, as everywhere.
        dvui.currentWindow().keybinds.put(dvui.currentWindow().gpa, "activate", .{ .key = .enter, .also = if (ui.dialog.kind != .none) "activate_1" else null }) catch {};
        ui.takeFiles();
        // Before any text field can take them.
        ui.keyboard(true);
        const c = look.c;
        var page = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .both, .background = true, .color_fill = look.plain(c.ground) });
        defer page.deinit();
        ui.menus();
        look.line(@src(), 0);
        if (!ui.working()) {
            start.show(ui);
        } else {
            var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .both });
            defer row.deinit();
            ui.rail();
            _ = dvui.separator(@src(), .{ .expand = .vertical, .color_fill = look.plain(c.line), .min_size_content = .width(1) });
            var rest = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .both });
            defer rest.deinit();
            ui.header();
            look.line(@src(), 1);
            ui.changed();
            ui.stuck();
            {
                var work = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .both, .min_size_content = .height(120) });
                defer work.deinit();
                try parts.show(ui, work.data().contentRect().justSize());
            }
            ui.trouble();
            if (ui.now.page != .board) {
                look.line(@src(), 2);
                try dock.show(ui, rest.data().contentRect().h);
            }
            look.line(@src(), 3);
            ui.status();
        }
        dialogs.show(ui);
        ui.keyboard(false);
    }

    // The frame

    /// The names stand above the page, the logo above the rail.
    fn menus(ui: *Ui) void {
        const c = look.c;
        var bar = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .background = true, .color_fill = look.plain(c.panel) });
        defer bar.deinit();
        {
            var corner = dvui.box(@src(), .{}, .{ .min_size_content = .width(look.em(76)), .gravity_y = 0.5 });
            defer corner.deinit();
            look.logo(@src(), look.em(30));
        }
        _ = dvui.separator(@src(), .{ .expand = .vertical, .color_fill = look.plain(c.line), .min_size_content = .width(1) });
        ui.newerNote(bar.data().contentRect().w);
        var m = dvui.menu(@src(), .horizontal, .{ .gravity_y = 0.5 });
        defer m.deinit();
        const Menu = @FieldType(Item, "menu");
        for (std.enums.values(Menu), 0..) |which, i| {
            if (!ui.working() and which == .Run) continue;
            var r = menuName(@tagName(which), i) orelse continue;
            // Below the line of the bar.
            r.h += 1;
            var fw = dvui.floatingMenu(@src(), .{ .from = r }, .{ .id_extra = i, .color_fill = look.plain(c.panel), .color_border = look.plain(c.line), .corners = .all(0), .padding = .all(5) });
            defer fw.deinit();
            var first = true;
            for (&items, 0..) |*x, k| {
                if (x.menu != which or (x.open and !ui.working())) continue;
                if (x.begins and !first) _ = dvui.separator(@src(), .{ .id_extra = k, .expand = .horizontal, .color_fill = look.plain(c.line), .min_size_content = .height(1), .margin = .{ .x = 8, .y = 5, .w = 8, .h = 5 } });
                first = false;
                if (menuRow(ui.nameOf(x), x, k)) {
                    fw.close();
                    ui.act(x.do);
                }
            }
        }
    }

    /// Where its menu begins, if it is open.
    fn menuName(name: []const u8, id: usize) ?dvui.Rect.Natural {
        const c = look.c;
        const flat = look.plain(c.panel);
        var mi = dvui.menuItem(@src(), .{ .submenu = true }, .{ .id_extra = id, .tag = name, .background = false, .corners = .all(0), .color_fill = flat, .color_fill_hover = flat, .padding = .{ .x = look.em(12), .y = look.em(10), .w = look.em(12), .h = look.em(10) } });
        defer mi.deinit();
        const open = mi.activeRect();
        if (open != null) {
            // The flutes of the doorway in the rail, as a line.
            const rs = mi.data().backgroundRectScale();
            const w = rs.r.w / rs.s;
            const h = rs.r.h / rs.s;
            rs.rectToPhysical(.{ .y = h - 6, .w = w, .h = 6 }).fill(.{}, .{ .color = look.plain(c.chosen) });
            var x: f32 = 4;
            while (x < w - 2) : (x += 6) look.stroke(rs, &.{ .{ x, h - 4.5 }, .{ x, h - 1.5 } }, 1.2, c.on_chosen.opacity(0.45));
        }
        const focused = mi.show_active or mi.highlight;
        look.text(@src(), name, .{ .font = look.strong(), .color = if (open != null) c.chosen else if (focused) c.ink else c.dim, .y = 0.5 });
        return open;
    }

    fn menuRow(name: []const u8, x: *const Item, id: usize) bool {
        const c = look.c;
        var mi = dvui.menuItem(@src(), .{}, .{ .id_extra = id, .expand = .horizontal, .tag = x.name, .corners = .all(5), .color_fill = look.plain(c.panel), .color_fill_hover = look.plain(c.chosen), .color_text_hover = look.plain(c.on_chosen), .padding = .{ .x = 12, .y = 6, .w = 12, .h = 6 } });
        defer mi.deinit();
        // The colour of the row fades, and its words with it.
        const style = mi.style();
        const on = mi.show_active or mi.highlight;
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        defer row.deinit();
        dvui.labelNoFmt(@src(), name, .{}, .{ .padding = .{ .w = 40 }, .font = look.body(), .gravity_y = 0.5, .color_text = style.color_text orelse look.plain(c.ink) });
        dvui.labelNoFmt(@src(), x.keys, .{}, .{ .padding = .{}, .font = look.smallMono(), .gravity_x = 1, .gravity_y = 0.5, .color_text = look.plain(if (on) c.on_chosen else c.dim) });
        return mi.activeRect() != null;
    }

    /// At the right of the bar, if the look of today found something.
    fn newerNote(ui: *Ui, width: f32) void {
        if (!ui.now.settings.updates) return;
        ui.daily.begin(ui.io, ui.host.environ);
        if (!ui.daily.ready.load(.acquire) or ui.newer.step.load(.acquire) == .installed) return;
        var right = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_x = 1, .gravity_y = 0.5, .padding = .{ .w = 16 }, .tag = "update note" });
        defer right.deinit();
        if (width > look.em(640)) look.text(@src(), std.fmt.allocPrint(ui.arena, "Tishtrya {s} is there", .{ui.daily.version}) catch "", .{ .font = look.small(), .color = look.c.dim, .pad = .{ .w = 10 } });
        if (look.button(@src(), "Update", .{ .small = true, .tag = "update note open" })) ui.act(.update);
    }

    fn nameOf(ui: *const Ui, x: *const Item) []const u8 {
        return switch (x.do) {
            .pause => if (ui.view.paused) "Go on" else "Pause",
            .theme => if (ui.now.settings.light) "Dark theme" else "Light theme",
            .agent => if (ui.now.settings.agent_may_press) "Do not let it press buttons" else x.name,
            else => x.name,
        };
    }

    fn rail(ui: *Ui) void {
        const c = look.c;
        const w = look.em(76);
        var column = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .vertical, .background = true, .color_fill = look.plain(c.panel), .min_size_content = .{ .w = w, .h = 0 }, .max_size_content = .width(w), .padding = .{ .y = 10 } });
        defer column.deinit();
        const pages = [_]struct { tishtrya.host.Page, look.Icon, []const u8 }{ .{ .board, .board, "Board" }, .{ .waves, .waves, "Waves" }, .{ .memory, .memory, "Memory" }, .{ .advice, .advice, "Advice" }, .{ .terminal, .terminal, "Terminal" } };
        for (pages, 0..) |x, i| {
            const on = ui.now.page == x[0];
            var b: dvui.ButtonWidget = undefined;
            const tag = std.fmt.allocPrint(ui.arena, "page {s}", .{@tagName(x[0])}) catch "";
            b.init(@src(), .{}, .{ .id_extra = i, .tag = tag, .background = false, .margin = .{ .y = 6 }, .padding = .{}, .gravity_x = 0.5, .min_size_content = .{ .w = look.em(64), .h = look.em(68) } });
            defer b.deinit();
            b.processEvents();
            var rs = b.data().contentRectScale();
            rs.s *= look.em(1);
            if (on) look.door(rs, 64, 68, false, c.chosen, c.on_chosen);
            const ink = if (on) c.on_chosen else if (b.hovered()) c.ink else c.dim;
            var place = rs;
            place.r = rs.rectToPhysical(.{ .x = 21, .y = 23, .w = 22, .h = 22 });
            place.s = rs.s * 22 / 24;
            look.icon(place, x[1], ink);
            var under = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .horizontal });
            defer under.deinit();
            _ = dvui.spacer(@src(), .{ .min_size_content = .height(look.em(47)) });
            look.text(@src(), x[2], .{ .font = look.smallStrong(), .color = ink, .x = 0.5, .wide = true });
            // The doorway already shows which one was clicked last.
            if (!on) b.drawFocus();
            if (b.clicked()) ui.host.later(.{ .do = "show", .page = @tagName(x[0]) });
        }
    }

    fn header(ui: *Ui) void {
        const v = &ui.view;
        const p = ui.player.?;
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .background = true, .color_fill = look.plain(look.c.panel), .padding = .{ .x = 16, .y = 9, .w = 16, .h = 9 } });
        defer row.deinit();
        {
            var names = dvui.box(@src(), .{ .dir = .vertical }, .{ .gravity_y = 0.5 });
            defer names.deinit();
            look.text(@src(), ui.now.name, .{ .font = look.title(), .tag = "project" });
            const under = if (p.board) |b| std.fmt.allocPrint(ui.arena, "{s}, {d} MHz", .{ b.name, @as(f64, @floatFromInt(b.hz)) / 1e6 }) catch "" else "no board yet";
            if (look.link(@src(), under, .{ .font = look.small(), .color = look.c.dim, .tag = "board" })) ui.act(.boards);
        }
        var right = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_x = 1, .gravity_y = 0.5 });
        defer right.deinit();
        const gap: dvui.Options = .{ .min_size_content = .width(8) };
        if (ui.now.phase == .working) {
            dvui.spinner(@src(), .{ .min_size_content = .all(20), .gravity_y = 0.5, .color_text = look.plain(look.c.chosen) });
            look.text(@src(), "Building", .{ .pad = .{ .x = 6, .w = 14 }, .color = look.c.dim });
        } else {
            if (look.button(@src(), "Reload", .{ .tag = "build", .key = if (row.data().contentRect().w < 860) "" else "Ctrl+R" })) ui.act(.build);
            _ = dvui.spacer(@src(), gap.override(.{ .id_extra = 9 }));
        }
        const wide = dvui.Font.textSize(look.strong(), "Go on ").w;
        if (look.button(@src(), if (v.paused) "Go on" else "Pause", .{ .chosen = true, .tag = "pause", .least = wide })) ui.act(.pause);
        const narrow = row.data().contentRect().w < 760;
        if (v.picture.len != 0) {
            _ = dvui.spacer(@src(), gap);
            if (look.button(@src(), "Next picture", .{ .key = if (narrow) "" else "N", .tag = "next" })) ui.act(.next);
        }
        _ = dvui.spacer(@src(), gap);
        if (look.button(@src(), "Remember", .{ .key = if (narrow) "" else "F5", .tag = "save" })) ui.act(.remember);
        _ = dvui.spacer(@src(), gap);
        if (look.button(@src(), "Go back", .{ .key = if (narrow) "" else "F9", .off = !v.saved, .tag = "load" })) ui.act(.back);
    }

    /// Without this, a counter that never counts looks like a fault of the board.
    fn stuck(ui: *Ui) void {
        if (ui.now.phase != .open) return;
        const x = for (ui.player.?.advice) |*x| {
            if (x.stuck) break x;
        } else return;
        const this = std.hash.Wyhash.hash(x.line, ui.now.folder);
        if (ui.stuck_read == this) return;
        const c = look.c;
        var box = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .horizontal, .background = true, .color_fill = look.plain(c.panel), .padding = .{ .x = 16, .y = 10, .w = 16, .h = 10 }, .tag = "stuck" });
        defer box.deinit();
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        defer row.deinit();
        var right = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_x = 1, .gravity_y = 0.5 });
        if (look.button(@src(), "Why", .{ .small = true, .chosen = true, .tag = "stuck why" })) {
            ui.stuck_read = this;
            ui.act(.advice);
        }
        _ = dvui.spacer(@src(), .{ .min_size_content = .width(8) });
        if (look.button(@src(), "OK", .{ .small = true, .tag = "stuck close" })) ui.stuck_read = this;
        right.deinit();
        var words = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .horizontal });
        defer words.deinit();
        look.text(@src(), "A part of this design never runs", .{ .font = look.strong(), .pad = .{ .h = 3 } });
        look.text(@src(), std.fmt.allocPrint(ui.arena, "{s}, line {d}: the edge of {s} is inside the edge of another signal.", .{ x.file, x.line, if (x.signals.len != 0) x.signals[0] else "a signal" }) catch "", .{ .color = c.dim });
    }

    /// Which files are not as they were: since this project was open last, or since the
    /// design that runs was built.
    fn changed(ui: *Ui) void {
        const list = ui.now.changes orelse return;
        if (ui.now.phase != .open or list.len == 0 or ui.changes_read == ui.now.changes_number) return;
        const c = look.c;
        const mine = for (list) |*x| {
            if (x.design) break true;
        } else false;
        var box = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .horizontal, .background = true, .color_fill = look.plain(c.panel), .padding = .{ .x = 16, .y = 0, .w = 16, .h = 10 }, .tag = "changes" });
        defer box.deinit();
        look.cornice(@src());
        {
            var top = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .margin = .{ .y = 8 } });
            defer top.deinit();
            look.text(@src(), if (ui.now.old) "You changed the code. The board still runs the one from before." else if (mine) "Your design changed since last time. The board runs the new code." else "Your design is the same as last time. Only other files changed.", .{ .font = look.strong() });
            var right = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_x = 1 });
            defer right.deinit();
            if (ui.now.old) {
                if (look.button(@src(), "Reload", .{ .small = true, .chosen = true, .tag = "changes reload" })) ui.act(.build);
                _ = dvui.spacer(@src(), .{ .min_size_content = .width(8) });
            }
            if (look.button(@src(), if (ui.now.old) "Later" else "OK", .{ .small = true, .tag = "changes close" })) ui.changes_read = ui.now.changes_number;
        }
        var scroll = dvui.scrollArea(@src(), .{}, .{ .expand = .horizontal, .background = false, .max_size_content = .height(look.em(110)) });
        defer scroll.deinit();
        var columns = dvui.box(@src(), .{ .dir = .horizontal, .equal_space = true }, .{ .expand = .horizontal });
        defer columns.deinit();
        for ([_]bool{ true, false }) |design| {
            for (list) |*x| {
                if (x.design == design) break;
            } else continue;
            var column = dvui.box(@src(), .{ .dir = .vertical }, .{ .id_extra = @intFromBool(design), .expand = .horizontal });
            defer column.deinit();
            var any = false;
            for (list, 0..) |*x, i| {
                if (x.design != design) continue;
                if (!any) look.text(@src(), if (design) "In the design" else "Not used by the design", .{ .font = look.small(), .color = c.dim, .pad = .{ .y = 8, .h = 3 } });
                any = true;
                var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .id_extra = i, .padding = .{ .y = 2, .h = 2 } });
                defer row.deinit();
                look.text(@src(), if (std.mem.startsWith(u8, x.file, ui.now.folder)) std.mem.trimStart(u8, x.file[ui.now.folder.len..], "/") else x.file, .{ .font = look.mono(), .color = if (design) c.ink else c.dim });
                look.text(@src(), @tagName(x.what), .{ .font = look.small(), .color = if (design) c.signal else c.dim, .pad = .{ .x = 10 } });
            }
        }
    }

    /// GHDL, Yosys or Zig is missing or too old, so the settings can help.
    pub fn needsTool(ui: *const Ui) bool {
        return std.mem.indexOf(u8, ui.now.message, "folder in the settings") != null;
    }

    /// Something did not work, but the old design still runs.
    fn trouble(ui: *Ui) void {
        if (ui.now.phase != .open or ui.now.message.len == 0) return;
        const hash = std.hash.Wyhash.hash(1, ui.now.message);
        if (hash == ui.dismissed) return;
        look.line(@src(), 0);
        var box = dvui.box(@src(), .{ .dir = .vertical }, .{ .expand = .horizontal, .background = true, .color_fill = look.plain(look.c.panel), .padding = .{ .x = 16, .y = 10, .w = 16, .h = 10 }, .tag = "trouble" });
        defer box.deinit();
        {
            var top = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
            defer top.deinit();
            look.text(@src(), "That did not work. The design from before still runs.", .{ .font = look.strong(), .color = look.c.chosen });
            var right = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_x = 1 });
            defer right.deinit();
            if (ui.needsTool()) {
                if (look.button(@src(), "Settings", .{ .small = true, .chosen = true, .tag = "trouble settings" })) ui.dialog.open(ui, .settings);
            } else if (look.button(@src(), "Open in my editor", .{ .small = true, .tag = "trouble editor" })) ui.edit(ui.now.message);
            _ = dvui.spacer(@src(), .{ .min_size_content = .width(8) });
            if (look.button(@src(), "Close", .{ .small = true, .tag = "trouble close" })) ui.dismissed = hash;
        }
        var scroll = dvui.scrollArea(@src(), .{}, .{ .expand = .horizontal, .background = false, .max_size_content = .height(look.em(130)) });
        defer scroll.deinit();
        look.paragraph(@src(), ui.now.message, .{ .font = look.smallMono() });
    }

    fn status(ui: *Ui) void {
        const v = &ui.view;
        const c = look.c;
        const hz: u64 = if (ui.player.?.board) |b| b.hz else 0;
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal, .background = true, .color_fill = look.plain(c.panel), .padding = .{ .x = 16, .y = 5, .w = 16, .h = 5 }, .min_size_content = .height(look.em(28)) });
        defer row.deinit();
        look.text(@src(), speedText(ui.arena, v, hz), .{ .font = look.smallStrong(), .color = if (v.paused) c.chosen else c.signal, .tag = "speed" });
        const time = if (hz != 0) std.fmt.allocPrint(ui.arena, "{d}.{d:0>3} s", .{ v.clock / hz, v.clock % hz * 1000 / hz }) else std.fmt.allocPrint(ui.arena, "clock {d}", .{v.clock});
        look.text(@src(), time catch "", .{ .font = look.mono(), .color = c.dim, .pad = .{ .x = 22 } });

        if (v.message_number != ui.message_number) {
            ui.message_number = v.message_number;
            ui.say(v.message);
        }
        var right = dvui.box(@src(), .{ .dir = .horizontal }, .{ .gravity_x = 1, .gravity_y = 0.5 });
        const id = right.data().id;
        if (ui.note_new) dvui.timer(id, 6_000_000);
        ui.note_new = false;
        if (dvui.timerGet(id) != null) look.text(@src(), ui.note, .{ .font = look.small(), .pad = .{ .w = 18 }, .tag = "note" });
        if (ui.now.agents != 0) {
            look.text(@src(), if (ui.now.agents == 1) "Agent connected over MCP" else "Agents connected over MCP", .{ .font = look.small(), .pad = .{ .w = 18 } });
            if (look.button(@src(), if (ui.now.settings.agent_may_press) "It can press: only let it look" else "It can only look: let it press", .{ .small = true, .tag = "agent" })) ui.act(.agent);
            _ = dvui.spacer(@src(), .{ .min_size_content = .width(18) });
        }
        if (look.button(@src(), if (ui.now.settings.light) "Dark theme" else "Light theme", .{ .small = true, .tag = "theme" })) ui.act(.theme);
        right.deinit();
    }

    /// Shows it for a moment in the last line.
    pub fn say(ui: *Ui, what: []const u8) void {
        ui.gpa.free(ui.note);
        ui.note = ui.gpa.dupe(u8, what) catch "";
        ui.note_new = true;
        dvui.refresh(null, @src(), null);
    }

    // Doing things

    pub fn act(ui: *Ui, what: Do) void {
        const h = ui.host;
        const p = ui.player;
        for (&items) |*x| if (x.do == what and x.open and !ui.working()) return;
        switch (what) {
            .new => ui.dialog.open(ui, .new),
            .open => files.choose(.design, ui.folder()),
            .open_files => files.choose(.vhdl, ui.folder()),
            // Its own files first: others in the folder may have entities of the same name.
            .top => ui.lookInto(std.mem.concat(ui.arena, []const u8, &.{ &.{ui.now.folder}, ui.now.files }) catch &.{ui.now.folder}, true),
            .pins => files.choose(.pins, ui.folder()),
            .boards => ui.dialog.open(ui, .boards),
            .save_picture => p.?.send(.write_picture),
            .save_recording => p.?.send(.write_recording),
            .close => h.later(.{ .do = "close" }),
            .quit => ui.leave = true,
            .editor => ui.edit(""),
            .build => h.later(.{ .do = "build" }),
            .copy_picture => if (ui.view.picture.len != 0) {
                ui.say(if (files.copyPicture(ui.gpa, ui.view.picture, screen.width, screen.height)) "The picture can be pasted now" else "The picture could not be copied");
            },
            .find => {
                h.later(.{ .do = "show", .page = "waves" });
                ui.browser.hidden = false;
                ui.browser.wants_find = true;
            },
            .settings => ui.dialog.open(ui, .settings),
            .pause => p.?.send(.{ .pause = !ui.view.paused }),
            .next => if (ui.view.picture.len != 0) p.?.send(.next_picture),
            .before, .after => {
                const forward = what == .after;
                if (ui.now.page == .memory) ui.stepMemory(forward) else ui.move(if (forward) ui.view.clock + 1 else ui.view.clock -| 1);
            },
            .remember => p.?.send(.save),
            .back => p.?.send(.load),
            .reset => h.later(.{ .do = "reset" }),
            .board, .waves, .memory, .advice, .terminal => h.later(.{ .do = "show", .page = @tagName(what) }),
            .theme => h.later(.{ .do = "settings", .light = !ui.now.settings.light }),
            .larger => h.later(.{ .do = "settings", .sizes = @min(2, ui.now.settings.sizes * 1.1) }),
            .smaller => h.later(.{ .do = "settings", .sizes = @max(0.7, ui.now.settings.sizes / 1.1) }),
            .agent => h.later(.{ .do = "settings", .agent_may_press = !ui.now.settings.agent_may_press }),
            .connect => {
                dvui.clipboardTextSet(connect_command);
                ui.say("Copied: " ++ connect_command);
            },
            .keys => ui.dialog.open(ui, .keys),
            .update => {
                ui.newer.look(ui.io, h.environ);
                ui.dialog.open(ui, .update);
            },
            .about => ui.dialog.open(ui, .about),
        }
    }

    fn readyToMove(ui: *Ui) bool {
        if (ui.moving) |j| {
            if (!j.done.load(.acquire)) return false;
            ui.host.finish(j);
            ui.moving = null;
        }
        return true;
    }

    /// The memory snapshot uses the simulator's clock, which can run ahead of
    /// the board shown in the window. Request a relative step at the simulator.
    pub fn stepMemory(ui: *Ui, forward: bool) void {
        if (!ui.readyToMove()) return;
        if (!ui.view.paused) return ui.player.?.send(.{ .pause = true });
        if (!forward and (if (ui.view.memory) |m| m.clock else ui.view.clock) == 0) return;
        const command: []const u8 = if (forward) "run" else "back";
        ui.moving = ui.host.begun(.{ .do = command, .clocks = 1 });
    }

    /// Lets the design go to another clock, if it does not already go somewhere.
    pub fn move(ui: *Ui, clock: u64) void {
        if (!ui.readyToMove()) return;
        const now = ui.view.clock;
        if (!ui.view.paused) return ui.player.?.send(.{ .pause = true });
        if (clock == now) return;
        ui.moving = if (clock > now) ui.host.begun(.{ .do = "run", .clocks = clock - now }) else ui.host.begun(.{ .do = "back", .clocks = now - clock });
    }

    /// Opens the place that `text` names (file.vhd:12:...), or else the first file.
    pub fn edit(ui: *Ui, text: []const u8) void {
        if (ui.now.files.len == 0) return ui.say("This project has no VHDL files");
        var path = ui.now.files[ui.now.files.len - 1];
        var row: u32 = 0;
        for (ui.now.files) |f| {
            const name = std.fs.path.basename(f);
            const i = std.mem.indexOf(u8, text, name) orelse continue;
            path = f;
            const after = text[i + name.len ..];
            if (after.len > 1 and after[0] == ':') {
                var n: usize = 1;
                while (n < after.len and std.ascii.isDigit(after[n])) n += 1;
                row = std.fmt.parseInt(u32, after[1..n], 10) catch 0;
            }
            break;
        }
        const program = files.edit(ui.io, ui.arena, ui.host.environ, ui.now.settings.editor, path, row) catch
            return ui.say("No editor could be started. Choose one in the settings");
        ui.say(std.fmt.allocPrint(ui.arena, "Opened {s} with {s}", .{ std.fs.path.basename(path), program }) catch "Opened");
    }

    /// Where file windows begin: at the open project, or else at the last one.
    pub fn folder(ui: *Ui) []const u8 {
        if (ui.working() and ui.now.folder.len != 0) return ui.now.folder;
        ui.lists.read(ui);
        return if (ui.lists.recent.len != 0) ui.lists.recent[0].folder else "";
    }

    /// Opens a folder.  If more than one entity could be the design, the person chooses.
    fn lookInto(ui: *Ui, paths: []const []const u8, asks: bool) void {
        if (ui.survey != null) return;
        dialogs.freeAll(ui.gpa, ui.survey_paths);
        ui.survey_paths = dialogs.dupeAll(ui.gpa, paths);
        ui.survey_asks = asks;
        ui.survey = ui.host.begun(.{ .do = "entities", .paths = ui.survey_paths });
    }

    fn takeSurvey(ui: *Ui) void {
        const j = ui.survey orelse return;
        if (!j.done.load(.acquire)) return;
        ui.survey = null;
        defer ui.host.finish(j);
        const Found = struct { ok: bool = false, project: bool = false, entities: []const struct { board: ?[]const u8 = null } = &.{} };
        const found = std.json.parseFromSliceLeaky(Found, ui.arena, j.answer, .{ .ignore_unknown_fields = true }) catch Found{};
        const whole_folder = ui.survey_paths.len == 1 and !tishtrya.vhdl.isVhdl(ui.survey_paths[0]);
        const known = found.project or found.entities.len != 0 and found.entities[0].board != null and (found.entities.len == 1 or !whole_folder);
        // Without a question, or with a mistake that opening tells about as well.
        if (!found.ok or !ui.survey_asks and known) {
            ui.dialog.close(ui);
            return ui.host.later(.{ .do = "open", .paths = ui.survey_paths });
        }
        ui.dialog.openSurvey(ui, ui.survey_paths, j.answer);
    }

    /// Files that were chosen in the file window, or dropped on this one.
    fn takeFiles(ui: *Ui) void {
        ui.takeSurvey();
        const got = files.take(ui.arena) orelse return;
        if (got.paths.len == 0) return;
        const first = got.paths[0];
        const pins = for (got.paths) |p| {
            if (tishtrya.pinfile.formatOf(p) != null or std.ascii.endsWithIgnoreCase(p, "board.zon")) break p;
        } else null;
        const code = for (got.paths) |p| {
            if (!std.mem.eql(u8, p, pins orelse "")) break true;
        } else false;
        switch (got.why) {
            .folder => ui.dialog.setFolder(first),
            .design => ui.lookInto(&.{first}, false),
            inline .ghdl, .yosys, .zig => |t| ui.dialog.setTool(ui, @field(tishtrya.tools.Tool, @tagName(t)), first),
            .vhdl, .pins, .dropped => {
                // With VHDL it is a whole project.  Alone it can be a new board, or the
                // one for the design that is open.
                if (code) {
                    const made = if (ui.dialog.kind == .import) ui.dialog.made else null;
                    if (made == null and !std.ascii.endsWithIgnoreCase(first, ".json")) return ui.lookInto(got.paths, false);
                    ui.host.later(.{ .do = "open", .paths = got.paths, .board = made });
                    ui.dialog.close(ui);
                } else if (ui.dialog.kind == .entity) {
                    ui.dialog.addPins(first);
                } else {
                    ui.dialog.open(ui, .import);
                    ui.dialog.setFile(ui, first);
                }
            },
        }
    }

    fn keyboard(ui: *Ui, only_ctrl: bool) void {
        for (dvui.events()) |*e| {
            if (e.handled or e.evt != .key) continue;
            const key = e.evt.key;
            if (only_ctrl and !(key.mod.control() or key.mod.command())) continue;
            if (key.action == .down and key.code == .escape) {
                if (ui.dialog.kind != .none) {
                    e.handled = true;
                    ui.dialog.close(ui);
                }
                continue;
            }
            const ctrl = key.mod.control() or key.mod.command();
            if (ui.dialog.kind != .none or key.mod.alt() or (ui.typing and !ctrl)) {
                // A button that was held must not hang.
                if (key.action == .up) ui.boardKey(e);
                continue;
            }
            if (!ctrl and ui.working()) ui.boardKey(e);
            if (e.handled or key.action == .up) continue;
            for (&items) |*x| {
                if (x.key != key.code or x.key == .unknown or x.ctrl != ctrl) continue;
                if (x.shift != key.mod.shift() and x.key != .equal) continue;
                // Only walking through clocks may repeat.
                if (key.action == .repeat and x.do != .before and x.do != .after) continue;
                e.handled = true;
                ui.act(x.do);
                break;
            }
        }
    }

    /// 0 to 9 hold a button, with shift they turn a switch.
    fn boardKey(ui: *Ui, e: *dvui.Event) void {
        const key = e.evt.key;
        const number = @as(i32, @intFromEnum(key.code)) - @intFromEnum(dvui.enums.Key.zero);
        if (number < 0 or number > 9 or !ui.working()) return;
        const b = ui.player.?.board orelse return;
        if (key.mod.shift() and key.action == .down) {
            for (b.switches, b.buttons.len..) |*x, i| if (parts.numberOf(x.name) == number) {
                e.handled = true;
                return ui.set(i, !ui.view.controls[i]);
            };
            return;
        }
        for (b.buttons, 0..) |*x, i| if (parts.numberOf(x.name) == number) {
            const on = key.action != .up;
            e.handled = true;
            if (key.action == .repeat or on == ui.keys[i]) return;
            ui.keys[i] = on;
            if (!ui.held[i]) ui.set(i, on);
            return;
        };
    }

    pub fn set(ui: *Ui, i: usize, on: bool) void {
        ui.view.controls[i] = on;
        ui.player.?.send(.{ .set = .{ .control = i, .on = on } });
    }

    /// Ends a frame.  If somebody wants a picture of the whole window, it is this frame.
    pub fn finish(ui: *Ui, win: *dvui.Window, backend: *Backend) !?u32 {
        const h = ui.host;
        h.lock.lockUncancelable(h.io);
        const shot = h.shot;
        h.shot = null;
        h.lock.unlock(h.io);
        const s = shot orelse return win.end(.{});
        // Once it is on the screen, SDL does not have it any more.
        const end = try win.end(.{ .manage_backend = false });
        files.savePixels(ui.io, ui.gpa, backend.renderer, s.path) catch |e| {
            s.failed = @errorName(e);
        };
        s.done.set(ui.io);
        _ = Backend.c.SDL_RenderPresent(backend.renderer);
        return end;
    }
};

fn speedText(arena: std.mem.Allocator, v: *const View, hz: u64) []const u8 {
    if (v.paused) return "Paused";
    if (v.speed == 0) return "Starting";
    const million = v.speed / 1e6;
    if (hz == 0) return std.fmt.allocPrint(arena, "{d:.2} M clocks/s", .{million}) catch "";
    const times = @as(f64, @floatFromInt(hz)) / v.speed;
    if (times < 1.03) return std.fmt.allocPrint(arena, "Real speed, {d:.1} M clocks/s", .{million}) catch "";
    return std.fmt.allocPrint(arena, "{d:.1} times slower than the real board, {d:.2} M clocks/s", .{ times, million }) catch "";
}

test {
    _ = parts;
    _ = files;
    _ = @import("signals.zig");
}

test "arguments" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const o = try parse(std.testing.io, state.allocator(), &.{ "/a/x.vhd", "--board", "de0-cv", "--mode", "gpu" });
    try std.testing.expectEqualStrings("/a/x.vhd", o.paths[0]);
    try std.testing.expectEqualStrings("de0-cv", o.board.?);
    try std.testing.expectError(error.Usage, parse(std.testing.io, state.allocator(), &.{"--what"}));
}
