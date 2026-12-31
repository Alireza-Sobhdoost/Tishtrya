// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! The commands that a person types, such as `tishtrya press KEY1`: turns words into the
//! JSON commands of host.zig, and the answers into text.  The command line uses it (see
//! client.zig), and the page Terminal of the window too.
const std = @import("std");
const Allocator = std.mem.Allocator;
const nl = @import("netlist.zig");
const project = @import("project.zig");
const pinfile = @import("pinfile.zig");
const host = @import("host.zig");

pub const usage =
    \\Commands for the board that is open, in the window or with --no-window:
    \\
    \\  open FILE.vhd... [--board B]   open VHDL files, a folder, a project, or a pin file with
    \\                                 its VHDL.  B is a board, a .zon file or a pin file.
    \\                                 Also --top, --name, --pins, --clock, --mhz, --mode,
    \\                                 --low, --high and --first-digit as in board fix
    \\  setup FOLDER [--top E] [--board B]
    \\                                 the pins, levels and speed that open would use, and why
    \\  entities FOLDER                which entities could be the --top of open, and pin files
    \\  new NAME [--board B]           a new project with an example that works.  Also
    \\                                 --example lights|screen|empty, --folder DIR
    \\  build                          read the VHDL again after a change
    \\                                 These three begin at clock 0; with --paused they stay there
    \\  close | projects | forget DIR
    \\
    \\  boards                         all boards
    \\  board add PINFILE              a board from a .qsf, .xdc, .ucf, .lpf or .pcf file.  Also
    \\                                 --name, --mhz, --low A,B  --high A,B  --switches A,B
    \\                                 --first-digit left, --replace, --use
    \\  board new NAME                 a board without a pin file: --mhz --buttons --switches
    \\                                 --leds --digits N, --no-screen, --low btn
    \\  board use NAME | board remove NAME
    \\  board fix                      if parts of the open board are the wrong way round:
    \\                                 --low A,B (on at 0)  --high A,B  --first-digit left|right|other,
    \\                                 --mhz N
    \\
    \\  state                          what the board shows, has and does
    \\  go | pause | next | reset      run at real speed, stop, one picture, reset button
    \\  press NAME [--for 200ms]       hold a button or switch one on; with --for only so long
    \\  release NAME | set INPUT VALUE
    \\  run 20ms | run 5000 | run 3 pictures
    \\                                 exactly so long, then stand still
    \\  until SIGNAL[=VALUE] [--within 1s]
    \\                                 run until it has this value, or changes
    \\  play [--press NAME@2s] [--until SIGNAL=VALUE] [--for 5s]
    \\  back [CLOCKS]                  some clocks back
    \\  remember | go-back             keep this moment, and return to it
    \\
    \\  look | signals [TEXT] [--regex] | read SIGNAL...
    \\  waves SIGNAL... [--before 50] [--after 50]
    \\  watch SIGNAL... [--add | --remove] [--colour NAME]
    \\                                 which waves the window shows
    \\  picture FILE.png | window FILE.png
    \\                                 the screen of the board, or the whole window
    \\  recording FILE.jsonl | advice | log
    \\  show board|waves|memory|advice|terminal [screen|buttons|switches|lights|digits|clock|design]
    \\  theme light|dark | settings [--agent look|press] [--editor E] [--mode M] [--gpu G]
    \\  settings --updates on|off      if the window looks for a newer version once a day
    \\  settings --ghdl FOLDER         where GHDL is, if not on PATH; also --yosys, --zig.
    \\                                 With auto it is the one on PATH again
    \\  tools                          which GHDL, Yosys and Zig are used
    \\  do JSON | quit
    \\
    \\Add --json for the answer as it is.  Times are 20ms, 2s or 5000 (clocks).
    \\
;

pub const Verb = enum { open, entities, setup, new, build, close, projects, forget, boards, board, state, go, pause, next, reset, press, release, set, run, until, play, back, remember, @"go-back", look, signals, read, waves, watch, picture, window, recording, advice, log, show, theme, settings, tools, do, quit };

pub const Step = struct { verb: Verb, text: []const u8, json: []const u8 };

pub fn isVerb(word: []const u8) bool {
    return std.meta.stringToEnum(Verb, word) != null;
}

