// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! `tishtrya serve`: a program drives the design by sending commands, one JSON
//! object per line, and gets one line back for each.
//!
//! Nothing happens between commands, and time is counted in clocks only.  The same
//! commands therefore always give the same answers, so a file with the commands is
//! a recording of a game.
//!
//! Answers never contain how long something took, for the same reason.
const std = @import("std");
const nl = @import("netlist.zig");
const analysis = @import("analysis.zig");
const digits = @import("digits.zig");
const engine = @import("engine.zig");
const memory = @import("memory.zig");
const board = @import("board.zig");
const png = @import("png.zig");
const screen = @import("screen.zig");
const run = @import("run.zig");
const pieces = @import("pieces.zig");
const Doubt = @import("doubt.zig").Doubt;
const history = @import("history.zig");
const Ahead = @import("ahead.zig").Ahead;
const Regex = @import("regex.zig");
const Allocator = std.mem.Allocator;
pub const Json = std.json.Stringify;

pub const usage =
    \\       tishtrya serve NETLIST.json [options]
    \\
    \\Read commands from stdin, one JSON object per line, and answer each with one
    \\line.  Takes --board, --pins, --clock, --mode, --gpu, --group, --threads and
    \\--piece, as above.
    \\
    \\  {"do":"info"}                          what the design and the board have
    \\  {"do":"run","clocks":50000}            run; or "pictures":N, or both
    \\                                         "ms":N is milliseconds of the board
    \\  {"do":"run","clocks":N,"until":{"signal":S,"is":V}}
    \\                                         stop early; without "is", on a change.  Or
    \\                                         "until":{"any":["a","b"]}: when one changes
    \\  {"do":"press","name":"KEY2"}           hold a button, or switch a switch on
    \\                                         with "ms":N only so long
    \\  {"do":"release","name":"KEY2"}         the opposite
    \\  {"do":"set","name":"INPUT","value":V}  give an input a value
    \\  {"do":"look"}                          lights, digits and pressed buttons
    \\  {"do":"picture","file":"a.png"}        last picture; without "file" as base64
    \\  {"do":"signals","match":"angle"}       names of signals inside the design
    \\  {"do":"signals","match":"^u_cpu.*state$","regex":true}
    \\  {"do":"read","signals":["a","b"]}      their values
    \\  {"do":"waves","signals":["a","b"],"before":N,"after":N}
    \\                                         their values around this clock: a list of
    \\                                         [clock, value] for every change.  null is unknown
    \\  {"do":"memories"}                      inferred memory arrays, in index order
    \\  {"do":"memory","index":I,"address":A,"count":N}
    \\                                         hex words at the current clock (up to 128)
    \\  {"do":"back","clocks":N}               some clocks back.  Not very far: only while
    \\                                         the last states are still in memory
    \\  {"do":"save","name":"x"}               remember everything
    \\  {"do":"load","name":"x"}               go back to it
    \\  {"do":"quit"}
    \\
;

/// Returns null if the arguments are wrong.
pub fn parse(arena: Allocator, args: []const [:0]const u8) !?run.Options {
    const allowed = [_][]const u8{ "--board", "--pins", "--clock", "--mode", "--gpu", "--group", "--threads", "--piece" };
    for (args, 0..) |a, i| if (i % 2 == 0) {
        for (allowed) |x| {
            if (std.mem.eql(u8, a, x)) break;
        } else return null;
    };
    return run.parseOptions(arena, 0, args);
}

/// The fields that each command takes, besides "do" and "id".
const Command = union(enum) {
    info: struct {},
    run: struct { clocks: ?u64 = null, ms: ?f64 = null, pictures: ?u64 = null, until: ?struct { signal: ?[]const u8 = null, any: []const []const u8 = &.{}, is: ?std.json.Value = null } = null },
    press: struct { name: []const u8, ms: ?f64 = null },
    release: struct { name: []const u8, ms: ?f64 = null },
    set: struct { name: []const u8, value: std.json.Value },
    look: struct {},
    picture: struct { file: ?[]const u8 = null },
    signals: struct { match: []const u8 = "", regex: bool = false },
    read: struct { signals: []const []const u8 },
    waves: struct { signals: []const []const u8, before: u32 = 0, after: u32 = 100 },
    memories: struct {},
    memory: memory.Request,
    back: struct { clocks: u64 = 1 },
    save: struct { name: []const u8 },
    load: struct { name: []const u8 },
    quit: struct {},
};

/// Everything that a later command can depend on.
const State = struct {
    values: []u64,
    levels: []u64,
    random_value: u32,
    clock: u64,
    monitor: ?screen.Monitor,
    doubt: []bool,
};

pub const Signal = struct { probe: engine.Engine.Probe, value: []u64 };
/// Clocks times signals of one command.
const most_waves = 1 << 20;

/// Lets somebody watch a long run, and stop it.
pub const Progress = struct {
    context: *anyopaque,
    /// Returns false to stop.
    call: *const fn (*anyopaque) anyerror!bool,
};

