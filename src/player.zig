//! Plays a design for a person: runs it on a thread of its own, never faster than
//! the real board, while the window keeps reacting.  It does not know what the
//! window is made with.
//!
//!   window ──► actions (press, pause, save, ...) ──► thread ──► Session (serve.zig)
//!   window ◄── view (picture, lights, speed, ...) ◄── thread
//!
//! Everything it does is also written down as commands for `tishtrya serve`.  A
//! person can save that recording, and it plays back exactly the same.
const std = @import("std");
const nl = @import("netlist.zig");
const analysis = @import("analysis.zig");
const board = @import("board.zig");
const run = @import("run.zig");
const screen = @import("screen.zig");
const serve = @import("serve.zig");
const Allocator = std.mem.Allocator;

pub const Action = union(enum) {
    /// A button or switch, by its place in Player.controls.
    set: struct { control: usize, on: bool },
    pause: bool,
    /// Runs until there is a new picture, then pauses.
    next_picture,
    save,
    load,
    write_picture,
    write_recording,
    quit,
};

/// What there is to see.  Belongs to whoever holds the lock.
pub const View = struct {
    phase: enum { loading, ready, failed } = .loading,
    /// What went wrong, or what was just done.
    message: []const u8 = "",
    message_number: u64 = 0,
    paused: bool = false,
    saved: bool = false,
    clock: u64 = 0,
    /// Clocks per second, lately.
    speed: f64 = 0,
    pictures: u64 = 0,
    /// Changes with every new content of `picture`, also after going back.
    picture_version: u64 = 0,
    /// RGB, 640 x 480.  Empty without a screen.
    picture: []u8 = &.{},
    leds: []bool = &.{},
    digits: []u8 = &.{},
    controls: []bool = &.{},
};