const Words = struct {
    io: std.Io,
    arena: Allocator,
    problem: *nl.Problem,
    free: []const []const u8,
    names: []const []const u8,
    values: []const []const u8,
    used: []bool,

    fn fail(w: *Words, comptime fmt: []const u8, args: anytype) error{ OutOfMemory, BadNetlist } {
        return project.fail(w.arena, w.problem, fmt, args);
    }
    fn option(w: *Words, name: []const u8) ?[]const u8 {
        for (w.names, w.values, w.used) |n, v, *u| if (std.mem.eql(u8, n, name)) {
            u.* = true;
            return v;
        };
        return null;
    }
    fn flag(w: *Words, name: []const u8) bool {
        return w.option(name) != null;
    }
    fn number(w: *Words, T: type, name: []const u8) !?T {
        const v = w.option(name) orelse return null;
        return if (@typeInfo(T) == .float) std.fmt.parseFloat(T, v) catch w.fail("--{s} is a number, not {s}", .{ name, v }) else std.fmt.parseInt(T, v, 10) catch w.fail("--{s} is a whole number, not {s}", .{ name, v });
    }
    fn word(w: *Words, i: usize, what: []const u8) ![]const u8 {
        return if (i < w.free.len) w.free[i] else w.fail("{s} is missing", .{what});
    }
    /// The program that does it may stand in another folder.
    fn path(w: *Words, text: []const u8) ![]const u8 {
        return project.absolute(w.io, w.arena, text);
    }
    /// A program or its folder.
    fn tool(w: *Words, name: []const u8) !?[]const u8 {
        const t = w.option(name) orelse return null;
        return if (std.mem.eql(u8, t, "auto")) t else try w.path(t);
    }
    /// The name of a board, or a file.
    fn board(w: *Words, text: ?[]const u8) !?[]const u8 {
        const t = text orelse return null;
        return if (std.ascii.endsWithIgnoreCase(t, ".zon") or pinfile.formatOf(t) != null) try w.path(t) else t;
    }
    fn json(w: *Words, value: anytype) ![]const u8 {
        return std.json.Stringify.valueAlloc(w.arena, value, .{ .emit_null_optional_fields = false });
    }
    /// 20ms, 2s, or clocks
    fn time(w: *Words, text: []const u8) !Time {
        if (std.mem.endsWith(u8, text, "ms")) return .{ .ms = std.fmt.parseFloat(f64, text[0 .. text.len - 2]) catch return w.fail("{s} is no time; write 20ms, 2s or 5000", .{text}) };
        if (std.mem.endsWith(u8, text, "us")) return .{ .ms = (std.fmt.parseFloat(f64, text[0 .. text.len - 2]) catch return w.fail("{s} is no time", .{text})) / 1000 };
        if (std.mem.endsWith(u8, text, "s")) return .{ .ms = (std.fmt.parseFloat(f64, text[0 .. text.len - 1]) catch return w.fail("{s} is no time; write 20ms, 2s or 5000", .{text})) * 1000 };
        return .{ .clocks = std.fmt.parseInt(u64, text, 10) catch return w.fail("{s} is no time; write 20ms, 2s or 5000", .{text}) };
    }
    const Time = struct { ms: ?f64 = null, clocks: ?u64 = null };
};

const Until = struct { signal: []const u8, is: ?[]const u8 = null };
fn untilOf(text: []const u8) Until {
    const equal = std.mem.indexOfScalar(u8, text, '=') orelse return .{ .signal = text };
    return .{ .signal = text[0..equal], .is = text[equal + 1 ..] };
}

const flags = [_][]const u8{ "regex", "replace", "use", "no-screen", "add", "remove", "json", "no-window", "paused" };

/// The command that somebody probably meant.
pub fn nearest(word: []const u8) ?[]const u8 {
    var best: ?[]const u8 = null;
    var least: usize = 3;
    for (std.meta.fieldNames(Verb)) |name| {
        const d = distance(word, name);
        if (d < least and d * 2 < name.len) {
            least = d;
            best = name;
        }
    }
    return best;
}

/// How many letters are missing, too many or wrong.
fn distance(a: []const u8, b: []const u8) usize {
    var row: [24]usize = undefined;
    if (b.len >= row.len or a.len > 40) return 99;
    for (row[0 .. b.len + 1], 0..) |*x, i| x.* = i;
    for (a, 1..) |c, i| {
        var corner = row[0];
        row[0] = i;
        for (b, 1..) |d, k| {
            const new = @min(row[k] + 1, row[k - 1] + 1, corner + @intFromBool(c != d));
            corner = row[k];
            row[k] = new;
        }
    }
    return row[b.len];
}

test "guesses what was meant" {
    try std.testing.expectEqualStrings("press", nearest("prss").?);
    try std.testing.expectEqualStrings("remember", nearest("remeber").?);
    try std.testing.expectEqual(null, nearest("frobnicate"));
}