pub const Session = struct {
    io: std.Io,
    /// Lives as long as the session.
    arena: Allocator,
    n: *const nl.Netlist,
    r: run.Run,
    clock: u64 = 0,
    monitor: ?screen.Monitor,
    states: std.StringHashMapUnmanaged(State) = .empty,
    probes: std.StringHashMapUnmanaged(Signal) = .empty,
    problem: *nl.Problem,
    doubt: Doubt,
    past: history.History,
    progress: ?Progress = null,
    /// Made when it is needed for the first time.
    many: ?*pieces.Pieces = null,
    /// The same in gpu mode.
    on_gpu: ?*Ahead = null,
    /// The same, for digits that share their wires.
    looker: ?digits.Looker = null,

    fn fail(s: *Session, scratch: Allocator, comptime fmt: []const u8, args: anytype) error{ OutOfMemory, BadNetlist } {
        s.problem.text = try std.fmt.allocPrint(scratch, fmt, args);
        return error.BadNetlist;
    }

    fn execute(s: *Session, scratch: Allocator, command: Command, out: *Json) !void {
        switch (command) {
            .info => try s.writeInfo(out),
            .run => |c| try s.runClocks(scratch, c, out),
            .press => |c| try s.pressFor(scratch, c.name, true, c.ms),
            .release => |c| try s.pressFor(scratch, c.name, false, c.ms),
            .set => |c| {
                const input = s.r.engine.findInput(c.name) orelse return s.fail(scratch, "the design has no input called {s}", .{c.name});
                if (std.mem.indexOfScalar(u32, s.r.clocks, input) != null) return s.fail(scratch, "{s} is the clock; use run", .{c.name});
                const value = toNumber(c.value) orelse return s.fail(scratch, "a value is a whole number, or text like \"0xFF\"", .{});
                const width = s.r.engine.inputs[input].value.width;
                if (width < 64 and value >> @intCast(width) != 0) return s.fail(scratch, "{s} has only {d} bits", .{ c.name, width });
                s.r.levels[input] = value;
                try s.inputChanged();
            },
            .look => try s.look(out),
            .picture => |c| {
                const m = if (s.monitor) |*m| m else return s.fail(scratch, "no screen is connected", .{});
                if (m.pictures == 0) return s.fail(scratch, "no complete picture yet: run 1 picture first", .{});
                try field(out, "picture", m.pictures);
                try field(out, "width", screen.width);
                try field(out, "height", screen.height);
                if (c.file) |path| {
                    try run.savePicture(s.io, scratch, path, m, s.problem);
                    return field(out, "file", path);
                }
                const data = try png.encodeRgb(scratch, m.picture, screen.width, screen.height, 6);
                const encoder = std.base64.standard.Encoder;
                try field(out, "png", encoder.encode(try scratch.alloc(u8, encoder.calcSize(data.len)), data));
            },
            .signals => |c| {
                var why: []const u8 = "";
                var regex: ?Regex = if (c.regex) Regex.init(scratch, c.match, &why) catch |e| return if (e == error.BadRegex) s.fail(scratch, "{s}: {s}", .{ c.match, why }) else e else null;
                try out.objectField("signals");
                try out.beginArray();
                for (s.n.signals) |x| if (if (regex) |*r| r.matches(x.name) else std.ascii.indexOfIgnoreCase(x.name, c.match) != null) {
                    try out.beginObject();
                    try field(out, "name", x.name);
                    try field(out, "bits", x.bits.len);
                    try out.endObject();
                };
                try out.endArray();
            },
            .read => |c| {
                try out.objectField("values");
                try out.beginObject();
                for (c.signals) |name| {
                    const x = try s.find(scratch, name);
                    try out.objectField(name);
                    if (!try s.isKnown(x)) {
                        try out.write(null);
                        continue;
                    }
                    s.r.engine.readProbe(&x.probe, x.value);
                    try writeNumber(out, x.value, x.probe.value.width);
                }
                try out.endObject();
            },
            .waves => |c| try s.writeWaves(scratch, c, out),
            .memories => try field(out, "memories", try memory.describe(scratch, &s.r.engine)),
            .memory => |c| {
                try s.checkMemory(scratch, c);
                try field(out, "memory", try memory.snapshot(scratch, &s.r.engine, s.clock, c));
            },
            .back => |c| try s.back(scratch, c.clocks),
            .save => |c| try s.save(c.name),
            .load => |c| try s.load(scratch, c.name),
            .quit => {},
        }
    }

    pub fn checkMemory(s: *Session, scratch: Allocator, c: memory.Request) !void {
        _ = memory.range(&s.r.engine, c) catch |e| return switch (e) {
            error.NoSuchMemory => s.fail(scratch, "there is no memory with index {d}; list them with memories", .{c.index}),
            error.AddressOutOfRange => s.fail(scratch, "address is outside memory {s}", .{s.r.engine.memories[c.index].name}),
            error.InvalidCount => s.fail(scratch, "request 1 to {d} memory words", .{memory.max_count}),
        };
    }

    pub fn writeInfo(s: *Session, out: *Json) !void {
        const e = &s.r.engine;
        try field(out, "design", s.n.top);
        if (s.r.board) |*b| {
            try field(out, "board", b.name);
            try field(out, "clocks_per_second", b.hz);
            if (b.reset) |p| try field(out, "reset", p.name);
            inline for (.{ "buttons", "switches", "leds", "digits" }) |kind| {
                try out.objectField(kind);
                try out.beginArray();
                for (@field(b, kind)) |*p| try out.write(p.name);
                try out.endArray();
            }
            try field(out, "screen", b.screen != null);
        }
        inline for (.{ "inputs", "outputs" }) |kind| {
            try out.objectField(kind);
            try out.beginArray();
            for (@field(e, kind)) |*p| {
                try out.beginObject();
                try field(out, "name", p.name);
                try field(out, "bits", p.value.width);
                try out.endObject();
            }
            try out.endArray();
        }
    }

    /// Whether the design has the right value of this signal.  If not, tries to find it.
    pub fn isKnown(s: *Session, x: *const Signal) !bool {
        const e = &s.r.engine;
        if (!try s.doubt.concerns(e, &x.probe.value)) return true;
        try s.doubt.resolve(&s.r, s.clock);
        return !try s.doubt.concerns(e, &x.probe.value);
    }

    /// Milliseconds of the board as clocks.
    fn clocksOf(s: *Session, scratch: Allocator, ms: f64) !u64 {
        const b = if (s.r.board) |*b| b else return s.fail(scratch, "without a board there is no time, only clocks", .{});
        if (!(ms >= 0 and ms < 1e9)) return s.fail(scratch, "{d} is no time", .{ms});
        return @intFromFloat(@round(ms * @as(f64, @floatFromInt(b.hz)) / 1000));
    }

    fn runClocks(s: *Session, scratch: Allocator, given: @FieldType(Command, "run"), out: *Json) !void {
        var c = given;
        if (c.ms) |ms| {
            if (c.clocks != null) return s.fail(scratch, "\"clocks\" or \"ms\", not both", .{});
            c.clocks = try s.clocksOf(scratch, ms);
        }
        const screen_on = s.monitor != null;
        if (c.pictures != null and !screen_on) return s.fail(scratch, "no screen is connected, so there are no pictures", .{});
        if (c.clocks == null and (c.pictures == null or c.until != null))
            return s.fail(scratch, "\"clocks\" is needed: how many clocks to run at most", .{});
        const goal = if (c.pictures) |p| s.monitor.?.pictures +| p else null;
        // Without a limit, a design that draws nothing would never come back.
        const limit = s.clock +| (c.clocks orelse (c.pictures.? +| 1) *| (s.r.board.?.hz / 30));
        const Watched = struct { signal: Signal, before: []u64 };
        var watched: std.ArrayList(Watched) = .empty;
        var wanted: ?u64 = null;
        if (c.until) |u| {
            if (u.is) |v| {
                if (u.signal == null or u.any.len != 0) return s.fail(scratch, "\"is\" needs exactly one \"signal\"", .{});
                wanted = toNumber(v) orelse return s.fail(scratch, "\"is\" must be a whole number, or text like \"0xFF\"", .{});
            }
            const names = if (u.signal) |name| try std.mem.concat(scratch, []const u8, &.{ &.{name}, u.any }) else u.any;
            if (names.len == 0) return s.fail(scratch, "until what? {{\"signal\":\"...\"}} or {{\"any\":[\"...\"]}}", .{});
            for (names) |name| {
                const p = (try s.find(scratch, name)).*;
                if (wanted != null and p.probe.value.width > 64) return s.fail(scratch, "{s} has more than 64 bits; leave out \"is\"", .{name});
                if (!try s.isKnown(&p)) {
                    if (u.any.len != 0) continue;
                    return s.fail(scratch, "the value of {s} is not known here, because it does not matter to the design. Run some more clocks first", .{name});
                }
                s.r.engine.readProbe(&p.probe, p.value);
                try watched.append(scratch, .{ .signal = p, .before = try scratch.dupe(u64, p.value) });
            }
        }
        const looks = c.until != null;
        var rounds: u32 = 0;
        var stopped: []const u8 = "clocks";
        while (s.clock < limit) {
            if (goal) |g| if (s.monitor.?.pictures >= g) {
                stopped = "pictures";
                break;
            };
            rounds +%= 1;
            if (s.progress) |p| if ((!looks or rounds % 4096 == 0) and !try p.call(p.context)) {
                stopped = "asked";
                break;
            };
            if (!looks) {
                try s.advance(.{ .limit = limit, .pictures = goal });
                continue;
            }
            // Every clock must be looked at.
            _ = try s.step();
            const found = for (watched.items) |*w| {
                s.r.engine.readProbe(&w.signal.probe, w.signal.value);
                if (if (wanted) |v| w.signal.value[0] == v else !std.mem.eql(u64, w.signal.value, w.before)) break true;
            } else false;
            if (found) {
                stopped = "until";
                break;
            }
        } else if (goal) |g| if (s.monitor.?.pictures >= g) {
            stopped = "pictures";
        };
        try field(out, "stopped", stopped);
        if (s.monitor) |*m| try field(out, "pictures", m.pictures);
    }

    fn pressFor(s: *Session, scratch: Allocator, name: []const u8, on: bool, ms: ?f64) !void {
        try s.press(scratch, name, on);
        const end = s.clock + try s.clocksOf(scratch, ms orelse return);
        while (s.clock < end) {
            try s.advance(.{ .limit = end });
            if (s.progress) |p| if (!try p.call(p.context)) break;
        }
        try s.press(scratch, name, !on);
    }

    fn press(s: *Session, scratch: Allocator, name: []const u8, on: bool) !void {
        const b = if (s.r.board) |*b| b else return s.fail(scratch, "no board is connected; use set", .{});
        const p = b.findControl(name) orelse p: {
            if (b.reset) |*p| if (std.ascii.eqlIgnoreCase(p.name, name)) break :p p;
            return s.fail(scratch, "the board has no button or switch called {s} that the design uses", .{name});
        };
        try s.setPart(p, on);
    }

    pub fn setPart(s: *Session, p: *const board.Part, on: bool) !void {
        const level = &s.r.levels[p.pin.port];
        level.* = (level.* & ~p.pin.mask()) | p.bits(on);
        try s.inputChanged();
    }

    fn inputChanged(s: *Session) !void {
        s.doubt.forget();
        try s.past.changed(&s.r, s.clock);
    }

    /// The signals from clock `from` on.  Lives in `arena`.
    pub fn waves(s: *Session, arena: Allocator, names: []const []const u8, from: u64, clocks: usize) ![]history.Signal {
        const signals = try arena.alloc(history.Signal, names.len);
        const probes = try arena.alloc(engine.Engine.Probe, names.len);
        for (signals, probes, names) |*to, *probe, name| {
            const x = try s.find(arena, name);
            const words: u32 = @intCast(x.value.len);
            // The place of `x` can move when others are added.
            probe.* = x.probe;
            to.* = .{ .width = x.probe.value.width, .words = words };
        }
        try s.past.waves(arena, &s.r, &s.doubt, from, @intCast(clocks), signals, probes);
        return signals;
    }

    fn writeWaves(s: *Session, scratch: Allocator, c: @FieldType(Command, "waves"), out: *Json) !void {
        const from = s.clock -| c.before;
        const clocks = s.clock - from + c.after;
        if (clocks *| c.signals.len > most_waves) return s.fail(scratch, "that is too much at once: at most {d} clocks for so many signals", .{most_waves / c.signals.len});
        const signals = try s.waves(scratch, c.signals, from, clocks);
        try field(out, "from", from);
        try field(out, "to", from + clocks);
        try out.objectField("waves");
        try out.beginObject();
        for (c.signals, signals) |name, *x| {
            try out.objectField(name);
            try out.beginArray();
            for (x.starts, 0..) |start, k| {
                try out.beginArray();
                try out.write(from + start);
                if (x.value(k)) |v| try writeNumber(out, v, x.width) else try out.write(null);
                try out.endArray();
            }
            try out.endArray();
        }
        try out.endObject();
    }

    pub fn back(s: *Session, scratch: Allocator, clocks: u64) !void {
        if (clocks == 0) return;
        const monitor = if (s.monitor) |*m| m else null;
        if (clocks > s.clock or !try s.past.back(&s.r, &s.doubt, s.clock - clocks, monitor))
            return s.fail(scratch, "that is too long ago; the first clock in memory is {d}", .{s.past.oldest() orelse s.clock});
        s.clock -= clocks;
        if (s.many) |p| p.forget();
        if (s.on_gpu) |a| a.forget();
    }

    /// Whether a button is pressed, or a switch on.
    pub fn isSet(s: *const Session, p: *const board.Part) bool {
        return s.r.levels[p.pin.port] & p.pin.mask() == p.bits(true);
    }

    pub fn isLit(s: *const Session, p: *const board.Part) bool {
        return s.r.engine.get(p.pin.port) & p.pin.mask() == p.bits(true);
    }

    /// The lit segments of every digit.  Bit 0 is segment a, bit 7 the point.
    pub fn readDigits(s: *Session, lit: []u8) !void {
        const b = &s.r.board.?;
        if (!digits.share(b)) {
            for (b.digits, lit) |*p, *to| to.* = digits.segments(&s.r, p);
            return;
        }
        if (s.looker == null) s.looker = try .init(s.arena, &s.r);
        s.looker.?.look(&s.r, s.clock, lit);
    }

    pub fn look(s: *Session, out: *Json) !void {
        const b = if (s.r.board) |*b| b else return;
        try out.objectField("leds");
        try out.beginObject();
        for (b.leds) |*p| try field(out, p.name, s.isLit(p));
        try out.endObject();
        try out.objectField("digits");
        try out.beginObject();
        var lit: [64]u8 = undefined;
        try s.readDigits(lit[0..b.digits.len]);
        for (b.digits, lit[0..b.digits.len]) |*p, segments| {
            try out.objectField(p.name);
            var buffer: [8]u8 = undefined;
            try out.write(digitText(segments, &buffer));
        }
        try out.endObject();
        try out.objectField("pressed");
        try out.beginArray();
        for ([_][]const board.Part{ b.buttons, b.switches }) |list| for (list) |*p| {
            if (s.isSet(p)) try out.write(p.name);
        };
        try out.endArray();
    }

    /// A signal inside the design, or a port.
    pub fn find(s: *Session, scratch: Allocator, name: []const u8) !*Signal {
        const lower = try std.ascii.allocLowerString(scratch, name);
        if (s.probes.getPtr(lower)) |x| return x;
        for (s.n.signals) |x| {
            if (!std.ascii.eqlIgnoreCase(x.name, name)) continue;
            const p: Signal = .{
                .probe = try s.r.engine.probe(s.arena, x.bits),
                .value = try s.arena.alloc(u64, @max(1, engine.wordsFor(x.bits.len))),
            };
            try s.probes.put(s.arena, try s.arena.dupe(u8, lower), p);
            return s.probes.getPtr(lower).?;
        }
        return s.fail(scratch, "no signal called {s}; {{\"do\":\"signals\",\"match\":\"...\"}} finds names. Synthesis removes signals that nothing uses", .{name});
    }

    fn remember(s: *Session) !void {
        try s.past.before(&s.r, s.clock, &s.doubt, if (s.monitor) |*m| m else null);
    }

    /// Runs one clock.  Returns true if there is a new picture.
    pub fn step(s: *Session) !bool {
        try s.remember();
        s.doubt.before(&s.r, s.clock);
        const new_picture = try s.r.clock(s.clock, null, if (s.monitor) |*m| m else null);
        s.clock += 1;
        return new_picture;
    }

    /// Runs some clocks, many at once if that helps.  `to` needs no monitor.
    pub fn advance(s: *Session, to: pieces.Goal) !void {
        try s.remember();
        s.doubt.before(&s.r, s.clock);
        if (s.r.gpu != null) {
            if (s.on_gpu == null) s.on_gpu = try .create(s.io, &s.r, s.r.batch, @intCast(s.r.piece), .{ .text = false, .samples = s.monitor != null });
            var goal = to;
            if (s.monitor) |*m| goal.monitor = m;
            s.clock = try s.on_gpu.?.next(&s.r, s.clock, &goal);
            s.doubt.spread();
            return;
        }
        if (s.r.threads < 2) {
            // Not too long, because the window waits for it.
            for (0..1000) |_| {
                if (s.clock >= to.limit) return;
                if (try s.step()) if (to.pictures) |n| if (s.monitor.?.pictures >= n) return;
            }
            return;
        }
        if (s.many == null) s.many = try .create(s.io, &s.r, s.r.threads, s.r.piece);
        var goal = to;
        if (s.monitor) |*m| goal.monitor = m;
        s.clock = try s.many.?.next(&s.r, s.clock, &goal);
        s.doubt.spread();
    }

    pub fn close(s: *Session) void {
        s.past.deinit();
        if (s.many) |p| p.destroy();
        s.many = null;
        if (s.on_gpu) |a| a.destroy();
        s.on_gpu = null;
        if (s.r.gpu) |g| g.close();
        s.r.gpu = null;
    }

    pub fn load(s: *Session, scratch: Allocator, name: []const u8) !void {
        const from = s.states.getPtr(name) orelse return s.fail(scratch, "nothing was saved as {s}", .{name});
        if (s.many) |p| p.forget();
        if (s.on_gpu) |a| a.forget();
        s.r.engine.restore(from.values);
        @memcpy(s.r.levels, from.levels);
        s.r.random_value = from.random_value;
        s.clock = from.clock;
        s.doubt.forget();
        s.past.forget();
        @memcpy(s.doubt.wrong, from.doubt);
        if (s.monitor) |*m| m.copy(&from.monitor.?);
    }

    pub fn save(s: *Session, name: []const u8) !void {
        const to = s.states.getPtr(name) orelse new: {
            const state: State = .{
                .values = try s.arena.alloc(u64, s.r.engine.values.len),
                .levels = try s.arena.alloc(u64, s.r.levels.len),
                .random_value = undefined,
                .clock = undefined,
                .monitor = if (s.monitor != null) try .init(s.arena) else null,
                .doubt = try s.arena.alloc(bool, s.doubt.wrong.len),
            };
            try s.states.put(s.arena, try s.arena.dupe(u8, name), state);
            break :new s.states.getPtr(name).?;
        };
        s.r.engine.save(to.values);
        @memcpy(to.levels, s.r.levels);
        to.random_value = s.r.random_value;
        to.clock = s.clock;
        @memcpy(to.doubt, s.doubt.wrong);
        if (s.monitor) |*m| to.monitor.?.copy(m);
    }
};

