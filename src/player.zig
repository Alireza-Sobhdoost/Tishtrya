//! Plays a design for a person: runs it on a thread of its own, never faster than
//! the real board, while the window keeps reacting.  It does not know what the
//! window is made with.
//!
//!   window ──► actions (press, pause, save, ...) ──► thread ──► Session (serve.zig)
//!   window ◄── view (picture, lights, speed, ...) ◄── thread
//!
//! The design runs a fixed time ahead of what is shown, and its pictures wait in a
//! queue.  A press takes effect in the design at that distance:
//!
//!        shown now          the design is here
//!   ─────────●═══════════════════●┄┄┄┄►  time of the design
//!            │  ready pictures   │
//!   press ───┘                   └── is seen by the design here
//!
//! So every press shows equally late, and work that takes a moment is not seen.
//!
//! Everything it does is also written down as commands for `tishtrya serve`.  A
//! person can save that recording, and it plays back exactly the same.
const std = @import("std");
const nl = @import("netlist.zig");
const analysis = @import("analysis.zig");
const board = @import("board.zig");
const digits = @import("digits.zig");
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

/// The design is so far ahead of what is shown, in nanoseconds.
const delay = 100_000_000;
/// The design cannot stop at every clock, so it only comes this close: 2 milliseconds.
const close = 500;
/// Moments that can wait to be shown.
const moments = 32;
/// A design without a screen is shown this often, in nanoseconds.
const between = 8_000_000;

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

const Sent = struct { action: Action, time: i96 };

/// What there was to see at one clock.
const Moment = struct {
    clock: u64 = 0,
    pictures: u64 = 0,
    /// Whether `picture` is a new one.
    new: bool = false,
    picture: []u8,
    leds: []bool,
    digits: []u8,
};