/// Turns `words` into commands, to be carried out one after the other.
pub fn translate(io: std.Io, arena: Allocator, words: []const []const u8, problem: *nl.Problem) ![]const Step {
    if (words.len == 0) return project.fail(arena, problem, "which command? \"tishtrya help\" shows all", .{});
    const verb = std.meta.stringToEnum(Verb, words[0]) orelse {
        const near = nearest(words[0]) orelse return project.fail(arena, problem, "there is no command {s}. \"tishtrya help\" shows all", .{words[0]});
        return project.fail(arena, problem, "there is no command {s}. Did you mean {s}? \"tishtrya help\" shows all", .{ words[0], near });
    };
    var free: std.ArrayList([]const u8) = .empty;
    var names: std.ArrayList([]const u8) = .empty;
    var values: std.ArrayList([]const u8) = .empty;
    var presses: std.ArrayList([]const u8) = .empty;
    var i: usize = 1;
    while (i < words.len) : (i += 1) {
        const x = words[i];
        if (!std.mem.startsWith(u8, x, "--")) {
            try free.append(arena, x);
            continue;
        }
        const name = x[2..];
        const is_flag = for (flags) |f| {
            if (std.mem.eql(u8, f, name)) break true;
        } else false;
        if (!is_flag and i + 1 == words.len) return project.fail(arena, problem, "{s} needs a value", .{x});
        if (std.mem.eql(u8, name, "press")) {
            i += 1;
            try presses.append(arena, words[i]);
            continue;
        }
        try names.append(arena, name);
        if (!is_flag) i += 1;
        try values.append(arena, if (is_flag) "" else words[i]);
    }
    const used = try arena.alloc(bool, names.items.len);
    @memset(used, false);
    var w: Words = .{ .io = io, .arena = arena, .problem = problem, .free = free.items, .names = names.items, .values = values.items, .used = used };
    for (names.items, used) |n, *u| for ([_][]const u8{ "json", "no-window" }) |x| if (std.mem.eql(u8, n, x)) {
        u.* = true;
    };

    var steps: std.ArrayList(Step) = .empty;
    const one: ?[]const u8 = switch (verb) {
        .open => open: {
            if (w.free.len == 0) return w.fail("open what? For example: tishtrya open ball.vhd --board board.ucf", .{});
            const paths = try arena.alloc([]const u8, w.free.len);
            for (paths, w.free) |*to, from| {
                const full = try w.path(from);
                // It can also be the name of a project.
                to.* = if (project.exists(io, full)) full else from;
            }
            break :open try w.json(.{
                .do = "open",
                .paths = paths,
                .top = w.option("top"),
                .name = w.option("name"),
                .board = try w.board(w.option("board")),
                .pins = if (w.option("pins")) |p| try w.path(p) else null,
                .clock = w.option("clock"),
                .mhz = try w.number(f64, "mhz"),
                .mode = w.option("mode"),
                .low = w.option("low"),
                .high = w.option("high"),
                .first_digit = w.option("first-digit"),
                .paused = if (w.flag("paused")) true else null,
            });
        },
        .setup => setup: {
            const paths = try arena.alloc([]const u8, @max(1, w.free.len));
            paths[0] = try w.path(".");
            for (paths[0..w.free.len], w.free) |*to, from| to.* = try w.path(from);
            break :setup try w.json(.{ .do = "setup", .paths = paths, .top = w.option("top"), .board = try w.board(w.option("board")), .mhz = try w.number(f64, "mhz") });
        },
        .entities => entities: {
            const paths = try arena.alloc([]const u8, @max(1, w.free.len));
            paths[0] = try w.path(".");
            for (paths[0..w.free.len], w.free) |*to, from| to.* = try w.path(from);
            break :entities try w.json(.{ .do = "entities", .paths = paths });
        },
        .new => try w.json(.{
            .do = "new",
            .name = try w.word(0, "the name"),
            .board = try w.board(w.option("board")),
            .folder = if (w.option("folder")) |p| try w.path(p) else null,
            .example = w.option("example"),
            .paused = if (w.flag("paused")) true else null,
        }),
        .build => try w.json(.{ .do = "build", .paused = if (w.flag("paused")) true else null }),
        .close, .projects, .boards, .state, .go, .pause, .next, .reset, .look, .advice, .log, .tools, .quit => try w.json(.{ .do = @tagName(verb) }),
        .forget => try w.json(.{ .do = "forget", .name = try w.path(if (w.free.len > 1) try std.mem.join(arena, " ", w.free) else try w.word(0, "the project or its folder")) }),
        .board => board: {
            const What = enum { add, new, use, remove, fix };
            const what = std.meta.stringToEnum(What, try w.word(0, "add, new, use, remove or fix")) orelse return w.fail("board add, new, use, remove or fix?", .{});
            const name = if (what == .fix) "" else try w.word(1, if (what == .add) "the pin file" else "the name of the board");
            break :board switch (what) {
                .add => try w.json(.{
                    .do = "import_board",
                    .file = try w.path(name),
                    .name = w.option("name"),
                    .mhz = try w.number(f64, "mhz"),
                    .low = w.option("low"),
                    .high = w.option("high"),
                    .switches = w.option("switches"),
                    .first_digit = w.option("first-digit"),
                    .replace = w.flag("replace"),
                    .use = w.flag("use"),
                }),
                .new => try w.json(.{
                    .do = "new_board",
                    .name = name,
                    .mhz = try w.number(f64, "mhz"),
                    .buttons = try w.number(u32, "buttons"),
                    .switch_count = try w.number(u32, "switches"),
                    .leds = try w.number(u32, "leds"),
                    .digits = try w.number(u32, "digits"),
                    .screen = !w.flag("no-screen"),
                    .low = w.option("low"),
                    .replace = w.flag("replace"),
                }),
                .use => try w.json(.{ .do = "use_board", .name = (try w.board(name)).?, .mhz = try w.number(f64, "mhz"), .paused = if (w.flag("paused")) true else null }),
                .fix => try w.json(.{
                    .do = "correct_board",
                    .low = w.option("low"),
                    .high = w.option("high"),
                    .first_digit = w.option("first-digit"),
                    .mhz = try w.number(f64, "mhz"),
                    .paused = if (w.flag("paused")) true else null,
                }),
                .remove => try w.json(.{ .do = "remove_board", .name = name }),
            };
        },
        .press, .release => press: {
            const time: Words.Time = if (w.option("for")) |t| try w.time(t) else .{};
            if (time.clocks != null) return w.fail("--for needs a unit, such as 200ms", .{});
            for (w.free[@min(1, w.free.len)..]) |name| try steps.append(arena, .{ .verb = verb, .text = "", .json = try w.json(.{ .do = @tagName(verb), .name = name, .ms = time.ms }) });
            break :press try w.json(.{ .do = @tagName(verb), .name = try w.word(0, "the name of a button or switch"), .ms = time.ms });
        },
        .set => set: {
            const name = try w.word(0, "the input or switch");
            const value = try w.word(1, "the value");
            // A switch of the board
            if (std.ascii.eqlIgnoreCase(value, "on")) break :set try w.json(.{ .do = "press", .name = name });
            if (std.ascii.eqlIgnoreCase(value, "off")) break :set try w.json(.{ .do = "release", .name = name });
            break :set try w.json(.{ .do = "set", .name = name, .value = value });
        },
        .run => run: {
            const first = try w.word(0, "how long (20ms, 5000, or 3 pictures)");
            if (w.free.len == 2 and std.mem.startsWith(u8, w.free[1], "picture"))
                break :run try w.json(.{ .do = "run", .pictures = std.fmt.parseInt(u64, first, 10) catch return w.fail("{s} is no number", .{first}) });
            const t = try w.time(first);
            break :run try w.json(.{ .do = "run", .ms = t.ms, .clocks = t.clocks });
        },
        .until => until: {
            const t = try w.time(w.option("within") orelse "1s");
            break :until try w.json(.{ .do = "run", .ms = t.ms, .clocks = t.clocks, .until = untilOf(try w.word(0, "the signal")) });
        },
        .play => play: {
            var now: f64 = 0;
            const Press = struct { name: []const u8, at: f64 };
            var list: std.ArrayList(Press) = .empty;
            for (presses.items) |p| {
                const at = std.mem.indexOfScalar(u8, p, '@');
                const t: Words.Time = if (at) |x| try w.time(p[x + 1 ..]) else .{ .ms = 0 };
                try list.append(arena, .{ .name = p[0 .. at orelse p.len], .at = t.ms orelse return w.fail("--press NAME@2s needs a unit", .{}) });
            }
            std.mem.sort(Press, list.items, {}, struct {
                fn earlier(_: void, a: Press, b: Press) bool {
                    return a.at < b.at;
                }
            }.earlier);
            const until = w.option("until");
            const long = w.option("for");
            if (list.items.len == 0 and until == null and long == null) break :play try w.json(.{ .do = "go" });
            for (list.items) |p| {
                if (p.at > now) try steps.append(arena, .{ .verb = .run, .text = "", .json = try w.json(.{ .do = "run", .ms = p.at - now }) });
                now = @max(now, p.at);
                try steps.append(arena, .{ .verb = .press, .text = "", .json = try w.json(.{ .do = "press", .name = p.name }) });
            }
            const t = try w.time(long orelse if (until != null) "10s" else "100ms");
            try steps.append(arena, .{ .verb = .until, .text = "", .json = try w.json(.{ .do = "run", .ms = t.ms, .clocks = t.clocks, .until = if (until) |u| untilOf(u) else null }) });
            for (list.items) |p| try steps.append(arena, .{ .verb = .release, .text = "", .json = try w.json(.{ .do = "release", .name = p.name }) });
            break :play null;
        },
        .back => try w.json(.{ .do = "back", .clocks = if (w.free.len == 0) 1 else std.fmt.parseInt(u64, w.free[0], 10) catch return w.fail("{s} is no number of clocks", .{w.free[0]}) }),
        .remember => try w.json(.{ .do = "save", .name = "window" }),
        .@"go-back" => try w.json(.{ .do = "load", .name = "window" }),
        .signals => try w.json(.{ .do = "signals", .match = if (w.free.len == 0) "" else w.free[0], .regex = if (w.flag("regex")) true else null }),
        .read => read: {
            _ = try w.word(0, "the signal");
            break :read try w.json(.{ .do = "read", .signals = w.free });
        },
        .waves => waves: {
            if (w.free.len == 0) break :waves try w.json(.{ .do = "show", .page = "waves" });
            break :waves try w.json(.{ .do = "waves", .signals = w.free, .before = (try w.number(u32, "before")) orelse 50, .after = (try w.number(u32, "after")) orelse 50 });
        },
        .watch => watch: {
            const add = w.flag("add");
            const remove = w.flag("remove");
            break :watch try w.json(.{ .do = "watch", .signals = if (w.free.len == 0) null else w.free, .add = add, .remove = remove, .colour = w.option("colour") orelse w.option("color") });
        },
        .picture, .window, .recording => try w.json(.{ .do = @tagName(verb), .file = try w.path(try w.word(0, "the file")) }),
        .show => try w.json(.{ .do = "show", .page = try choice(host.Page, &w, try w.word(0, "board, waves, memory, advice or terminal")), .part = if (w.free.len > 1) try choice(host.Chosen, &w, w.free[1]) else null }),
        .theme => try w.json(.{ .do = "settings", .light = std.mem.eql(u8, try w.word(0, "light or dark"), "light") }),
        .settings => settings: {
            const agent = w.option("agent");
            if (agent) |a| if (!std.mem.eql(u8, a, "look") and !std.mem.eql(u8, a, "press")) return w.fail("--agent look or --agent press?", .{});
            const updates = w.option("updates");
            if (updates) |x| if (!std.mem.eql(u8, x, "on") and !std.mem.eql(u8, x, "off")) return w.fail("--updates on or --updates off?", .{});
            const mode = w.option("mode");
            const automatic = if (mode) |m| std.mem.eql(u8, m, "auto") else false;
            break :settings try w.json(.{
                .do = "settings",
                .agent_may_press = if (agent) |a| std.mem.eql(u8, a, "press") else null,
                .updates = if (updates) |x| std.mem.eql(u8, x, "on") else null,
                .editor = w.option("editor"),
                .gpu = w.option("gpu"),
                .ghdl = try w.tool("ghdl"),
                .yosys = try w.tool("yosys"),
                .zig = try w.tool("zig"),
                .mode = if (automatic) null else mode,
                .automatic = automatic,
            });
        },
        .do => try w.word(0, "the JSON"),
    };
    if (one) |x| try steps.insert(arena, 0, .{ .verb = verb, .text = "", .json = x });
    for (w.names, used) |n, u| if (!u) return w.fail("{s} does not know --{s}", .{ @tagName(verb), n });
    return steps.items;
}