/// Makes a design ready for commands.
pub fn open(io: std.Io, arena: Allocator, environ: *const std.process.Environ.Map, n: *const nl.Netlist, a: *const analysis.Analysis, o: *const run.Options, problem: *nl.Problem) !Session {
    var r = try run.load(io, arena, environ, n, a, o, problem);
    // What always holds goes into the levels, so that commands can change it.
    // Only the reset at the start has a time.
    var timed: std.ArrayList(run.Change) = .empty;
    for (r.changes) |c| {
        if (c.first == 0 and c.last == std.math.maxInt(u64)) {
            r.levels[c.input] = (r.levels[c.input] & ~c.mask) | c.value;
            continue;
        }
        try timed.append(arena, c);
        const end = c.last + 1;
        try timed.append(arena, .{ .input = c.input, .mask = c.mask, .value = ~c.value, .first = end, .last = end });
    }
    r.changes = timed.items;
    var used: std.ArrayList(u32) = .empty;
    for (0..r.engine.inputs.len) |i| if (std.mem.indexOfScalar(u32, r.clocks, @intCast(i)) == null) try used.append(arena, @intCast(i));
    r.used = used.items;

    return .{
        .io = io,
        .arena = arena,
        .n = n,
        .r = r,
        .monitor = if (r.board != null and r.board.?.screen != null) try .init(arena) else null,
        .problem = problem,
        .doubt = try .init(arena, &r),
        .past = .init(std.heap.smp_allocator),
    };
}