pub const Player = struct {
    io: std.Io,
    gpa: Allocator,
    environ: *const std.process.Environ.Map,
    /// Everything that lives as long as the player.
    arena: std.heap.ArenaAllocator,
    path: []const u8,
    options: *const run.Options,
    /// Called from the player's thread when there is something new to see.
    notify: *const fn (*Player) void,

    thread: ?std.Thread = null,
    lock: std.Io.Mutex = .init,
    wake: std.Io.Condition = .init,
    actions: std.ArrayList(Action) = .empty,
    view: View = .{},

    // From here on: not changed any more once the phase is `ready`.
    design: []const u8 = "",
    board: ?*const board.Board = null,
    /// Buttons, then switches, then the reset.
    controls: []const *const board.Part = &.{},

    // From here on: only for the thread.
    session: serve.Session = undefined,
    recording: std.Io.Writer.Allocating,
    /// Clock up to which the recording goes.
    recorded: u64 = 0,
    /// When each control last changed.
    changed: []u64 = &.{},
    to_next_picture: bool = false,
    /// The picture in the view, or null if it must be copied again.
    shown_picture: ?u64 = 0,

    pub fn init(io: std.Io, gpa: Allocator, environ: *const std.process.Environ.Map, path: []const u8, options: *const run.Options, notify: *const fn (*Player) void) Player {
        return .{
            .io = io,
            .gpa = gpa,
            .environ = environ,
            .arena = .init(gpa),
            .path = path,
            .options = options,
            .notify = notify,
            .recording = .init(gpa),
        };
    }

    pub fn start(p: *Player) !void {
        p.thread = try std.Thread.spawn(.{}, main, .{p});
    }

    pub fn deinit(p: *Player) void {
        if (p.thread) |t| {
            p.send(.quit);
            t.join();
        }
        p.actions.deinit(p.gpa);
        p.recording.deinit();
        p.arena.deinit();
    }

    /// From the window.
    pub fn send(p: *Player, action: Action) void {
        p.lock.lockUncancelable(p.io);
        defer p.lock.unlock(p.io);
        // Without memory for eight bytes, the window has other problems.
        p.actions.append(p.gpa, action) catch return;
        p.wake.signal(p.io);
    }

    // The rest runs on the thread.

    fn main(p: *Player) void {
        var problem: nl.Problem = .{};
        p.play(&problem) catch |e| {
            const text = switch (e) {
                error.BadNetlist => problem.text,
                error.Unstable => "the design never settles: a register keeps triggering itself",
                else => @errorName(e),
            };
            p.lock.lockUncancelable(p.io);
            p.view.phase = .failed;
            p.view.message = text;
            p.lock.unlock(p.io);
            p.notify(p);
        };
    }

    fn play(p: *Player, problem: *nl.Problem) !void {
        try p.open(problem);
        const s = &p.session;
        defer s.close();
        const hz: u64 = if (p.board) |b| b.hz else std.math.maxInt(u64);
        var paused = false;
        // For the speed limit: at `start_time`, the design was at `start_clock`.
        var start_time = p.time();
        var start_clock = s.clock;
        // For measuring the speed.
        var measured_time = start_time;
        var measured_clock = s.clock;
        var shown = start_time;
        // Set when one clock after the other is slower than the real board.
        var behind = false;
        while (true) {
            // 1. what does the person want?
            while (true) {
                p.lock.lockUncancelable(p.io);
                while (paused and p.actions.items.len == 0) p.wake.waitUncancelable(p.io, &p.lock);
                const action = if (p.actions.items.len != 0 and (paused or !p.tooSoon(p.actions.items[0], hz))) p.actions.orderedRemove(0) else null;
                p.lock.unlock(p.io);
                const a = action orelse break;
                if (a == .quit) return;
                const was_paused = paused;
                switch (a) {
                    .pause => |on| paused = on,
                    .next_picture => if (s.monitor != null) {
                        p.to_next_picture = true;
                        paused = false;
                    },
                    else => try p.act(a),
                }
                if (a == .pause) p.to_next_picture = false;
                if (was_paused != paused or a == .load) {
                    start_time = p.time();
                    start_clock = s.clock;
                    measured_time = start_time;
                    measured_clock = s.clock;
                }
                p.show(null, paused);
            }

            // 2. run for a few milliseconds
            const begin = p.time();
            var now = begin;
            var new_picture = false;
            // No whole piece fits before the real board gets there.
            var waits = false;
            const allowed = start_clock +| clocksIn(now - start_time + 8_000_000, hz);
            while (s.clock < allowed and now - begin < 4_000_000 and !new_picture) {
                const pictures = if (s.monitor) |*m| m.pictures else 0;
                const before = s.clock;
                try s.advance(.{
                    .limit = allowed,
                    .exact = false,
                    .hurry = behind,
                    .pictures = if (p.to_next_picture) pictures + 1 else null,
                });
                if (s.monitor) |*m| new_picture = m.pictures != pictures;
                now = p.time();
                if (s.clock == before) {
                    waits = true;
                    break;
                }
            }
            if (waits or s.clock >= allowed) {
                p.io.sleep(.fromMilliseconds(2), .awake) catch {};
            } else if (now - start_time > 200_000_000 and s.clock -| start_clock < clocksIn(now - start_time - 100_000_000, hz)) {
                // Too slow for the real speed: do not try to catch up later.
                behind = true;
                start_time = now;
                start_clock = s.clock;
            }

            // 3. show it
            if (new_picture and p.to_next_picture) {
                p.to_next_picture = false;
                paused = true;
            }
            var speed: ?f64 = null;
            if (now - measured_time > 500_000_000) {
                speed = @as(f64, @floatFromInt(s.clock - measured_clock)) * 1e9 / @as(f64, @floatFromInt(now - measured_time));
                measured_time = now;
                measured_clock = s.clock;
            }
            if (new_picture or speed != null or paused or now - shown > 33_000_000) {
                shown = now;
                p.show(speed, paused);
            }
        }
    }

    fn open(p: *Player, problem: *nl.Problem) !void {
        const arena = p.arena.allocator();
        const text = std.Io.Dir.cwd().readFileAlloc(p.io, p.path, arena, .limited(1 << 32)) catch |e| {
            problem.text = try std.fmt.allocPrint(arena, "cannot read {s}: {s}", .{ p.path, @errorName(e) });
            return error.BadNetlist;
        };
        const n = try arena.create(nl.Netlist);
        n.* = try nl.load(arena, text, problem);
        const a = try analysis.analyse(arena, n, problem);
        p.session = try serve.open(p.io, arena, p.environ, n, &a, p.options, problem);
        try p.connect(n.top);
        p.show(null, false);
    }

    fn connect(p: *Player, design: []const u8) !void {
        const arena = p.arena.allocator();
        var controls: std.ArrayList(*const board.Part) = .empty;
        const b: ?*const board.Board = if (p.session.r.board) |*x| x else null;
        if (b) |x| {
            for (x.buttons) |*part| try controls.append(arena, part);
            for (x.switches) |*part| try controls.append(arena, part);
            if (x.reset) |*part| try controls.append(arena, part);
        }
        p.changed = try arena.alloc(u64, controls.items.len);
        @memset(p.changed, 0);
        const view: View = .{
            .phase = .ready,
            .picture = if (p.session.monitor != null) try arena.alloc(u8, screen.width * screen.height * 3) else &.{},
            .leds = try arena.alloc(bool, if (b) |x| x.leds.len else 0),
            .digits = try arena.alloc(u8, if (b) |x| x.digits.len else 0),
            .controls = try arena.alloc(bool, controls.items.len),
        };
        @memset(view.picture, 0);
        @memset(view.leds, false);
        @memset(view.digits, 0);
        @memset(view.controls, false);
        p.lock.lockUncancelable(p.io);
        defer p.lock.unlock(p.io);
        p.design = design;
        p.board = b;
        p.controls = controls.items;
        p.view = view;
    }

    /// A quick click can be shorter than one step of a slow design, and a real press is
    /// never that short.  So every change lasts at least a millisecond of the board's
    /// time, and everything after it waits.
    fn tooSoon(p: *const Player, action: Action, hz: u64) bool {
        const x = switch (action) {
            .set => |x| x,
            else => return false,
        };
        return p.changed[x.control] != 0 and p.session.clock < p.changed[x.control] + hz / 1000;
    }

    fn act(p: *Player, action: Action) !void {
        const s = &p.session;
        const name = "window";
        switch (action) {
            .set => |x| {
                p.changed[x.control] = s.clock;
                const part = p.controls[x.control];
                s.setPart(part, x.on);
                try p.record("{{\"do\":\"{s}\",\"name\":{f}}}\n", .{ if (x.on) "press" else "release", std.json.fmt(part.name, .{}) });
            },
            .save => {
                try s.save(name);
                try p.record("{{\"do\":\"save\",\"name\":\"" ++ name ++ "\"}}\n", .{});
                p.lock.lockUncancelable(p.io);
                p.view.saved = true;
                p.lock.unlock(p.io);
                try p.say("Saved this point, at clock {d}", .{s.clock});
            },
            .load => {
                if (s.states.count() == 0) return p.say("Nothing is saved yet", .{});
                try p.record("{{\"do\":\"load\",\"name\":\"" ++ name ++ "\"}}\n", .{});
                try s.load(p.arena.allocator(), name);
                p.recorded = s.clock;
                p.shown_picture = null;
                @memset(p.changed, 0);
                try p.say("Went back to clock {d}", .{s.clock});
            },
            .write_picture => {
                const m = if (s.monitor) |*m| m else return;
                if (m.pictures == 0) return p.say("There is no complete picture yet", .{});
                const path = try std.fmt.allocPrint(p.arena.allocator(), "picture-{d}.png", .{s.clock});
                run.savePicture(p.io, p.arena.allocator(), path, m, s.problem) catch return p.say("{s}", .{s.problem.text});
                try p.say("Saved {s}", .{path});
            },
            .write_recording => {
                try p.record("", .{});
                const path = try std.fmt.allocPrint(p.arena.allocator(), "recording-{d}.jsonl", .{s.clock});
                std.Io.Dir.cwd().writeFile(p.io, .{ .sub_path = path, .data = p.recording.written() }) catch |e|
                    return p.say("Cannot write {s}: {s}", .{ path, @errorName(e) });
                try p.say("Saved {s}. Play it with: tishtrya serve", .{path});
            },
            .pause, .next_picture, .quit => unreachable,
        }
    }

    /// Writes a command down, after the clocks that ran before it.
    fn record(p: *Player, comptime fmt: []const u8, args: anytype) !void {
        const w = &p.recording.writer;
        if (p.session.clock != p.recorded) try w.print("{{\"do\":\"run\",\"clocks\":{d}}}\n", .{p.session.clock - p.recorded});
        p.recorded = p.session.clock;
        try w.print(fmt, args);
    }

    fn say(p: *Player, comptime fmt: []const u8, args: anytype) !void {
        const text = try std.fmt.allocPrint(p.arena.allocator(), fmt, args);
        p.lock.lockUncancelable(p.io);
        p.view.message = text;
        p.view.message_number += 1;
        p.lock.unlock(p.io);
    }

    fn show(p: *Player, speed: ?f64, paused: bool) void {
        const s = &p.session;
        {
            p.lock.lockUncancelable(p.io);
            defer p.lock.unlock(p.io);
            const v = &p.view;
            v.clock = s.clock;
            v.paused = paused;
            if (speed) |x| v.speed = x;
            if (p.board) |b| {
                for (b.leds, v.leds) |*part, *on| on.* = s.isLit(part);
                for (b.digits, v.digits) |*part, *lit| lit.* = s.segments(part);
                for (p.controls, v.controls) |part, *on| on.* = s.isSet(part);
            }
            if (s.monitor) |*m| if (m.pictures != p.shown_picture) {
                p.shown_picture = m.pictures;
                v.pictures = m.pictures;
                v.picture_version += 1;
                @memcpy(v.picture, m.picture);
            };
        }
        p.notify(p);
    }

    fn time(p: *Player) i96 {
        return std.Io.Clock.awake.now(p.io).toNanoseconds();
    }
};