fn choice(T: type, w: *Words, text: []const u8) ![]const u8 {
    if (std.meta.stringToEnum(T, text) != null) return text;
    return w.fail("{s} is none of: {s}", .{ text, comptime names: {
        var all: []const u8 = "";
        for (std.meta.fieldNames(T)) |n| all = all ++ (if (all.len == 0) "" else ", ") ++ n;
        break :names all;
    } });
}

/// Writes the answer as a person wants to read it.  Returns false if it was an error.
pub fn show(arena: Allocator, w: *std.Io.Writer, verb: Verb, answer: []const u8) !bool {
    const v = std.json.parseFromSliceLeaky(std.json.Value, arena, answer, .{}) catch {
        try w.print("{s}\n", .{std.mem.trimEnd(u8, answer, "\n")});
        return true;
    };
    const o = v.object;
    if (o.get("ok")) |ok| if (!ok.bool) {
        try w.print("{s}\n", .{textOf(o.get("error"))});
        return false;
    };
    if (verb == .open or verb == .new or verb == .build or verb == .board) if (o.get("note")) |x| try w.print("{s}\n", .{textOf(x)});
    switch (verb) {
        .open, .new, .build => {
            try w.print("{s} is open", .{textOf(o.get("project"))});
            if (o.get("mode")) |m| try w.print(", running {s}", .{runs(m.string)});
            if (o.get("gpu")) |g| try w.print(" ({s})", .{textOf(g)});
            try w.writeAll("\n");
            if (verb != .new) if (o.get("changes")) |list| {
                if (list.array.items.len == 0) try w.writeAll("The code is the same as last time\n") else try w.writeAll("Since last time:\n");
                for (list.array.items) |x| {
                    const e = x.object;
                    try w.print("  {s: <8} {s}{s}\n", .{ textOf(e.get("what")), textOf(e.get("file")), if (e.get("design").?.bool) "" else "  (not part of the design)" });
                }
            };
            if (verb == .new) if (o.get("files")) |files| for (files.array.items) |f| try w.print("  {s}\n", .{f.string});
        },
        .board => if (o.get("report")) |r| {
            try w.print("{s}\nBoard {s} is in the list now.\n", .{ std.mem.trimEnd(u8, r.string, "\n"), textOf(o.get("board")) });
        } else if (o.get("board")) |b| {
            try w.print("Board {s} is in the list now.\n", .{b.string});
        } else try w.writeAll("Done\n"),
        .projects => {
            const list = o.get("projects").?.array.items;
            if (list.len == 0) try w.writeAll("No projects yet. Make one with: tishtrya new NAME\n");
            for (list) |x| try w.print("{s: <24}{s: <28}{s}\n", .{ textOf(x.object.get("name")), textOf(x.object.get("board")), textOf(x.object.get("dir")) });
        },
        .entities => {
            const folder = textOf(o.get("folder"));
            const short = struct {
                fn short(base: []const u8, path: []const u8) []const u8 {
                    return if (std.mem.startsWith(u8, path, base)) std.mem.trimStart(u8, path[base.len..], "/") else path;
                }
            }.short;
            for (o.get("entities").?.array.items, 0..) |x, i| {
                const e = x.object;
                const files: u64 = @intFromFloat(numberOf(e.get("files")));
                try w.print("{s: <28}{s: <40}{d} file{s}{s}\n", .{ textOf(e.get("name")), short(folder, textOf(e.get("file"))), files, if (files == 1) "" else "s", if (i == 0) ", would be opened" else if (e.get("part").?.bool) ", part of another one" else "" });
            }
            for (o.get("pins").?.array.items) |x| try w.print("Pin file: {s}\n", .{short(folder, x.string)});
        },
        .boards => for (o.get("boards").?.array.items) |x| {
            const b = x.object;
            try w.print("{s: <20}{s: <28}{d: >5.1} MHz", .{ textOf(b.get("id")), textOf(b.get("name")), numberOf(b.get("hz")) / 1e6 });
            for ([_][]const u8{ "buttons", "switches", "leds", "digits" }) |k| if (numberOf(b.get(k)) != 0) try w.print("  {d} {s}", .{ @as(u64, @intFromFloat(numberOf(b.get(k)))), k });
            try w.writeAll(if (b.get("screen").?.bool) "  screen\n" else "\n");
        },
        .state => {
            try w.print("{s}", .{textOf(o.get("design"))});
            if (o.get("board")) |b| try w.print(" on {s}", .{b.string});
            const hz = numberOf(o.get("clocks_per_second"));
            const clock = numberOf(o.get("clock"));
            try w.print("\n{s} at clock {d}", .{ if (o.get("paused").?.bool) "Stands still" else "Runs", @as(u64, @intFromFloat(clock)) });
            if (hz != 0) try w.print(" ({d:.3} s)", .{clock / hz});
            const now = numberOf(o.get("clocks_per_second_now"));
            if (now != 0 and !o.get("paused").?.bool) try w.print(", {d:.1} million clocks per second{s}", .{ now / 1e6, if (hz != 0 and now >= hz / 1.03) ", like the real board" else "" });
            try w.writeAll("\n");
            if (o.get("now")) |now_| try looks(arena, w, now_.object);
            for ([_][]const u8{ "buttons", "switches" }) |k| if (o.get(k)) |list| if (list.array.items.len != 0) {
                try w.print("{s: <10}", .{k});
                for (list.array.items) |x| try w.print("{s} ", .{x.string});
                try w.writeAll("\n");
            };
        },
        .look => try looks(arena, w, o),
        .signals => for (o.get("signals").?.array.items) |x| try w.print("{s} ({d} bits)\n", .{ textOf(x.object.get("name")), @as(u64, @intFromFloat(numberOf(x.object.get("bits")))) }),
        .read => {
            var list = o.get("values").?.object.iterator();
            while (list.next()) |x| try w.print("{s} = {f}\n", .{ x.key_ptr.*, Value{ .v = x.value_ptr.* } });
        },
        .waves => if (o.get("waves")) |all| {
            var list = all.object.iterator();
            while (list.next()) |x| {
                try w.print("{s}\n ", .{x.key_ptr.*});
                for (x.value_ptr.array.items, 0..) |change, i| {
                    if (i == 200) {
                        try w.print(" ... {d} more", .{x.value_ptr.array.items.len - i});
                        break;
                    }
                    try w.print(" {f}:{f}", .{ Value{ .v = change.array.items[0] }, Value{ .v = change.array.items[1] } });
                }
                try w.writeAll("\n");
            }
        },
        .watch => {
            try w.writeAll("Waves:");
            for (o.get("watched").?.array.items) |x| try w.print(" {s}", .{x.string});
            try w.writeAll("\n");
        },
        .advice => {
            const list = o.get("advice").?.array.items;
            if (list.len == 0) try w.writeAll("There is nothing to improve.\n");
            for (list) |x| {
                try w.print("{s}: {s}\n", .{ textOf(x.object.get("kind")), textOf(x.object.get("text")) });
                try w.writeAll("  ");
                if (x.object.get("file")) |f| {
                    try w.writeAll(f.string);
                    if (x.object.get("line")) |n| try w.print(":{d}", .{n.integer});
                    try w.writeAll(" ");
                }
                for (x.object.get("signals").?.array.items, 0..) |s, i| try w.print("{s}{s}", .{ if (i == 0) "" else ", ", s.string });
                try w.writeAll("\n");
            }
        },
        .log => for (o.get("log").?.array.items) |x| {
            const command = textOf(x.object.get("command"));
            try w.print("{s: <9}{s}\n", .{ textOf(x.object.get("who")), describe(arena, command) catch command });
            var said: std.Io.Writer.Allocating = .init(arena);
            const theirs = textOf(x.object.get("answer"));
            _ = show(arena, &said.writer, verbOf(arena, command), theirs) catch try said.writer.writeAll(theirs);
            var lines = std.mem.tokenizeScalar(u8, said.written(), '\n');
            while (lines.next()) |line| try w.print("         {s}\n", .{line});
        },
        .picture, .window, .recording => try w.print("Saved {s}\n", .{textOf(o.get("file"))}),
        .run, .until => {
            const why = textOf(o.get("stopped"));
            try w.print("{s}, now at clock {f}\n", .{ if (verb == .until and std.mem.eql(u8, why, "clocks")) "It did not happen in that time" else if (std.mem.eql(u8, why, "asked")) "Stopped early" else "Done", Value{ .v = o.get("clock").? } });
        },
        .setup => {
            const s = o.get("setup").?.object;
            try w.print("board {s}\n", .{textOf(s.get("board"))});
            for (s.get("rows").?.array.items) |x| {
                const low = x.object.get("low") orelse .null;
                const hz = x.object.get("hz") orelse .null;
                try w.print("{s:<20}{s:<9}", .{ textOf(x.object.get("port")), textOf(x.object.get("part")) });
                if (hz == .integer) try w.print("{d} MHz", .{@as(f64, @floatFromInt(hz.integer)) / 1e6}) else if (low == .bool) try w.print("on at {d} ", .{@intFromBool(!low.bool)}) else try w.writeAll("       ");
                if (hz == .integer or low == .bool) try w.print("  {s:<7}", .{whyName(textOf(x.object.get("why")))}) else try w.writeAll("         ");
                try w.print("  {s}\n", .{textOf(x.object.get("pins"))});
            }
            const digits = s.get("digits").?.array.items;
            if (digits.len > 1) {
                try w.writeAll("digits from left to right:");
                for (digits) |x| try w.print(" {s}", .{textOf(x)});
                try w.print("  ({s})\n", .{whyName(textOf(s.get("digits_why")))});
            }
        },
        .tools => for (o.get("tools").?.array.items) |x| {
            const path = textOf(x.object.get("path"));
            try w.print("{s:<8}{s}\n", .{ textOf(x.object.get("name")), if (path.len == 0) "is not on PATH" else path });
            if (path.len != 0) try w.print("        {s}\n", .{textOf(x.object.get("version"))});
        },
        .do => try w.print("{s}\n", .{std.mem.trimEnd(u8, answer, "\n")}),
        .settings, .theme, .show, .close, .forget, .quit => try w.writeAll("Done\n"),
        else => try w.print("Done, at clock {f}\n", .{Value{ .v = o.get("clock") orelse .null }}),
    }
    return true;
}