pub fn serve(io: std.Io, arena: Allocator, environ: *const std.process.Environ.Map, n: *const nl.Netlist, a: *const analysis.Analysis, o: *const run.Options, problem: *nl.Problem) !void {
    var s = try open(io, arena, environ, n, a, o, problem);
    defer s.close();
    const line_buffer = try arena.alloc(u8, 1 << 20);
    var in = std.Io.File.stdin().readerStreaming(io, line_buffer);
    var out_buffer: [1 << 16]u8 = undefined;
    var out = std.Io.File.stdout().writerStreaming(io, &out_buffer);
    var scratch_arena: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
    defer scratch_arena.deinit();
    while (true) {
        _ = scratch_arena.reset(.{ .retain_with_limit = 1 << 24 });
        const line = in.interface.takeDelimiter('\n') catch |e| switch (e) {
            error.StreamTooLong => {
                problem.text = "a command is longer than one million characters";
                return error.BadNetlist;
            },
            error.ReadFailed => return e,
        } orelse return;
        const text = std.mem.trim(u8, line, " \t\r");
        if (text.len == 0) continue;
        const again = try answer(&s, scratch_arena.allocator(), text, &out.interface);
        try out.interface.flush();
        if (!again) return;
    }
}

/// The beginning of an answer; the caller goes on with fields and ends the object.
pub fn begin(out: *std.Io.Writer, id: ?std.json.Value) !Json {
    var json: Json = .{ .writer = out };
    try json.beginObject();
    if (id) |x| try field(&json, "id", x);
    try field(&json, "ok", true);
    return json;
}

