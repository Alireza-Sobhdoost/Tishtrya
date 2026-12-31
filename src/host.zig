// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! One open project with its running board, for everybody who wants to see or use it:
//!
//!   window ───────────────┐
//!   tishtrya press KEY1 ──┤ commands, one JSON object per line   ┌──────────┐
//!   an agent (mcp.zig) ───┴────────► Host ──────────────────────►│ Player   │
//!                                    opens and builds projects   └──────────┘
//!
//! Because it is the same board for all, whatever one of them does, all others see.  With
//! a window, the Host lives in the window's program.  Without one, `tishtrya host` runs it.
//!
//! Others reach it through a socket, a file that only this user can open.  Everything
//! that player.zig and serve.zig understand works there, and also the commands of the
//! enum Own below: open a project, build it again, show another page, and so on.
const std = @import("std");
const system = @import("system.zig");
const Allocator = std.mem.Allocator;
const nl = @import("netlist.zig");
const board = @import("board.zig");
const import = @import("import.zig");
const tools = @import("tools.zig");
const player = @import("player.zig");
const project = @import("project.zig");
const reads = @import("data.zig");
const run = @import("run.zig");
const serve = @import("serve.zig");
const template = @import("template.zig");
const vulkan = @import("vulkan.zig");
const Mode = @import("engine.zig").Mode;
const Player = player.Player;
const Json = std.json.Stringify;

pub const usage =
    \\       tishtrya host [--quiet]
    \\
    \\Run a board without a window, for the commands below and for agents.
    \\
;

pub const Page = enum { board, waves, memory, advice, terminal };
/// What a person can choose on the page of the board.
pub const Chosen = enum { design, screen, clock, digits, lights, switches, buttons };

pub const Who = enum { you, terminal, agent };
pub const Entry = struct { who: Who, text: []const u8, answer: []const u8 };

/// Commands of the Host itself.
const Own = enum { hello, status, entities, setup, open, new, build, close, projects, forget, boards, use_board, correct_board, import_board, new_board, remove_board, settings, tools, show, window, log, quit };

/// What an agent may do as long as the person has not allowed more.
const looking = [_][]const u8{ "hello", "status", "entities", "setup", "projects", "boards", "tools", "show", "window", "log", "info", "state", "look", "picture", "signals", "read", "waves", "memories", "memory", "advice" };

const Fields = struct {
    do: []const u8 = "",
    id: ?std.json.Value = null,
    who: ?[]const u8 = null,
    paths: []const []const u8 = &.{},
    name: ?[]const u8 = null,
    top: ?[]const u8 = null,
    board: ?[]const u8 = null,
    pins: ?[]const u8 = null,
    clock: ?[]const u8 = null,
    mhz: ?f64 = null,
    mode: ?Mode = null,
    folder: ?[]const u8 = null,
    example: template.Example = .lights,
    file: ?[]const u8 = null,
    low: []const u8 = "",
    high: []const u8 = "",
    switches: []const u8 = "",
    first_digit: ?import.Side = null,
    replace: bool = false,
    use: bool = false,
    buttons: u32 = 4,
    switch_count: u32 = 8,
    leds: u32 = 8,
    digits: u32 = 4,
    screen: bool = true,
    page: ?Page = null,
    part: ?Chosen = null,
    light: ?bool = null,
    editor: ?[]const u8 = null,
    gpu: ?[]const u8 = null,
    sizes: ?f32 = null,
    /// The program or its folder.  "auto" is the one on PATH.
    ghdl: ?[]const u8 = null,
    yosys: ?[]const u8 = null,
    zig: ?[]const u8 = null,
    agent_may_press: ?bool = null,
    updates: ?bool = null,
    automatic: bool = false,
    /// The design stands still at clock 0 at first.
    paused: bool = false,
};

pub const ToolInfo = struct { name: []const u8, path: []const u8 = "", version: []const u8 = "", chosen: bool = false };

/// Something the window asked for.  Free it with Host.finish.
pub const Job = struct {
    text: []const u8,
    who: Who,
    answer: []const u8 = "",
    done: std.atomic.Value(bool) = .init(false),
    /// Nobody waits for the answer.
    alone: bool = false,
};

/// A picture of the whole window, which only the window can take.
pub const Shot = struct { path: []const u8, done: std.Io.Event = .unset, failed: ?[]const u8 = null };