/// Of project.Setup.Why
pub fn whyName(name: []const u8) []const u8 {
    const x = std.meta.stringToEnum(project.Setup.Why, name) orelse return name;
    return switch (x) {
        .you => "you",
        .file => "pin file",
        .name => "name",
        .code => "VHDL",
        .guess => "a guess",
        .known => "known board",
        .last => "last time",
        .board => "board",
    };
}

fn runs(mode: []const u8) []const u8 {
    if (std.mem.eql(u8, mode, "gpu")) return "on the graphics card";
    if (std.mem.eql(u8, mode, "compiled")) return "as machine code on the processor";
    return "on the processor, slowly (with Zig on PATH it is much faster)";
}

fn looks(arena: Allocator, w: *std.Io.Writer, o: std.json.ObjectMap) !void {
    if (o.get("leds")) |leds| if (leds == .object and leds.object.count() != 0) {
        try w.writeAll("lights    ");
        var list = leds.object.iterator();
        var any = false;
        while (list.next()) |x| if (x.value_ptr.bool) {
            any = true;
            try w.print("{s} ", .{x.key_ptr.*});
        };
        try w.writeAll(if (any) "\n" else "all dark\n");
    };
    if (o.get("digits")) |digits| if (digits == .object and digits.object.count() != 0) {
        // The first one is on the right.
        var text: std.ArrayList(u8) = .empty;
        const all = digits.object.values();
        for (0..all.len) |i| {
            const s = all[all.len - 1 - i].string;
            if (s.len <= 2) try text.appendSlice(arena, s) else try text.print(arena, "[{s}]", .{s});
        }
        try w.print("digits    {s}\n", .{text.items});
    };
    if (o.get("pressed")) |p| if (p.array.items.len != 0) {
        try w.writeAll("pressed   ");
        for (p.array.items) |x| try w.print("{s} ", .{x.string});
        try w.writeAll("\n");
    };
}