pub fn refuse(out: *std.Io.Writer, id: ?std.json.Value, why: []const u8) !void {
    var json: Json = .{ .writer = out };
    try json.beginObject();
    if (id) |x| try field(&json, "id", x);
    try field(&json, "ok", false);
    try field(&json, "error", why);
    try json.endObject();
}

/// Carries out one command and writes one line.  Returns false after "quit".
pub fn answer(s: *Session, scratch: Allocator, text: []const u8, out: *std.Io.Writer) !bool {
    var id: ?std.json.Value = null;
    var line: std.Io.Writer.Allocating = .init(scratch);
    var again = true;
    if (attempt(s, scratch, text, &line.writer, &id, &again)) |_| {
        try out.writeAll(line.written());
    } else |e| {
        const message = switch (e) {
            error.BadNetlist => s.problem.text,
            error.Unstable => "the design never settles: a register keeps triggering itself. Load a saved state to go on",
            else => return e,
        };
        try refuse(out, id, message);
    }
    try out.writeByte('\n');
    return again;
}

fn attempt(s: *Session, scratch: Allocator, text: []const u8, out: *std.Io.Writer, id: *?std.json.Value, again: *bool) !void {
    const command = try understand(s, scratch, text, id);
    var json = try begin(out, id.*);
    try s.execute(scratch, command, &json);
    try field(&json, "clock", s.clock);
    try json.endObject();
    again.* = command != .quit;
}