pub const Host = struct {
    io: std.Io,
    gpa: Allocator,
    environ: *const std.process.Environ.Map,
    place: project.Place,
    /// There is a window, which decides when the player may change.
    windowed: bool,
    /// Called when there is something new to see.
    wake: *const fn () void,

    /// Protects everything up to the empty line.
    lock: std.Io.Mutex = .init,
    phase: enum { empty, working, open, failed } = .empty,
    /// What it is doing, or what went wrong.
    message: []const u8 = "",
    player: ?*Player = null,
    wanted: ?*Player = null,
    /// The open project.  Its texts live in `holder`.
    project: ?project.Project = null,
    settings: project.Settings = .{},
    page: Page = .board,
    chosen: Chosen = .buttons,
    log: std.ArrayList(Entry) = .empty,
    agents: u32 = 0,
    shot: ?*Shot = null,
    /// Changes with everything above.
    version: u64 = 0,
    /// The VHDL changed after it was built.
    old: bool = false,
    built: i96 = 0,
    /// The files that changed: since the project was open last, or, if `old`, since the
    /// build that runs.  Null if there is nothing to compare with.
    changes: ?[]const project.Change = null,
    /// Counts what there is to tell about them.
    changes_number: u64 = 0,
    /// Somebody asked for the end.  The window does it, because only its own thread may
    /// take away what it draws with.
    ends: bool = false,
    /// The newest file that was compared.
    compared: i96 = 0,

    /// One thing after the other: open, build, close.
    work: std.Io.Mutex = .init,
    /// Lives as long as the open project.
    holder: ?*Holder = null,
    socket: []const u8 = "",
    /// The next design begins like this.
    paused: bool = false,
    /// Things the window asked for.
    asked: std.ArrayList(*Job) = .empty,
    asked_wake: std.Io.Condition = .init,

    const Holder = struct { arena: std.heap.ArenaAllocator, options: run.Options, player: Player };

    pub fn init(io: std.Io, gpa: Allocator, arena: Allocator, environ: *const std.process.Environ.Map, windowed: bool, wake: *const fn () void) !Host {
        const place: project.Place = try .init(io, arena, environ);
        var h: Host = .{ .io = io, .gpa = gpa, .environ = environ, .place = place, .windowed = windowed, .wake = wake };
        h.settings = place.settings(arena);
        return h;
    }

    /// Opens the socket and begins to work.  `h` must stay where it is.
    pub fn start(h: *Host, arena: Allocator) !void {
        h.listen(arena) catch |e| {
            // Without a window nobody could reach this program at all.
            if (!h.windowed) return e;
            std.debug.print("the command line cannot reach this window: {s}\n", .{@errorName(e)});
        };
        (try std.Thread.spawn(.{}, worker, .{h})).detach();
        (try std.Thread.spawn(.{}, watchFiles, .{h})).detach();
    }

    fn listen(h: *Host, arena: Allocator) !void {
        const path = try socketPath(h.io, arena, h.environ);
        std.Io.Dir.cwd().deleteFile(h.io, path) catch {};
        const address: std.Io.net.UnixAddress = try .init(path);
        const server = try h.gpa.create(std.Io.net.Server);
        server.* = try address.listen(h.io, .{});
        h.socket = path;
        (try std.Thread.spawn(.{}, accept, .{ h, server })).detach();
    }

    pub fn stop(h: *Host) void {
        if (h.socket.len != 0) std.Io.Dir.cwd().deleteFile(h.io, h.socket) catch {};
        h.rememberSpeed();
    }

    // For the window

    /// Call it before every picture of the window.  Only then the player changes.
    pub fn take(h: *Host) void {
        h.lock.lockUncancelable(h.io);
        defer h.lock.unlock(h.io);
        h.player = h.wanted;
    }

    /// Does something later, on another thread.  For the window, which must not wait.
    /// `command` becomes the JSON object of the command.
    pub fn later(h: *Host, command: anytype) void {
        const job = h.jobFor(command) catch return;
        job.alone = true;
        h.give(job);
    }

    /// The same, for whoever wants the answer: look at `done` in every frame.
    pub fn begun(h: *Host, command: anytype) ?*Job {
        const j = h.jobFor(command) catch return null;
        h.give(j);
        return j;
    }

    /// A command that was typed in the window.
    pub fn typed(h: *Host, json: []const u8) void {
        const j = h.gpa.create(Job) catch return;
        j.* = .{ .text = h.gpa.dupe(u8, json) catch return h.gpa.destroy(j), .who = .terminal, .alone = true };
        h.give(j);
    }

    pub fn finish(h: *Host, j: *Job) void {
        h.gpa.free(j.text);
        h.gpa.free(j.answer);
        h.gpa.destroy(j);
    }

    fn jobFor(h: *Host, command: anytype) !*Job {
        const j = try h.gpa.create(Job);
        errdefer h.gpa.destroy(j);
        j.* = .{ .text = try Json.valueAlloc(h.gpa, command, .{ .emit_null_optional_fields = false }), .who = .you };
        return j;
    }

    fn give(h: *Host, j: *Job) void {
        h.lock.lockUncancelable(h.io);
        defer h.lock.unlock(h.io);
        h.asked.append(h.gpa, j) catch return h.finish(j);
        h.asked_wake.signal(h.io);
    }

    /// The window closes: ends the design properly, unless it is busy.
    pub fn leaveWindow(h: *Host) void {
        h.lock.lockUncancelable(h.io);
        h.windowed = false;
        h.player = h.wanted;
        h.lock.unlock(h.io);
        if (h.work.tryLock()) h.closeProject();
        h.stop();
    }

    fn worker(h: *Host) void {
        while (true) {
            h.lock.lockUncancelable(h.io);
            while (h.asked.items.len == 0) h.asked_wake.waitUncancelable(h.io, &h.lock);
            const j = h.asked.orderedRemove(0);
            h.lock.unlock(h.io);
            j.answer = h.do(j.text, j.who) catch "";
            if (j.alone) {
                h.finish(j);
                continue;
            }
            j.done.store(true, .release);
            h.wake();
        }
    }

    fn changed(h: *Host) void {
        h.version += 1;
        h.lock.unlock(h.io);
        h.wake();
    }

    /// Sees when somebody saves the VHDL in an editor.
    fn watchFiles(h: *Host) void {
        var scratch: std.heap.ArenaAllocator = .init(h.gpa);
        while (true) {
            h.io.sleep(.fromMilliseconds(700), .awake) catch return;
            _ = scratch.reset(.retain_capacity);
            if (!h.work.tryLock()) continue;
            defer h.work.unlock(h.io);
            const holder = h.holder orelse continue;
            _ = holder;
            const p = h.project orelse continue;
            const arena = scratch.allocator();
            const newest = p.changed(arena);
            if (newest <= h.built or newest == h.compared) continue;
            h.compared = newest;
            // Saved again without a change, or with the change taken back, it is not old.
            var again = p;
            const found = again.compare(arena) catch continue;
            const list = h.keepChanges(found) catch continue;
            const old = if (list) |l| for (l) |x| {
                if (x.design) break true;
            } else false else true;
            if (old == h.old and !old) {
                h.freeChanges(list);
                continue;
            }
            h.lock.lockUncancelable(h.io);
            h.old = old;
            h.freeChanges(h.changes);
            h.changes = if (old) list else null;
            if (!old) h.freeChanges(list);
            h.changes_number += 1;
            h.changed();
        }
    }

    fn keepChanges(h: *Host, from: ?[]const project.Change) !?[]const project.Change {
        const list = try h.gpa.dupe(project.Change, from orelse return null);
        for (list) |*x| x.file = h.gpa.dupe(u8, x.file) catch "";
        return list;
    }
    fn freeChanges(h: *Host, from: ?[]const project.Change) void {
        const list = from orelse return;
        for (list) |x| h.gpa.free(x.file);
        h.gpa.free(list);
    }

    // Others

    pub fn directory(arena: Allocator, environ: *const std.process.Environ.Map) ![]const u8 {
        if (environ.get("XDG_RUNTIME_DIR")) |d| return std.fs.path.join(arena, &.{ d, "tishtrya" });
        return std.fs.path.join(arena, &.{ system.home(environ), ".cache/tishtrya/run" });
    }

    fn socketPath(io: std.Io, arena: Allocator, environ: *const std.process.Environ.Map) ![]const u8 {
        if (environ.get("TISHTRYA_SOCKET")) |x| return x;
        const dir = try directory(arena, environ);
        try std.Io.Dir.cwd().createDirPath(io, dir);
        // Only for this user, also without XDG_RUNTIME_DIR.
        if (@import("builtin").os.tag != .windows) try std.Io.Dir.cwd().setFilePermissions(io, dir, .fromMode(0o700), .{});
        return std.fmt.allocPrint(arena, "{s}/{d}.sock", .{ dir, system.processId() });
    }

    fn accept(h: *Host, server: *std.Io.net.Server) void {
        while (true) {
            const stream = server.accept(h.io) catch {
                h.io.sleep(.fromMilliseconds(100), .awake) catch return;
                continue;
            };
            const t = std.Thread.spawn(.{}, talk, .{ h, stream }) catch {
                stream.close(h.io);
                continue;
            };
            t.detach();
        }
    }

    fn talk(h: *Host, stream: std.Io.net.Stream) void {
        defer stream.close(h.io);
        const buffer = h.gpa.alloc(u8, 1 << 20) catch return;
        defer h.gpa.free(buffer);
        var in = stream.reader(h.io, buffer);
        var out_buffer: [1 << 14]u8 = undefined;
        var out = stream.writer(h.io, &out_buffer);
        var who: Who = .terminal;
        defer if (who == .agent) {
            h.lock.lockUncancelable(h.io);
            h.agents -= 1;
            h.changed();
        };
        while (true) {
            const line = (in.interface.takeDelimiter('\n') catch return) orelse return;
            const text = std.mem.trim(u8, line, " \r\t");
            if (text.len == 0) continue;
            if (who == .terminal and std.mem.indexOf(u8, text, "\"hello\"") != null and std.mem.indexOf(u8, text, "\"agent\"") != null) {
                who = .agent;
                h.lock.lockUncancelable(h.io);
                h.agents += 1;
                h.changed();
            }
            const answer = h.do(text, who) catch return;
            defer h.gpa.free(answer);
            out.interface.writeAll(answer) catch return;
            out.interface.flush() catch return;
        }
    }

    // Commands

    /// Carries out one command and returns the answer, one line, for the caller to free.
    /// Not for the thread of the window: it waits.
    pub fn do(h: *Host, text: []const u8, who: Who) ![]const u8 {
        var state: std.heap.ArenaAllocator = .init(h.gpa);
        defer state.deinit();
        const arena = state.allocator();
        var out: std.Io.Writer.Allocating = .init(h.gpa);
        errdefer out.deinit();
        var problem: nl.Problem = .{};
        var id: ?std.json.Value = null;
        const passed = h.carryOut(arena, text, who, &out.writer, &id, &problem) catch |e| passed: {
            out.clearRetainingCapacity();
            try serve.refuse(&out.writer, id, switch (e) {
                error.BadNetlist => problem.text,
                error.OutOfMemory => return e,
                else => @errorName(e),
            });
            try out.writer.writeByte('\n');
            break :passed false;
        };
        if (passed) {
            out.deinit();
            out = try h.pass(text, id);
        }
        const answer = try out.toOwnedSlice();
        h.write(who, text, answer);
        return answer;
    }

    /// Keeps it for the page Terminal.
    fn write(h: *Host, who: Who, text: []const u8, answer: []const u8) void {
        // What the window does by itself is only noise there.
        if (who == .you) return;
        for ([_][]const u8{ "\"log\"", "\"status\"", "\"hello\"" }) |x| if (std.mem.indexOf(u8, text[0..@min(text.len, 40)], x) != null) return;
        const e: Entry = .{
            .who = who,
            .text = h.gpa.dupe(u8, text) catch return,
            .answer = h.gpa.dupe(u8, answer[0..@min(answer.len, 4000)]) catch return,
        };
        h.lock.lockUncancelable(h.io);
        if (h.log.items.len == 500) {
            const old = h.log.orderedRemove(0);
            h.gpa.free(old.text);
            h.gpa.free(old.answer);
        }
        h.log.append(h.gpa, e) catch {};
        h.changed();
    }

    /// To the player, which answers on its own thread.
    fn pass(h: *Host, text: []const u8, id: ?std.json.Value) !std.Io.Writer.Allocating {
        var q: player.Request = .{ .text = text, .answer = .init(h.gpa) };
        errdefer q.answer.deinit();
        h.lock.lockUncancelable(h.io);
        const p = h.player;
        if (p) |x| x.ask(&q);
        const working = h.phase == .working;
        h.lock.unlock(h.io);
        if (p == null) {
            try serve.refuse(&q.answer.writer, id, if (working) "the project is not ready yet" else "no project is open");
            try q.answer.writer.writeByte('\n');
        } else q.done.waitUncancelable(h.io);
        return q.answer;
    }

    /// Returns true if the player must do it.
    fn carryOut(h: *Host, arena: Allocator, text: []const u8, who: Who, out: *std.Io.Writer, id: *?std.json.Value, problem: *nl.Problem) !bool {
        const c = std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{}) catch |e| {
            if (e == error.OutOfMemory) return e;
            return project.fail(arena, problem, "this is not JSON ({s})", .{@errorName(e)});
        };
        if (c != .object) return project.fail(arena, problem, "a command is an object, like {{\"do\":\"state\"}}", .{});
        id.* = c.object.get("id");
        const name = switch (c.object.get("do") orelse .null) {
            .string => |x| x,
            else => return project.fail(arena, problem, "\"do\" is missing", .{}),
        };
        if (who == .agent and h.windowed and !h.settingsNow().agent_may_press) {
            for (looking) |x| {
                if (std.mem.eql(u8, x, name)) break;
            } else return project.fail(arena, problem, "the person at the window has not allowed this yet: an agent can only look now. To allow it, they click \"It can only look: let it press\" at the bottom of the window", .{});
        }
        const own = std.meta.stringToEnum(Own, name) orelse return true;
        const f = std.json.parseFromValueLeaky(Fields, arena, c, .{}) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            return project.fail(arena, problem, "cannot understand this ({s})", .{@errorName(e)});
        };
        switch (own) {
            .open => try h.open(arena, &f, problem),
            .new => try h.new(arena, &f, problem),
            .build => try h.build(arena, &f, problem),
            .close => {
                h.work.lockUncancelable(h.io);
                defer h.work.unlock(h.io);
                h.closeProject();
            },
            .use_board => try h.useBoard(arena, f.name orelse return project.fail(arena, problem, "\"name\" is missing", .{}), &f, problem),
            .correct_board => try h.correctBoard(arena, &f, problem),
            .show => h.show(&f),
            .settings => try h.changeSettings(arena, &f, problem),
            .forget => try h.place.forget(arena, f.name orelse return project.fail(arena, problem, "\"name\" is missing: the project or its folder", .{}), problem),
            .remove_board => try h.place.removeBoard(arena, f.name orelse "", problem),
            .window => try h.picture(arena, &f, problem),
            else => {},
        }
        var json = try serve.begin(out, id.*);
        switch (own) {
            .hello => try serve.field(&json, "tishtrya", system.version),
            .projects => {
                try serve.field(&json, "projects", try h.place.recent(arena));
            },
            .entities => {
                const found = try h.place.survey(arena, f.paths, problem);
                inline for (@typeInfo(project.Survey).@"struct".fields) |x| try serve.field(&json, x.name, @field(found, x.name));
            },
            .setup => try serve.field(&json, "setup", try h.place.setup(arena, &.{ .paths = f.paths, .top = f.top, .board = f.board, .mhz = if (f.mhz) |x| @intFromFloat(x) else null }, problem)),
            .boards => try serve.field(&json, "boards", try h.place.boards(arena)),
            .tools => {
                const chosen = h.settingsNow().tools;
                var list: [std.enums.values(tools.Tool).len]ToolInfo = undefined;
                for (&list, std.enums.values(tools.Tool)) |*to, t| {
                    const path = chosen.where(h.io, arena, h.environ, t) orelse "";
                    to.* = .{ .name = @tagName(t), .path = path, .version = if (path.len == 0) "" else tools.version(h.io, arena, h.environ, path, t), .chosen = chosen.get(t).len != 0 };
                }
                try serve.field(&json, "tools", &list);
            },
            .import_board => {
                const from = f.file orelse return project.fail(arena, problem, "\"file\" is missing", .{});
                const made = try import.makeFromFile(h.io, arena, from, &.{
                    .name = f.name orelse std.fs.path.stem(from),
                    .mhz = if (f.mhz) |x| @intFromFloat(x) else null,
                    .otherwise_mhz = 50,
                    .low = f.low,
                    .high = f.high,
                    .switches = f.switches,
                    .first_digit = f.first_digit,
                }, problem);
                const board_id = try h.place.addBoard(arena, f.name orelse std.fs.path.stem(from), made.zon, f.replace, problem);
                if (f.use) try h.useBoard(arena, board_id, &f, problem);
                try serve.field(&json, "board", board_id);
                try serve.field(&json, "report", made.report);
            },
            .new_board => {
                const zon = try template.newBoard(arena, &.{ .name = f.name orelse "", .mhz = f.mhz orelse 50, .buttons = f.buttons, .switches = f.switch_count, .leds = f.leds, .digits = f.digits, .screen = f.screen, .buttons_low = std.mem.indexOf(u8, f.low, "btn") != null }, problem);
                try serve.field(&json, "board", try h.place.addBoard(arena, f.name.?, zon, f.replace, problem));
            },
            .open, .new, .build, .close, .status, .use_board, .correct_board, .settings, .show => {
                h.lock.lockUncancelable(h.io);
                defer h.lock.unlock(h.io);
                try serve.field(&json, "phase", @tagName(h.phase));
                if (h.message.len != 0) try serve.field(&json, "message", h.message);
                if (h.project) |p| {
                    try serve.field(&json, "project", p.file.name);
                    try serve.field(&json, "folder", p.dir);
                    try serve.field(&json, "top", p.file.top);
                    if (p.note.len != 0) try serve.field(&json, "note", p.note);
                    const files = try arena.alloc([]const u8, p.file.files.len);
                    for (files, p.file.files) |*to, from| to.* = try p.path(arena, from);
                    try serve.field(&json, "files", files);
                    try serve.field(&json, "files_changed", h.old);
                    if (h.changes) |x| try serve.field(&json, "changes", x);
                    if (h.holder) |x| {
                        try serve.field(&json, "mode", @tagName(x.options.mode));
                        if (x.player.gpu_name.len != 0) try serve.field(&json, "gpu", x.player.gpu_name);
                    }
                }
                try serve.field(&json, "page", @tagName(h.page));
                try serve.field(&json, "window", h.windowed);
                try serve.field(&json, "agent_may_press", h.settings.agent_may_press or !h.windowed);
            },
            .window => try serve.field(&json, "file", f.file.?),
            .log => {
                h.lock.lockUncancelable(h.io);
                defer h.lock.unlock(h.io);
                try json.objectField("log");
                try json.beginArray();
                for (h.log.items) |e| {
                    try json.beginObject();
                    try serve.field(&json, "who", @tagName(e.who));
                    try serve.field(&json, "command", e.text);
                    try serve.field(&json, "answer", std.mem.trimEnd(u8, e.answer, "\n"));
                    try json.endObject();
                }
                try json.endArray();
            },
            .forget, .remove_board, .quit => {},
        }
        try json.endObject();
        try out.writeByte('\n');
        if (own == .forget or own == .remove_board or own == .new_board or own == .import_board) {
            // The lists on the disk are others now.
            h.lock.lockUncancelable(h.io);
            h.changed();
        }
        if (own == .quit) {
            h.stop();
            (std.Thread.spawn(.{}, leave, .{h}) catch return false).detach();
        }
        return false;
    }

    /// The answer must still get out.
    fn leave(h: *Host) void {
        h.io.sleep(.fromMilliseconds(100), .awake) catch {};
        h.lock.lockUncancelable(h.io);
        if (!h.windowed) std.process.exit(0);
        h.ends = true;
        h.changed();
    }

    fn show(h: *Host, f: *const Fields) void {
        h.lock.lockUncancelable(h.io);
        if (f.page) |x| {
            const visible = x == .memory;
            if (visible != (h.page == .memory)) if (h.wanted) |p| p.send(.{ .memory_visible = visible });
            h.page = x;
        }
        if (f.part) |x| h.chosen = x;
        if (f.light) |x| h.settings.light = x;
        h.changed();
    }

    /// Several connections can change them.  Its texts are never freed.
    fn settingsNow(h: *Host) project.Settings {
        h.lock.lockUncancelable(h.io);
        defer h.lock.unlock(h.io);
        return h.settings;
    }

    fn changeSettings(h: *Host, arena: Allocator, f: *const Fields, problem: *nl.Problem) !void {
        if (f.gpu) |x| if (!std.mem.eql(u8, x, "auto") and !std.ascii.eqlIgnoreCase(x, "cuda")) {
            for (try vulkan.list(arena)) |*g| {
                if (g.usable and vulkan.isMeant(g, x)) break;
            } else return project.fail(arena, problem, "there is no GPU \"{s}\" here; tishtrya gpus shows them", .{x});
        };
        var chosen: [std.enums.values(tools.Tool).len]?[]const u8 = @splat(null);
        for ([_]?[]const u8{ f.ghdl, f.yosys, f.zig }, [_]tools.Tool{ .ghdl, .yosys, .zig }, &chosen) |given, t, *to| if (given) |x| {
            if (x.len == 0 or std.mem.eql(u8, x, "auto")) {
                to.* = "";
                continue;
            }
            const path = try project.absolute(h.io, arena, x);
            to.* = try h.gpa.dupe(u8, try tools.inside(h.io, arena, path, t) orelse
                return project.fail(arena, problem, "there is no {s} in {s}", .{ @tagName(t), path }));
        };
        h.lock.lockUncancelable(h.io);
        // Another command may have changed something at the same time.
        for ([_]tools.Tool{ .ghdl, .yosys, .zig }, chosen) |t, x| if (x) |path| h.settings.tools.set(t, path);
        if (f.light) |x| h.settings.light = x;
        if (f.sizes) |x| h.settings.sizes = x;
        if (f.agent_may_press) |x| h.settings.agent_may_press = x;
        if (f.updates) |x| h.settings.updates = x;
        if (f.editor) |x| h.settings.editor = try h.gpa.dupe(u8, x);
        // "auto" is the first one, and a GPU is only named to be used.
        if (f.gpu) |x| h.settings.gpu = if (std.mem.eql(u8, x, "auto")) "" else try h.gpa.dupe(u8, x);
        if (f.automatic) h.settings.mode = null else if (f.mode) |x| h.settings.mode = x;
        const s = h.settings;
        h.changed();
        try h.place.saveSettings(arena, s);
    }

    fn picture(h: *Host, arena: Allocator, f: *const Fields, problem: *nl.Problem) !void {
        if (!h.windowed) return project.fail(arena, problem, "there is no window; \"picture\" gives the screen of the board", .{});
        var shot: Shot = .{ .path = f.file orelse return project.fail(arena, problem, "\"file\" is missing", .{}) };
        // What was done just before must be drawn first.
        h.io.sleep(.fromMilliseconds(60), .awake) catch {};
        h.lock.lockUncancelable(h.io);
        if (h.shot != null) {
            h.lock.unlock(h.io);
            return project.fail(arena, problem, "somebody else takes a picture right now", .{});
        }
        h.shot = &shot;
        h.changed();
        shot.done.waitUncancelable(h.io);
        if (shot.failed) |x| return project.fail(arena, problem, "cannot take a picture of the window: {s}", .{x});
    }

    // Projects

    fn begin(h: *Host, message: []const u8) void {
        h.lock.lockUncancelable(h.io);
        // Only the one that has `work` reads this.
        h.place.tools = h.settings.tools;
        h.phase = .working;
        h.message = message;
        h.changed();
    }

    /// The message must live long.
    fn failed(h: *Host, text: []const u8) void {
        const copy = h.gpa.dupe(u8, text) catch "out of memory";
        h.lock.lockUncancelable(h.io);
        // What was open before is still there.
        h.phase = if (h.player != null) .open else .failed;
        h.message = copy;
        h.changed();
    }

    /// A project that could not be opened.  Why, was written into its memory.
    fn throwAway(h: *Host, x: *Holder, arena: Allocator, problem: *nl.Problem) void {
        problem.text = arena.dupe(u8, problem.text) catch "out of memory";
        x.arena.deinit();
        h.gpa.destroy(x);
    }

    fn open(h: *Host, arena: Allocator, f: *const Fields, problem: *nl.Problem) !void {
        h.work.lockUncancelable(h.io);
        defer h.work.unlock(h.io);
        h.paused = f.paused;
        h.begin("Looking at the files");
        errdefer |e| h.failed(if (e == error.BadNetlist) problem.text else @errorName(e));
        const x = try h.gpa.create(Holder);
        x.arena = .init(h.gpa);
        errdefer h.throwAway(x, arena, problem);
        const keep = x.arena.allocator();
        const p = try h.place.open(keep, &.{
            .paths = try dupeAll(keep, f.paths),
            .name = try dupe(keep, f.name),
            .top = try dupe(keep, f.top),
            .board = try dupe(keep, f.board),
            .pins = try dupe(keep, f.pins),
            .clock = try dupe(keep, f.clock),
            .mhz = if (f.mhz) |m| @intFromFloat(m) else null,
            .mode = f.mode,
            .low = try keep.dupe(u8, f.low),
            .high = try keep.dupe(u8, f.high),
            .first_digit = f.first_digit,
        }, problem);
        try h.launch(arena, x, p, false, problem);
    }

    fn new(h: *Host, arena: Allocator, f: *const Fields, problem: *nl.Problem) !void {
        h.work.lockUncancelable(h.io);
        defer h.work.unlock(h.io);
        h.paused = f.paused;
        h.begin("Writing the example");
        errdefer |e| h.failed(if (e == error.BadNetlist) problem.text else @errorName(e));
        const x = try h.gpa.create(Holder);
        x.arena = .init(h.gpa);
        errdefer h.throwAway(x, arena, problem);
        const keep = x.arena.allocator();
        const p = try h.place.create(keep, &.{
            .name = (try dupe(keep, f.name)) orelse "",
            .folder = try dupe(keep, f.folder),
            .board = (try dupe(keep, f.board)) orelse "de0-cv",
            .example = f.example,
        }, problem);
        try h.launch(arena, x, p, false, problem);
    }

    /// Reads the VHDL again.  If that fails, the design that runs goes on.
    fn build(h: *Host, arena: Allocator, f: *const Fields, problem: *nl.Problem) !void {
        h.work.lockUncancelable(h.io);
        defer h.work.unlock(h.io);
        h.paused = f.paused;
        const now = h.project orelse return project.fail(arena, problem, "no project is open", .{});
        try h.reopen(arena, now.dir, now.ready, null, null, null, problem);
    }

    fn useBoard(h: *Host, arena: Allocator, name: []const u8, f: *const Fields, problem: *nl.Problem) !void {
        h.work.lockUncancelable(h.io);
        defer h.work.unlock(h.io);
        h.paused = f.paused;
        const now = h.project orelse return project.fail(arena, problem, "no project is open", .{});
        try h.reopen(arena, now.dir, now.ready, name, if (f.mhz) |m| @intFromFloat(m) else null, null, problem);
    }

    /// Parts that are the wrong way round on the board of the open project.
    fn correctBoard(h: *Host, arena: Allocator, f: *const Fields, problem: *nl.Problem) !void {
        h.work.lockUncancelable(h.io);
        defer h.work.unlock(h.io);
        h.paused = f.paused;
        const now = h.project orelse return project.fail(arena, problem, "no project is open", .{});
        if (f.low.len == 0 and f.high.len == 0 and f.first_digit == null and f.mhz == null) return project.fail(arena, problem, "what is wrong? Say it with low, high, first_digit or mhz", .{});
        try h.reopen(arena, now.dir, now.ready, null, null, f, problem);
    }

    fn reopen(h: *Host, arena: Allocator, dir: []const u8, ready: ?[]const u8, new_board: ?[]const u8, mhz: ?u64, corrections: ?*const Fields, problem: *nl.Problem) !void {
        h.begin("Reading the VHDL");
        errdefer |e| h.failed(if (e == error.BadNetlist) problem.text else @errorName(e));
        const x = try h.gpa.create(Holder);
        x.arena = .init(h.gpa);
        errdefer h.throwAway(x, arena, problem);
        const keep = x.arena.allocator();
        var p: project.Project = undefined;
        if (dir.len == 0) {
            p = .{ .place = h.place, .dir = "", .ready = try dupe(keep, ready), .file = .{ .name = try keep.dupe(u8, h.project.?.file.name) } };
            p.file.board = try dupe(keep, h.project.?.file.board);
            p.file.pins = try dupe(keep, h.project.?.file.pins);
            p.file.clock = try dupe(keep, h.project.?.file.clock);
            p.file.mode = h.project.?.file.mode;
        } else p = try h.place.load(keep, try keep.dupe(u8, dir), problem);
        if (new_board != null or corrections != null) {
            const old = p.file;
            const old_text = if (p.dir.len == 0) null else std.Io.Dir.cwd().readFileAlloc(h.io, try p.path(arena, "board.zon"), arena, .limited(1 << 24)) catch null;
            if (new_board) |b| try p.setBoard(keep, try keep.dupe(u8, b), mhz, problem);
            if (corrections) |c| try p.correct(keep, try keep.dupe(u8, c.low), try keep.dupe(u8, c.high), c.first_digit, if (c.mhz) |f| @intFromFloat(f) else null, problem);
            try p.save(arena);
            // If the board does not fit, take the old one again.
            errdefer if (old_text) |t| {
                p.setBoardText(arena, t) catch {};
                p.file = old;
                p.save(arena) catch {};
            };
            try h.launch(arena, x, p, false, problem);
            return;
        }
        try h.launch(arena, x, p, false, problem);
    }

    /// Which way to run is the fastest here.
    fn bestMode(h: *Host, arena: Allocator) Mode {
        if (h.place.tools.where(h.io, arena, h.environ, .zig) != null) {
            // A GPU inside the processor is slower than the processor itself, see doc/usage.md.
            if (h.settingsNow().gpu.len != 0) return .gpu;
            const gpus = vulkan.list(arena) catch &.{};
            return if (gpus.len != 0 and gpus[0].usable and gpus[0].kind == .discrete) .gpu else .compiled;
        }
        return .changed;
    }

    /// Builds the project and starts it, instead of the one that is open.
    fn launch(h: *Host, arena: Allocator, x: *Holder, given: project.Project, again: bool, problem: *nl.Problem) anyerror!void {
        const keep = x.arena.allocator();
        var p = given;
        h.begin("Reading the VHDL");
        const changes = try p.compare(keep);
        try p.build(arena, again, problem);
        // Names in `p` that build() made
        p.file.board = try dupe(keep, p.file.board);
        const built = std.Io.Clock.real.now(h.io).toNanoseconds();
        h.check(arena, &p, problem) catch |e| {
            // A pin file that was only lying around may be for another design.
            if (e != error.BadNetlist or !p.board_found) return e;
            p.file.board = null;
            p.pin_file = null;
            p.note = "";
            try p.build(arena, false, problem);
            p.file.board = try dupe(keep, p.file.board);
            try h.check(arena, &p, problem);
        };
        p.data = try reads.copy(keep, p.data);

        x.options = .{ .clocks = 0 };
        if (p.file.board) |b| x.options.board = try p.path(keep, b);
        if (p.file.pins) |b| x.options.pins = try p.path(keep, b);
        if (p.file.clock) |c| try x.options.clock_names.append(keep, c);
        const settings = h.settingsNow();
        const told = p.file.mode orelse settings.mode;
        x.options.mode = told orelse h.bestMode(arena);
        if (settings.gpu.len != 0) x.options.gpu = try keep.dupe(u8, settings.gpu);
        x.options.zig = h.place.tools.program(h.environ, .zig);

        // Whoever builds the same design again still wants to see the same waves.
        var before: std.ArrayList(@import("player.zig").Watched) = .empty;
        if (h.holder) |old| if (h.project) |*q| if (p.dir.len != 0 and std.mem.eql(u8, q.dir, p.dir) and std.ascii.eqlIgnoreCase(q.file.top, p.file.top)) {
            old.player.lock.lockUncancelable(h.io);
            defer old.player.lock.unlock(h.io);
            for (old.player.view.watched) |w| try before.append(keep, .{ .name = try keep.dupe(u8, w.name), .colour = w.colour });
        };

        h.begin("Preparing the design. The first time, a large one takes about half a minute");
        h.rememberSpeed();
        while (true) {
            // The GPU has no room for two.
            h.swap(null);
            x.player = .init(h.io, h.gpa, h.environ, try p.netlist(keep), &x.options, awake);
            x.player.log = p.log(keep);
            x.player.first_signals = p.file.signals;
            x.player.before = before.items;
            x.player.paused = h.paused;
            x.player.view.paused = h.paused;
            try x.player.start();
            const ok = h.waitUntilReady(&x.player);
            if (ok) break;
            const text = try arena.dupe(u8, x.player.view.message);
            x.player.deinit();
            if (told == null and x.options.mode == .gpu) {
                // Not everything fits on every GPU, but the processor can do all of it.
                x.options.mode = .compiled;
                continue;
            }
            problem.text = text;
            return error.BadNetlist;
        }
        h.lock.lockUncancelable(h.io);
        h.holder = x;
        h.project = p;
        h.phase = .open;
        h.message = "";
        h.old = false;
        h.built = built;
        h.freeChanges(h.changes);
        h.changes = h.keepChanges(changes) catch null;
        h.changes_number += 1;
        const b = x.player.board;
        h.chosen = if (b == null) .design else if (b.?.buttons.len != 0) .buttons else if (b.?.switches.len != 0) .switches else .design;
        h.changed();
        h.put(&x.player);
        // The list of its files may be another one now.
        if (p.dir.len != 0 and p.ready == null) {
            p.save(arena) catch {};
            p.remember(arena) catch {};
        }
        if (p.dir.len != 0) h.place.remember(arena, .{ .dir = p.dir, .name = p.file.name, .board = if (b) |y| y.name else "", .hz = if (b) |y| y.hz else 0, .folder = p.folder(arena) catch "" }) catch {};
    }

    /// Finds out whether the board fits, before the running design is given up.
    fn check(h: *Host, arena: Allocator, p: *const project.Project, problem: *nl.Problem) !void {
        const path = try p.netlist(arena);
        const text = std.Io.Dir.cwd().readFileAlloc(h.io, path, arena, .limited(1 << 32)) catch |e|
            return project.fail(arena, problem, "cannot read {s}: {s}", .{ path, @errorName(e) });
        const n = try nl.load(arena, text, problem);
        const a = try @import("analysis.zig").analyse(arena, &n, problem);
        const e = try @import("engine.zig").Engine.init(arena, &n, &a, .changed, problem);
        if (p.file.board) |b| _ = try board.read(h.io, arena, try p.path(arena, b), if (p.file.pins) |x| try p.path(arena, x) else null, &e, problem);
    }

    /// Set by init, because the player only knows itself.
    pub var awake_target: *const fn () void = undefined;
    fn awake(_: *Player) void {
        awake_target();
    }

    fn waitUntilReady(h: *Host, p: *Player) bool {
        while (true) {
            p.lock.lockUncancelable(h.io);
            const phase = p.view.phase;
            p.lock.unlock(h.io);
            if (phase != .loading) return phase == .ready;
            h.io.sleep(.fromMilliseconds(5), .awake) catch {};
        }
    }

    /// Gives everybody this player, after the last one is gone.
    fn swap(h: *Host, p: ?*Player) void {
        h.put(p);
        if (p == null) {
            if (h.holder) |old| {
                old.player.deinit();
                h.lock.lockUncancelable(h.io);
                h.holder = null;
                h.project = null;
                h.lock.unlock(h.io);
                old.arena.deinit();
                h.gpa.destroy(old);
            }
        }
    }

    fn put(h: *Host, p: ?*Player) void {
        h.lock.lockUncancelable(h.io);
        h.wanted = p;
        if (h.page == .memory) if (p) |x| x.send(.{ .memory_visible = true });
        if (!h.windowed) h.player = p;
        h.lock.unlock(h.io);
        while (true) {
            h.wake();
            h.lock.lockUncancelable(h.io);
            const taken = h.player == p;
            h.lock.unlock(h.io);
            if (taken) return;
            h.io.sleep(.fromMilliseconds(2), .awake) catch {};
        }
    }

    fn closeProject(h: *Host) void {
        h.rememberSpeed();
        h.swap(null);
        h.lock.lockUncancelable(h.io);
        h.phase = .empty;
        h.message = "";
        h.changed();
    }

    /// For the list of projects: how fast it was, compared with the board.
    fn rememberSpeed(h: *Host) void {
        const x = h.holder orelse return;
        const p = h.project orelse return;
        const b = x.player.board orelse return;
        if (p.dir.len == 0) return;
        var state: std.heap.ArenaAllocator = .init(h.gpa);
        defer state.deinit();
        x.player.lock.lockUncancelable(h.io);
        const speed = x.player.view.speed;
        x.player.lock.unlock(h.io);
        h.place.remember(state.allocator(), .{ .dir = p.dir, .name = p.file.name, .board = b.name, .hz = b.hz, .speed = speed, .folder = p.folder(state.allocator()) catch "" }) catch {};
    }
};

fn dupe(arena: Allocator, text: ?[]const u8) !?[]const u8 {
    return if (text) |x| try arena.dupe(u8, x) else null;
}
fn dupeAll(arena: Allocator, list: []const []const u8) ![]const []const u8 {
    const to = try arena.alloc([]const u8, list.len);
    for (to, list) |*x, from| x.* = try arena.dupe(u8, from);
    return to;
}