const Value = struct {
    v: std.json.Value,
    pub fn format(x: Value, w: *std.Io.Writer) !void {
        switch (x.v) {
            .null => try w.writeAll("?"),
            .integer => |i| try w.print("{d}", .{i}),
            .float => |f| try w.print("{d}", .{f}),
            .bool => |b| try w.writeAll(if (b) "yes" else "no"),
            .string => |s| try w.writeAll(s),
            .number_string => |s| try w.writeAll(s),
            else => try w.writeAll("?"),
        }
    }
};

fn textOf(v: ?std.json.Value) []const u8 {
    const x = v orelse return "";
    return if (x == .string) x.string else "";
}
fn numberOf(v: ?std.json.Value) f64 {
    return switch (v orelse return 0) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => 0,
    };
}

/// The other direction: a JSON command as a person would have typed it.
pub fn describe(arena: Allocator, json: []const u8) ![]const u8 {
    const v = std.json.parseFromSliceLeaky(std.json.Value, arena, json, .{}) catch return json;
    if (v != .object) return json;
    const o = v.object;
    const name = textOf(o.get("do"));
    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    const until = o.get("until");
    try w.writeAll(if (until != null and until.? != .null) "until" else if (std.mem.eql(u8, name, "save")) "remember" else if (std.mem.eql(u8, name, "load")) "go-back" else if (std.mem.eql(u8, name, "import_board")) "board add" else if (std.mem.eql(u8, name, "new_board")) "board new" else if (std.mem.eql(u8, name, "use_board")) "board use" else if (std.mem.eql(u8, name, "remove_board")) "board remove" else name);
    if (until) |u| if (u == .object) {
        try w.print(" {s}", .{textOf(u.object.get("signal"))});
        if (u.object.get("is")) |is| try w.print("={f}", .{Value{ .v = is }});
    };
    const moment = std.mem.eql(u8, name, "save") or std.mem.eql(u8, name, "load");
    var list = o.iterator();
    while (list.next()) |x| {
        const k = x.key_ptr.*;
        for ([_][]const u8{ "do", "id", "until" }) |skip| {
            if (std.mem.eql(u8, k, skip)) break;
        } else {
            const main_word = for ([_][]const u8{ "name", "paths", "signals", "file", "page", "part", "match", "value" }) |m| {
                if (std.mem.eql(u8, k, m)) break true;
            } else false;
            if (main_word and moment) continue;
            switch (x.value_ptr.*) {
                .null => {},
                .bool => |b| if (b) try w.print(" --{s}", .{k}),
                .array => |a| for (a.items) |y| try w.print(" {f}", .{Short{ .v = y }}),
                else => |y| if (std.mem.eql(u8, k, "ms")) {
                    try w.print("{s} {f}ms", .{ if (std.mem.eql(u8, name, "run")) if (until == null) "" else " --within" else " --for", Value{ .v = y } });
                } else if (main_word or std.mem.eql(u8, k, "clocks")) {
                    if (textOf(y).len != 0 or y != .string) try w.print(" {f}", .{Short{ .v = y }});
                } else try w.print(" --{s} {f}", .{ k, Short{ .v = y } }),
            }
        }
    }
    return out.written();
}