fn understand(s: *Session, scratch: Allocator, text: []const u8, id: *?std.json.Value) !Command {
    const value = std.json.parseFromSliceLeaky(std.json.Value, scratch, text, .{}) catch |e| {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        return s.fail(scratch, "this is not JSON ({s})", .{@errorName(e)});
    };
    if (value != .object) return s.fail(scratch, "a command is an object, like {{\"do\":\"info\"}}", .{});
    var object = value.object;
    if (object.get("id")) |x| id.* = x;
    const name = switch (object.get("do") orelse .null) {
        .string => |x| x,
        else => return s.fail(scratch, "\"do\" is missing. Commands: " ++ command_names, .{}),
    };
    _ = object.orderedRemove("do");
    _ = object.orderedRemove("id");
    inline for (@typeInfo(Command).@"union".fields) |f| if (std.mem.eql(u8, name, f.name)) {
        const fields = std.json.parseFromValueLeaky(f.type, scratch, .{ .object = object }, .{}) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            return s.fail(scratch, "cannot understand this ({s}). {s} takes: {s}", .{ @errorName(e), name, comptime fieldNames(f.type) });
        };
        return @unionInit(Command, f.name, fields);
    };
    return s.fail(scratch, "there is no command {s}. Commands: " ++ command_names, .{name});
}