fn clocksIn(nanoseconds: i96, hz: u64) u64 {
    return std.math.lossyCast(u64, @divTrunc(@as(i128, nanoseconds) * hz, std.time.ns_per_s));
}

fn ignore(_: *Player) void {}

test "a recording plays back exactly the same" {
    var problem: nl.Problem = .{};
    var environ: std.process.Environ.Map = .init(std.testing.allocator);
    defer environ.deinit();
    var names = [_][]const u8{"clk"};
    const o: run.Options = .{ .clocks = 0, .clock_names = .fromOwnedSlice(&names) };
    var p: Player = .init(std.testing.io, std.testing.allocator, &environ, "", &o, ignore);
    defer p.deinit();
    const arena = p.arena.allocator();
    const n = try nl.load(arena, serve.test_design, &problem);
    const a = try analysis.analyse(arena, &n, &problem);
    p.session = try serve.open(std.testing.io, arena, &environ, &n, &a, &o, &problem);
    const button: board.Part = .{ .name = "GO", .pin = .{ .port = 1, .shift = 0, .width = 1 }, .active = .high };
    const b: board.Board = .{
        .name = "test",
        .clocks = &.{0},
        .hz = 10_000,
        .reset = null,
        .reset_clocks = 0,
        .buttons = &.{button},
        .switches = &.{},
        .leds = &.{},
        .digits = &.{},
        .screen = null,
        .missing = &.{},
        .unused = &.{},
    };
    p.session.r.board = b;
    try p.connect(n.top);
    const s = &p.session;
    for (0..5) |_| _ = try s.step();
    try p.act(.{ .set = .{ .control = 0, .on = true } });
    // Released at once, but it must last one millisecond: 10 clocks.
    const release: Action = .{ .set = .{ .control = 0, .on = false } };
    while (p.tooSoon(release, b.hz)) _ = try s.step();
    try p.act(release);
    try std.testing.expectEqual(15, s.clock);
    try std.testing.expectEqual(10 % 4, s.r.engine.get(0));
    try p.act(.save);
    try p.act(.{ .set = .{ .control = 0, .on = true } });
    for (0..7) |_| _ = try s.step();
    try p.act(.load);
    try p.act(.{ .set = .{ .control = 0, .on = true } });
    _ = try s.step();
    try p.record("", .{});
    try std.testing.expectEqual(3, s.r.engine.get(0));

    var again = try serve.open(std.testing.io, arena, &environ, &n, &a, &o, &problem);
    again.r.board = b;
    var lines = std.mem.tokenizeScalar(u8, p.recording.written(), '\n');
    while (lines.next()) |line| {
        var out: std.Io.Writer.Allocating = .init(arena);
        _ = try serve.answer(&again, arena, line, &out.writer);
        try std.testing.expect(std.mem.indexOf(u8, out.written(), "\"ok\":true") != null);
    }
    try std.testing.expectEqual(s.clock, again.clock);
    try std.testing.expectEqualSlices(u64, s.r.engine.values, again.r.engine.values);
}