/// Which verb shows the answer of a JSON command.
pub fn verbOf(arena: Allocator, json: []const u8) Verb {
    const v = std.json.parseFromSliceLeaky(std.json.Value, arena, json, .{}) catch return .do;
    if (v != .object) return .do;
    const name = textOf(v.object.get("do"));
    if (std.mem.endsWith(u8, name, "_board")) return .board;
    if (std.mem.eql(u8, name, "save") or std.mem.eql(u8, name, "load")) return .remember;
    return std.meta.stringToEnum(Verb, name) orelse .do;
}

/// A path is long, and only its end says something.
const Short = struct {
    v: std.json.Value,
    pub fn format(x: Short, w: *std.Io.Writer) !void {
        const text = textOf(x.v);
        if (text.len != 0 and text[0] == '/') return w.writeAll(std.fs.path.basename(text));
        if (std.mem.indexOfScalar(u8, text, ' ') != null) return w.print("\"{s}\"", .{text});
        try (Value{ .v = x.v }).format(w);
    }
};

/// Splits a line that was typed.  Quotes at the start keep words together; those inside
/// belong to it, as in JSON.
pub fn split(arena: Allocator, line: []const u8) ![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < line.len) {
        if (line[i] == ' ') {
            i += 1;
            continue;
        }
        var word: std.ArrayList(u8) = .empty;
        var quote: ?u8 = null;
        while (i < line.len and (quote != null or line[i] != ' ')) : (i += 1) {
            const c = line[i];
            if (quote) |q| {
                if (c == q) quote = null else try word.append(arena, c);
            } else if ((c == '\'' or c == '"') and (word.items.len == 0 or word.items[word.items.len - 1] == '=')) quote = c else try word.append(arena, c);
        }
        try list.append(arena, word.items);
    }
    // People type the whole command here too.
    return if (list.items.len != 0 and std.mem.eql(u8, list.items[0], "tishtrya")) list.items[1..] else list.items;
}