const command_names = fieldNames(Command);

fn fieldNames(comptime T: type) []const u8 {
    comptime {
        var text: []const u8 = "";
        for (std.meta.fieldNames(T)) |name| text = text ++ (if (text.len == 0) "" else ", ") ++ name;
        return if (text.len == 0) "nothing else" else text;
    }
}

pub fn field(out: *Json, name: []const u8, value: anytype) !void {
    try out.objectField(name);
    try out.write(value);
}

/// Up to 53 bits is a number.  Many languages would round longer ones, so those
/// are text: "0x..." with every digit.
pub fn writeNumber(out: *Json, words: []const u64, width: u32) !void {
    if (width <= 53) return out.write(words[0]);
    try out.beginWriteRaw();
    try out.writer.writeAll("\"0x");
    var digit = (width + 3) / 4;
    while (digit > 0) {
        digit -= 1;
        try out.writer.writeByte("0123456789ABCDEF"[@intCast(words[digit / 16] >> @intCast(digit % 16 * 4) & 15)]);
    }
    try out.writer.writeByte('"');
    out.endWriteRaw();
}

pub fn toNumber(v: std.json.Value) ?u64 {
    return switch (v) {
        .integer => |x| std.math.cast(u64, x),
        .number_string, .string => |x| std.fmt.parseInt(u64, x, 0) catch null,
        .bool => |x| @intFromBool(x),
        else => null,
    };
}

/// What a person reads on a digit, or the names of the lit segments.  Bit 0 is
/// segment a, bit 7 the point.
pub fn digitText(lit: u8, buffer: *[8]u8) []const u8 {
    const shapes = [_]u8{ 0x3F, 0x06, 0x5B, 0x4F, 0x66, 0x6D, 0x7D, 0x07, 0x7F, 0x6F, 0x77, 0x7C, 0x39, 0x5E, 0x79, 0x71, 0x40, 0x00, 0x73, 0x76, 0x38, 0x3E };
    const point = lit & 0x80 != 0;
    for (shapes, "0123456789AbCdEF- PHLU") |shape, c| if (shape == lit & 0x7F) {
        buffer[0] = c;
        buffer[1] = '.';
        return buffer[0..if (point) 2 else 1];
    };
    var n: usize = 0;
    for ("abcdefg.", 0..) |c, i| if (lit >> @intCast(i) & 1 != 0) {
        buffer[n] = c;
        n += 1;
    };
    return buffer[0..n];
}

test "digits" {
    var buffer: [8]u8 = undefined;
    try std.testing.expectEqualStrings("3", digitText(0x4F, &buffer));
    try std.testing.expectEqualStrings("7.", digitText(0x87, &buffer));
    try std.testing.expectEqualStrings("ad", digitText(0x09, &buffer));
}

/// Also used by the test of player.zig.  q counts up when en is 1.  `next` is only the register's input, so compiled
/// code leaves it old.
pub const test_design =
    \\{"modules":{"top":{"ports":{
    \\"clk":{"direction":"input","bits":[2]},"en":{"direction":"input","bits":[3]},
    \\"q":{"direction":"output","bits":[4,5]}},
    \\"cells":{
    \\"add":{"type":"$add","parameters":{"A_WIDTH":"10","B_WIDTH":"01","Y_WIDTH":"10"},
    \\"port_directions":{"A":"input","B":"input","Y":"output"},"connections":{"A":[4,5],"B":["1"],"Y":[6,7]}},
    \\"reg":{"type":"$dffe","parameters":{"WIDTH":"10","CLK_POLARITY":"1","EN_POLARITY":"1"},
    \\"port_directions":{"CLK":"input","D":"input","EN":"input","Q":"output"},"connections":{"CLK":[2],"D":[6,7],"EN":[3],"Q":[4,5]}}},
    \\"netnames":{"q":{"bits":[4,5]},"next":{"bits":[6,7]},"n12":{"bits":[6,7]}}}}}
;