/// Decides how fast the design is shown: as fast as the board, or if that is not
/// possible, slower, but always the same.
const Pace = struct {
    hz: f64,
    /// Clocks per second.
    rate: f64,
    /// The clock that is shown now.
    shown: f64,
    last: i96,
    /// Nothing moves until the design is far enough ahead.
    filling: ?i96,
    // Since the last decision: how long the design had nothing to do, and what it did
    // in the other time.
    begun: i96,
    idle: i96 = 0,
    clocks: u64 = 0,
    /// How long nothing moved because the design was late.
    stood: i96 = 0,
    /// Faster again only after so long without trouble.
    patience: i96 = shortest_patience,
    raised: ?i96 = null,
    /// Clocks per second that it really ran when it was too slow.
    limit: ?f64 = null,
    /// Just started.
    new: bool = true,

    const shortest_patience = 1_000_000_000;
    const long = 5_000_000_000;
    const longest_patience = 300_000_000_000;

    fn init(hz: u64, clock: u64, now: i96) Pace {
        const x: f64 = @floatFromInt(hz);
        return .{ .hz = x, .rate = x, .shown = @floatFromInt(clock), .last = now, .filling = now, .begun = now };
    }

    /// After a pause or a jump.
    fn restart(p: *Pace, clock: u64, now: i96) void {
        p.shown = @floatFromInt(clock);
        p.last = now;
        p.filling = now;
        p.forget(now);
    }

    fn forget(p: *Pace, now: i96) void {
        p.begun = now;
        p.idle = 0;
        p.clocks = 0;
        p.stood = 0;
    }

    fn inClocks(p: *const Pace, nanoseconds: i96) f64 {
        return @as(f64, @floatFromInt(nanoseconds)) * p.rate / 1e9;
    }

    /// Where the design should be, when the clock `nanoseconds` ago was shown.
    fn target(p: *const Pace, ago: i96) u64 {
        return @intFromFloat(@max(0, p.shown + p.inClocks(delay - ago)));
    }

    /// Nanoseconds until the design is late.
    fn reserve(p: *const Pace, clock: u64) i96 {
        return @intFromFloat(@max(0, (@as(f64, @floatFromInt(clock)) - p.shown) / p.rate * 1e9));
    }

    /// Moves on what is shown.  The design is at `clock`, and ran `clocks` of them
    /// since the last call, in `worked` nanoseconds.
    fn step(p: *Pace, now: i96, clock: u64, clocks: u64, worked: i96) void {
        const passed = now - p.last;
        p.last = now;
        p.clocks += clocks;
        const there = clock + @as(u64, @intFromFloat(p.hz)) / close >= p.target(0);
        if (p.filling) |since| {
            if (!there and now - since < 1_000_000_000) return;
            p.filling = null;
            p.forget(now);
            // It cannot even fill the queue in time, so it is much too slow.
            if (!there) p.slower(now, @as(f64, @floatFromInt(clock)) - p.shown);
            return;
        }
        // Waiting for the GPU is not idle.
        if (there) p.idle += @max(0, passed - worked);
        const end: f64 = @floatFromInt(clock);
        const next = p.shown + p.inClocks(passed);
        p.shown = @min(next, end);
        if (next > end) p.stood += @intFromFloat((next - end) / p.rate * 1e9);
        const time = now - p.begun;
        // A hiccup is no reason to change the speed.  Standing still for half of the time
        // is, or for a tenth of a longer time.  But at first there is much to learn.
        if (time > 1_000_000_000 and p.stood * 2 > time) return p.slower(now, null);
        if (time > long and !p.new) {
            const nothing_left = p.idle * 20 < time and p.stood * 200 > time;
            if (nothing_left or p.stood * 10 > time) return p.slower(now, null);
        }
        // Faster only if there is much to spare.
        if (time > p.patience and p.rate < p.hz and p.stood * 100 < time and p.idle * 4 > time) {
            // Quickly up to what was too fast before, if anything was.  From there on in
            // small steps.  could() is no help: with results in reserve it is too high,
            // and for a design that hardly runs it is far too low.
            // Nearly nothing to do, so the limit was not a real one.
            if (p.idle * 5 > time * 4) p.limit = null;
            const next_rate = p.rate * if (p.idle * 5 > time * 4) @as(f64, 4) else if (p.idle * 2 > time) @as(f64, 1.8) else 1.1;
            p.rate = @min(p.hz, if (p.limit) |x| @min(next_rate, @max(p.rate * 1.1, x * 0.8)) else next_rate);
            p.raised = now;
            p.forget(now);
        } else if (time > @max(long, p.patience)) {
            p.new = false;
            p.forget(now);
        }
    }

    /// Clocks per second, while the design was working.
    fn could(p: *const Pace, time: i96) f64 {
        return @as(f64, @floatFromInt(p.clocks)) * 1e9 / @as(f64, @floatFromInt(@max(1, time - p.idle)));
    }

    /// `filled`: so many clocks were all it did in a second.
    fn slower(p: *Pace, now: i96, filled: ?f64) void {
        const time = now - p.begun;
        // Not slow but busy with something else, such as getting ready.
        if (filled == null and p.clocks == 0) return p.forget(now);
        const slowest = p.hz / 1000;
        if (p.raised) |x| if (now - x < 2 * @max(long, p.patience)) {
            p.patience = @min(@max(long, 2 * p.patience), longest_patience);
        };
        if (filled) |x| {
            // The first moments say little.
            p.rate = @max(slowest, x * 0.9);
        } else {
            p.limit = p.could(time);
            p.rate = @max(@min(p.rate, slowest), @min(p.rate * 0.95, p.limit.? * 0.85));
            if (!p.new) p.patience = @max(p.patience, long);
        }
        p.forget(now);
    }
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
    actions: std.ArrayList(Sent) = .empty,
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
    /// The last picture that was queued, or null if it must be copied again.
    queued_picture: ?u64 = 0,
    queued: u64 = 0,
    queue: []Moment = &.{},
    first: usize = 0,
    waiting: usize = 0,
    pace: Pace = undefined,
    /// Only for digits that share their wires.
    eyes: ?*digits.Eyes = null,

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
        p.actions.append(p.gpa, .{ .action = action, .time = p.time() }) catch return;
        // The person sees at once that the button moves, only the design is later.
        if (action == .set and p.view.controls.len != 0) p.view.controls[action.set.control] = action.set.on;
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
        defer if (p.eyes) |x| x.destroy();
        const hz: ?u64 = if (p.board) |b| b.hz else null;
        var paused = false;
        p.pace = .init(hz orelse 1, s.clock, p.time());
        // For measuring the speed.
        var measured_time = p.time();
        var measured_clock = s.clock;
        // Set when one clock after the other is slower than the real board.
        var behind = hz == null;
        while (true) {
            // 1. what does the person want?
            var due: u64 = std.math.maxInt(u64);
            while (true) {
                const now = p.time();
                p.lock.lockUncancelable(p.io);
                while (paused and p.waiting == 0 and p.actions.items.len == 0) p.wake.waitUncancelable(p.io, &p.lock);
                const sent: ?Sent = if (p.actions.items.len != 0) p.actions.items[0] else null;
                p.lock.unlock(p.io);
                const x = sent orelse break;
                if (!paused and hz != null) if (p.dueAt(x, now, hz.?)) |clock| if (s.clock < clock) {
                    due = clock;
                    break;
                };
                p.lock.lockUncancelable(p.io);
                _ = p.actions.orderedRemove(0);
                p.lock.unlock(p.io);
                const a = x.action;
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
                if (a == .load or (was_paused and !paused)) {
                    p.pace.restart(s.clock, p.time());
                    measured_time = p.time();
                    measured_clock = s.clock;
                }
                // Nothing more will come, so it must be right.
                if (paused and !was_paused) try p.keepExactly();
                if (a == .load) try p.keepExactly() else if (a == .set) p.keep();
                p.lock.lockUncancelable(p.io);
                p.view.paused = paused;
                p.lock.unlock(p.io);
                if (a == .load) p.showNow();
                p.notify(p);
            }

            // 2. run for a few milliseconds
            const begin = p.time();
            var now = begin;
            const from = s.clock;
            // No whole piece fits before the real board gets there.
            var waits = paused;
            while (!waits and now - begin < 4_000_000) {
                const limit = if (hz) |x| @min(due +| x / close, p.pace.target(0)) else std.math.maxInt(u64);
                if (s.clock >= limit or p.waiting == p.queue.len) {
                    waits = true;
                    break;
                }
                const pictures = if (s.monitor) |*m| m.pictures else 0;
                const before = s.clock;
                try s.advance(.{
                    .limit = limit,
                    .exact = false,
                    .hurry = behind,
                    .reserve = if (hz == null) 0 else p.pace.reserve(s.clock),
                    .pictures = if (p.to_next_picture) pictures + 1 else null,
                });
                now = p.time();
                waits = s.clock == before;
                const new_picture = if (s.monitor) |*m| m.pictures != pictures else false;
                if (new_picture or s.clock - p.queued >= (hz orelse 0) / (std.time.ns_per_s / between)) {
                    if (new_picture and p.to_next_picture) try p.keepExactly() else p.keep();
                }
                if (new_picture and p.to_next_picture) {
                    p.to_next_picture = false;
                    paused = true;
                    p.lock.lockUncancelable(p.io);
                    p.view.paused = true;
                    p.lock.unlock(p.io);
                    waits = true;
                }
                if (new_picture) break;
            }

            // 3. show what is due
            if (hz == null) {
                p.pace.shown = @floatFromInt(s.clock);
            } else if (!paused) {
                p.pace.step(now, s.clock, s.clock - from, now - begin);
                if (p.pace.filling == null and p.pace.reserve(s.clock) < delay / 2) behind = true;
            } else {
                // The last moments before the pause are still shown.
                p.pace.shown = @min(@as(f64, @floatFromInt(s.clock)), p.pace.shown + p.pace.inClocks(now - p.pace.last));
                p.pace.last = now;
                if (p.waiting == 0) p.pace.shown = @floatFromInt(s.clock);
            }
            var speed: ?f64 = null;
            const shown: u64 = @intFromFloat(p.pace.shown);
            if (now - measured_time > 500_000_000) {
                speed = @as(f64, @floatFromInt(shown -| measured_clock)) * 1e9 / @as(f64, @floatFromInt(now - measured_time));
                measured_time = now;
                measured_clock = shown;
            }
            p.show(shown, if (paused) null else speed);
            if (waits) p.io.sleep(.fromMilliseconds(1), .awake) catch {};
        }
    }

    /// When the design should see an action, or null if at once.
    fn dueAt(p: *const Player, sent: Sent, now: i96, hz: u64) ?u64 {
        const x = switch (sent.action) {
            .set => |x| x,
            else => return null,
        };
        const clock = p.pace.target(now - sent.time) -| hz / close;
        // A quick click can be shorter than one step of a slow design, and a real press
        // is never that short.  So every change lasts at least a millisecond of the
        // board's time, and everything after it waits.
        return if (p.changed[x.control] == 0) clock else @max(clock, p.changed[x.control] + hz / 1000);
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
        if (p.board) |b| if (digits.share(b)) {
            p.eyes = try .create(p.io, arena, &p.session.r);
        };
        try p.keepExactly();
        p.showNow();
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
        p.queue = try arena.alloc(Moment, moments);
        for (p.queue) |*m| m.* = .{
            .picture = try arena.alloc(u8, view.picture.len),
            .leds = try arena.alloc(bool, view.leds.len),
            .digits = try arena.alloc(u8, view.digits.len),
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
                p.queued_picture = null;
                p.waiting = 0;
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

    /// The same as keep(), but waits for digits that share their wires.
    fn keepExactly(p: *Player) !void {
        const x = p.eyes orelse return p.keep();
        const lit = try p.gpa.alloc(u8, p.board.?.digits.len);
        defer p.gpa.free(lit);
        try p.session.readDigits(lit);
        x.replace(lit);
        p.keep();
    }

    /// Puts what there is to see now at the end of the queue.
    fn keep(p: *Player) void {
        const s = &p.session;
        if (p.waiting == p.queue.len) return;
        const m = &p.queue[(p.first + p.waiting) % p.queue.len];
        p.waiting += 1;
        p.queued = s.clock;
        m.clock = s.clock;
        m.new = false;
        if (p.board) |b| {
            for (b.leds, m.leds) |*part, *on| on.* = s.isLit(part);
            if (p.eyes) |x| {
                x.glance(&s.r, s.clock, m.digits);
            } else for (b.digits, m.digits) |*part, *lit| lit.* = digits.segments(&s.r, part);
        }
        if (s.monitor) |*x| if (x.pictures != p.queued_picture) {
            p.queued_picture = x.pictures;
            m.new = true;
            m.pictures = x.pictures;
            @memcpy(m.picture, x.picture);
        };
    }

    /// Takes everything up to this clock out of the queue, and shows it.
    fn show(p: *Player, clock: u64, speed: ?f64) void {
        var changed = speed != null;
        {
            p.lock.lockUncancelable(p.io);
            defer p.lock.unlock(p.io);
            const v = &p.view;
            v.clock = clock;
            if (speed) |x| v.speed = x;
            while (p.waiting != 0 and p.queue[p.first].clock <= clock) {
                const m = &p.queue[p.first];
                @memcpy(v.leds, m.leds);
                @memcpy(v.digits, m.digits);
                if (m.new) {
                    v.pictures = m.pictures;
                    v.picture_version += 1;
                    std.mem.swap([]u8, &v.picture, &m.picture);
                }
                p.first = (p.first + 1) % p.queue.len;
                p.waiting -= 1;
                changed = true;
                // One picture after the other, even if two are due.
                if (m.new) break;
            }
        }
        if (changed) p.notify(p);
    }

    /// After a jump.
    fn showNow(p: *Player) void {
        const s = &p.session;
        p.lock.lockUncancelable(p.io);
        for (p.controls, p.view.controls) |part, *on| on.* = s.isSet(part);
        p.lock.unlock(p.io);
        p.show(s.clock, null);
    }

    fn time(p: *Player) i96 {
        return std.Io.Clock.awake.now(p.io).toNanoseconds();
    }
};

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
    p.pace = .init(b.hz, 0, 0);
    while (s.clock < p.dueAt(.{ .action = release, .time = 0 }, delay, b.hz).?) _ = try s.step();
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

test "one constant speed, also for a design that is too slow" {
    const hz = 50_000_000;
    // Clocks per second that the design can do, and what is shown in the end.
    for ([_]struct { f64, f64, f64 }{ .{ 80e6, hz, hz }, .{ 35e6, 24e6, 35e6 }, .{ 20e6, 14e6, 20e6 }, .{ 1e6, 0.7e6, 1e6 } }) |case| {
        const can, const least, const most = case;
        var pace: Pace = .init(hz, 0, 0);
        var clock: f64 = 0;
        var now: i96 = 0;
        var changes: u32 = 0;
        const step = 2_000_000;
        while (now < 120_000_000_000) {
            now += step;
            const before = clock;
            clock = @min(clock + can * step / 1e9, @max(clock, @as(f64, @floatFromInt(pace.target(0)))));
            const rate = pace.rate;
            pace.step(now, @intFromFloat(clock), @intFromFloat(clock - before), @intFromFloat((clock - before) / can * 1e9));
            // The first minute is for finding the speed.
            if (now > 60_000_000_000 and rate != pace.rate) changes += 1;
        }
        try std.testing.expect(pace.rate >= least and pace.rate <= most);
        try std.testing.expectEqual(@as(u32, 0), changes);
    }
}

test "a design that does nothing at first still gets to the speed of the board" {
    const hz = 50_000_000;
    var pace: Pace = .init(hz, 0, 0);
    var clock: u64 = 0;
    var now: i96 = 0;
    while (now < 12_000_000_000) {
        now += 2_000_000;
        const before = clock;
        if (now > 3_000_000_000) clock = @max(clock, @min(clock + 160_000, pace.target(0)));
        pace.step(now, clock, clock - before, if (now > 3_000_000_000) @intCast((clock - before) * 12) else 2_000_000);
    }
    try std.testing.expectEqual(@as(f64, hz), pace.rate);
}

test "a hiccup does not change the speed" {
    const hz = 50_000_000;
    var pace: Pace = .init(hz, 0, 0);
    var clock: u64 = 0;
    var now: i96 = 0;
    while (now < 30_000_000_000) {
        now += 2_000_000;
        // Every 6 seconds nothing is ready for 200 milliseconds.
        const before = clock;
        if (@mod(now, 6_000_000_000) > 200_000_000) clock = @max(clock, @min(clock + 160_000, pace.target(0)));
        pace.step(now, clock, clock - before, @intCast((clock - before) * 12));
        try std.testing.expectEqual(@as(f64, hz), pace.rate);
    }
}