test "words become commands" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    var problem: nl.Problem = .{};
    const cases = [_][2][]const u8{
        .{ "press KEY1 --for 0.2s", "{\"do\":\"press\",\"name\":\"KEY1\",\"ms\":200}" },
        .{ "tishtrya run 20ms", "{\"do\":\"run\",\"ms\":20}" },
        .{ "run 3 pictures", "{\"do\":\"run\",\"pictures\":3}" },
        .{ "until \"shot_active\"=1 --within 500", "{\"do\":\"run\",\"clocks\":500,\"until\":{\"signal\":\"shot_active\",\"is\":\"1\"}}" },
        .{ "waves a b --after 9", "{\"do\":\"waves\",\"signals\":[\"a\",\"b\"],\"before\":50,\"after\":9}" },
        .{ "signals ^u_.*state$ --regex", "{\"do\":\"signals\",\"match\":\"^u_.*state$\",\"regex\":true}" },
        .{ "watch a --add --colour red", "{\"do\":\"watch\",\"signals\":[\"a\"],\"add\":true,\"remove\":false,\"colour\":\"red\"}" },
        .{ "board use de0-cv", "{\"do\":\"use_board\",\"name\":\"de0-cv\"}" },
        .{ "settings --updates off", "{\"do\":\"settings\",\"updates\":false,\"automatic\":false}" },
        .{ "settings --agent press", "{\"do\":\"settings\",\"agent_may_press\":true,\"automatic\":false}" },
    };
    for (cases) |c| {
        const steps = try translate(std.testing.io, a, try split(a, c[0]), &problem);
        try std.testing.expectEqual(1, steps.len);
        try std.testing.expectEqualStrings(c[1], steps[0].json);
    }
    for ([_][2][]const u8{
        .{ "press KEY1 --for 200ms", "{\"do\":\"press\",\"name\":\"KEY1\",\"ms\":200}" },
        .{ "until shot=1 --within 500ms", "{\"do\":\"run\",\"ms\":500,\"until\":{\"signal\":\"shot\",\"is\":\"1\"}}" },
        .{ "remember", "{\"do\":\"save\",\"name\":\"window\"}" },
        .{ "open ball.vhd --top ball", "{\"do\":\"open\",\"paths\":[\"/a/ball.vhd\"],\"top\":\"ball\"}" },
    }) |c| try std.testing.expectEqualStrings(c[0], try describe(a, c[1]));
    const play = try translate(std.testing.io, a, try split(a, "play --press B@2s --press A --until x=1"), &problem);
    try std.testing.expectEqual(6, play.len);
    try std.testing.expectEqualStrings("{\"do\":\"press\",\"name\":\"A\"}", play[0].json);
    try std.testing.expectEqualStrings("{\"do\":\"run\",\"ms\":2000}", play[1].json);
    try std.testing.expectError(error.BadNetlist, translate(std.testing.io, a, &.{ "pause", "--slowly", "1" }, &problem));
    try std.testing.expectEqualStrings("pause does not know --slowly", problem.text);
}