test "commands" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var problem: nl.Problem = .{};
    const n = try nl.load(arena, test_design, &problem);
    const a = try analysis.analyse(arena, &n, &problem);
    var levels = [_]u64{ 0, 0 };
    var s: Session = .{ .io = std.testing.io, .arena = arena, .n = &n, .monitor = null, .problem = &problem, .doubt = undefined, .past = .init(arena), .r = .{
        .engine = try .init(arena, &n, &a, .changed, &problem),
        .board = null,
        .clocks = &.{0},
        .changes = &.{},
        .random = &.{},
        .outputs = &.{},
        .levels = &levels,
        .used = &.{1},
        .buffer = &.{},
        .skip = 0,
    } };
    s.doubt = try .init(arena, &s.r);
    const cases = [_][2][]const u8{
        .{ "{\"do\":\"signals\"}", "{\"ok\":true,\"signals\":[{\"name\":\"q\",\"bits\":2},{\"name\":\"next\",\"bits\":2}],\"clock\":0}" },
        .{ "{\"do\":\"signals\",\"match\":\"^(Q|x)$\",\"regex\":true}", "{\"ok\":true,\"signals\":[{\"name\":\"q\",\"bits\":2}],\"clock\":0}" },
        .{ "{\"do\":\"signals\",\"match\":\"(q\",\"regex\":true}", "{\"ok\":false,\"error\":\"(q: a ) is missing\"}" },
        .{ "{\"do\":\"set\",\"name\":\"en\",\"value\":1}", "{\"ok\":true,\"clock\":0}" },
        .{ "{\"id\":7,\"do\":\"run\",\"clocks\":2}", "{\"id\":7,\"ok\":true,\"stopped\":\"clocks\",\"clock\":2}" },
        .{ "{\"do\":\"save\",\"name\":\"a\"}", "{\"ok\":true,\"clock\":2}" },
        .{ "{\"do\":\"read\",\"signals\":[\"Q\",\"next\"]}", "{\"ok\":true,\"values\":{\"Q\":2,\"next\":3},\"clock\":2}" },
        .{ "{\"do\":\"run\",\"clocks\":9,\"until\":{\"signal\":\"q\",\"is\":1}}", "{\"ok\":true,\"stopped\":\"until\",\"clock\":5}" },
        .{ "{\"do\":\"load\",\"name\":\"a\"}", "{\"ok\":true,\"clock\":2}" },
        .{ "{\"do\":\"run\",\"clocks\":9,\"until\":{\"signal\":\"q\"}}", "{\"ok\":true,\"stopped\":\"until\",\"clock\":3}" },
        .{ "{\"do\":\"run\",\"clocks\":9,\"until\":{\"any\":[\"next\",\"q\"]}}", "{\"ok\":true,\"stopped\":\"until\",\"clock\":4}" },
        .{ "{\"do\":\"load\",\"name\":\"a\"}", "{\"ok\":true,\"clock\":2}" },
        .{ "{\"do\":\"run\",\"clocks\":1}", "{\"ok\":true,\"stopped\":\"clocks\",\"clock\":3}" },
        .{ "{\"do\":\"load\",\"name\":\"b\"}", "{\"ok\":false,\"error\":\"nothing was saved as b\"}" },
        .{ "{\"id\":\"x\",\"do\":\"set\",\"name\":\"en\",\"value\":2}", "{\"id\":\"x\",\"ok\":false,\"error\":\"en has only 1 bits\"}" },
        .{ "{\"do\":\"save\",\"nam\":\"b\"}", "{\"ok\":false,\"error\":\"cannot understand this (UnknownField). save takes: name\"}" },
        .{ "{\"do\":\"run\",\"clocks\":3}", "{\"ok\":true,\"stopped\":\"clocks\",\"clock\":6}" },
        .{ "{\"do\":\"back\",\"clocks\":2}", "{\"ok\":true,\"clock\":4}" },
        .{ "{\"do\":\"read\",\"signals\":[\"q\"]}", "{\"ok\":true,\"values\":{\"q\":0},\"clock\":4}" },
        .{ "{\"do\":\"waves\",\"signals\":[\"q\",\"next\"],\"before\":1,\"after\":2}", "{\"ok\":true,\"from\":3,\"to\":6,\"waves\":{\"q\":[[3,3],[4,0],[5,1]],\"next\":[[3,0],[4,1],[5,2]]},\"clock\":4}" },
        .{ "{\"do\":\"back\",\"clocks\":9}", "{\"ok\":false,\"error\":\"that is too long ago; the first clock in memory is 2\"}" },
        .{ "hello", "{\"ok\":false,\"error\":\"this is not JSON (SyntaxError)\"}" },
    };
    for (cases) |c| {
        var out: std.Io.Writer.Allocating = .init(arena);
        try std.testing.expect(try answer(&s, arena, c[0], &out.writer));
        try std.testing.expectEqualStrings(c[1], std.mem.trimEnd(u8, out.written(), "\n"));
    }
}
