// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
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
//!
//! Commands of `tishtrya serve` work here too, while the design plays.  They come from
//! the command line, from agents and from the window itself (see host.zig).  Those that
//! need the design to stand still, such as run and back, pause it first.
const std = @import("std");
const nl = @import("netlist.zig");
const advice = @import("advice.zig");
const analysis = @import("analysis.zig");
const board = @import("board.zig");
const digits = @import("digits.zig");
const history = @import("history.zig");
const memory = @import("memory.zig");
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
    memory_visible: bool,
    command: *Request,
    quit,
};

/// A command from elsewhere.  Belongs to the player until `done`.
pub const Request = struct {
    text: []const u8,
    /// One line, as from `tishtrya serve`.
    answer: std.Io.Writer.Allocating,
    done: std.Io.Event = .unset,
    /// If nobody waits, the player frees it.
    alone: bool = false,

    fn finish(q: *Request, io: std.Io) void {
        if (!q.alone) return q.done.set(io);
        const gpa = q.answer.allocator;
        q.answer.deinit();
        gpa.free(q.text);
        gpa.destroy(q);
    }
};

/// The colours of waves.  The window decides how each one looks in its two themes.
pub const Colour = enum { turquoise, blue, green, orange, red, pink, purple, grey };

/// A signal that is shown as waves.
pub const Watched = struct { name: []const u8, colour: Colour };

/// The part of the design that a signal is in: u_cpu.u_alu for u_cpu.u_alu.sum.
pub fn partOf(name: []const u8) []const u8 {
    return name[0 .. std.mem.lastIndexOfScalar(u8, name, '.') orelse 0];
}

/// Signals of one part look alike, those of different parts do not, as long as there are
/// colours.  The design itself is always turquoise.
fn colourFor(watched: []const Watched, name: []const u8) Colour {
    const part = partOf(name);
    if (part.len == 0) return .turquoise;
    var used: std.EnumArray(Colour, u32) = .initFill(0);
    for (watched) |*x| {
        const other = partOf(x.name);
        if (std.ascii.eqlIgnoreCase(other, part)) return x.colour;
        used.getPtr(x.colour).* += 1;
    }
    var best: Colour = .blue;
    for (std.enums.values(Colour)[1..]) |c| if (used.get(c) < used.get(best)) {
        best = c;
    };
    return best;
}

/// Signals around the clock where the design stands.
pub const Trace = struct {
    arena: std.heap.ArenaAllocator,
    from: u64 = 0,
    names: []const []const u8 = &.{},
    colours: []const Colour = &.{},
    signals: []const history.Signal = &.{},

    pub fn clocks(t: *const Trace) usize {
        return if (t.signals.len == 0) 0 else t.signals[0].length;
    }
};

/// The design is so far ahead of what is shown, in nanoseconds.
const delay = 100_000_000;
/// The design cannot stop at every clock, so it only comes this close: 2 milliseconds.
const close = 500;
/// Clocks of a trace, if the window does not want more.
pub const usual_span = 20_000;
/// The most that the window can ask for.
pub const most_span = 1 << 18;
/// Moments that can wait to be shown.
const moments = 32;
/// A design without a screen is shown this often, in nanoseconds.
const between = 8_000_000;

pub const MemoryInfo = memory.Info;
pub const MemoryPage = memory.Page;
pub const memory_page_words = memory.usual_count;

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
    /// The pixel that is drawn at this clock, if the design stands still.
    position: ?[2]u32 = null,
    /// What the ports have now, by their number in the engine.
    inputs: []u64 = &.{},
    outputs: []u64 = &.{},
    /// Changes with every new `trace`, and every new list of names in it.
    trace_version: u64 = 0,
    trace: ?*const Trace = null,
    /// What the trace shows, also while the design runs and there is none.
    watched: []const Watched = &.{},
    memories: []const MemoryInfo = &.{},
    /// Storage belongs to the player. Copy the page before releasing the lock.
    memory: ?MemoryPage = null,
};

const Sent = struct { action: Action, time: i96, request: ?*Request = null };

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
    /// What was said while the netlist was made, see advice.zig.
    log: []const u8 = "",
    /// The signals to show as waves at first.
    first_signals: []const []const u8 = &.{},
    /// The same, but from the same design before it was built again.
    before: []const Watched = &.{},
    /// Called from the player's thread when there is something new to see.
    notify: *const fn (*Player) void,

    thread: ?std.Thread = null,
    lock: std.Io.Mutex = .init,
    wake: std.Io.Condition = .init,
    actions: std.ArrayList(Sent) = .empty,
    view: View = .{},
    /// No more actions are taken.
    closed: bool = false,

    // From here on: not changed any more once the phase is `ready`.
    /// The GPU it runs on, if it does
    gpu_name: []const u8 = "",
    design: []const u8 = "",
    board: ?*const board.Board = null,
    /// Buttons, then switches, then the reset.
    controls: []const *const board.Part = &.{},
    advice: []const advice.Advice = &.{},
    netlist: ?*const nl.Netlist = null,
    /// How large it is.
    cells: usize = 0,
    registers: usize = 0,
    input_names: []const []const u8 = &.{},
    output_names: []const []const u8 = &.{},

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
    paused: bool = false,
    watched: std.ArrayList(Watched) = .empty,
    /// Clocks in the trace.  More than the window shows, so that it can go closer, wider and
    /// to the side at once, without asking.
    span: u32 = usual_span,
    traces: u64 = 0,
    last_from: u64 = 0,
    /// Where the design stood when the trace was made.
    last_clock: u64 = 0,
    /// Something changed what comes after now.
    stale: bool = true,
    refreshed: i96 = 0,
    memory_range: memory.Request = .{},
    memory_arena: ?std.heap.ArenaAllocator = null,
    memory_visible: bool = false,
    memory_dirty: bool = true,
    memory_time: i96 = 0,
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
        p.freeTrace();
        if (p.memory_arena) |*arena| arena.deinit();
        for (p.watched.items) |x| p.gpa.free(x.name);
        p.watched.deinit(p.gpa);
        p.actions.deinit(p.gpa);
        p.recording.deinit();
        p.arena.deinit();
    }

    /// From the window.
    pub fn send(p: *Player, action: Action) void {
        p.lock.lockUncancelable(p.io);
        defer p.lock.unlock(p.io);
        // Without memory for eight bytes, the window has other problems.
        if (p.closed) return;
        p.actions.append(p.gpa, .{ .action = action, .time = p.time() }) catch return;
        // The person sees at once that the button moves, only the design is later.
        if (action == .set and p.view.controls.len != 0) p.view.controls[action.set.control] = action.set.on;
        p.wake.signal(p.io);
    }

    /// Gives a command to the player.  It answers on its own thread, and then sets `done`.
    pub fn ask(p: *Player, q: *Request) void {
        p.lock.lockUncancelable(p.io);
        defer p.lock.unlock(p.io);
        if (p.closed) return p.refuse(q, if (p.view.phase == .failed) p.view.message else "the project is closed");
        // A press takes the same way as one in the window.
        var sent: Sent = .{ .action = .{ .command = q }, .time = p.time(), .request = q };
        if (p.view.controls.len != 0) if (p.pressIn(q.text)) |x| {
            if (x.ms != null and p.view.paused) {
                // The design must run for it, so it is an ordinary command.
                p.actions.append(p.gpa, sent) catch return p.refuse(q, "no memory");
                return p.wake.signal(p.io);
            }
            sent.action = .{ .set = .{ .control = x.control, .on = x.on } };
            p.view.controls[x.control] = x.on;
            if (x.ms) |ms| {
                sent.request = null;
                p.actions.append(p.gpa, sent) catch return p.refuse(q, "no memory");
                sent.request = q;
                sent.action.set.on = !x.on;
                sent.time += @intFromFloat(@min(ms, 60_000) * 1e6);
            }
        };
        p.actions.append(p.gpa, sent) catch return p.refuse(q, "no memory");
        p.wake.signal(p.io);
    }

    fn refuse(p: *Player, q: *Request, why: []const u8) void {
        serve.refuse(&q.answer.writer, null, why) catch {};
        q.answer.writer.writeByte('\n') catch {};
        q.finish(p.io);
    }

    const Press = struct { control: usize, on: bool, ms: ?f64 };

    fn pressIn(p: *Player, text: []const u8) ?Press {
        const Simple = struct { do: []const u8 = "", name: []const u8 = "", ms: ?f64 = null };
        const c = std.json.parseFromSlice(Simple, p.gpa, text, .{ .ignore_unknown_fields = true }) catch return null;
        defer c.deinit();
        const on = std.mem.eql(u8, c.value.do, "press");
        if (!on and !std.mem.eql(u8, c.value.do, "release")) return null;
        for (p.controls, 0..) |part, i| if (std.ascii.eqlIgnoreCase(part.name, c.value.name)) return .{ .control = i, .on = on, .ms = c.value.ms };
        return null;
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
        // Nobody may wait for an answer for ever.
        p.lock.lockUncancelable(p.io);
        defer p.lock.unlock(p.io);
        p.closed = true;
        for (p.actions.items) |x| if (x.request) |q| p.refuse(q, if (p.view.phase == .failed) p.view.message else "the project was closed");
        p.actions.clearRetainingCapacity();
    }

    fn play(p: *Player, problem: *nl.Problem) !void {
        try p.open(problem);
        const s = &p.session;
        defer s.close();
        defer if (p.eyes) |x| x.destroy();
        const hz: ?u64 = if (p.board) |b| b.hz else null;
        s.progress = .{ .context = p, .call = progress };
        p.pace = .init(hz orelse 1, s.clock, p.time());
        // For measuring the speed.
        var measured_time = p.time();
        var measured_clock = s.clock;
        // Since when the design does not move, although an action waits for it.
        var stuck: ?i96 = null;
        // Set when one clock after the other is slower than the real board.
        var behind = hz == null;
        while (true) {
            // 1. what does the person want?
            var due: u64 = std.math.maxInt(u64);
            while (true) {
                const now = p.time();
                p.lock.lockUncancelable(p.io);
                while (p.paused and p.waiting == 0 and !p.stale and !p.memoryPending() and p.actions.items.len == 0)
                    p.wake.waitUncancelable(p.io, &p.lock);
                const sent: ?Sent = if (p.actions.items.len != 0) p.actions.items[0] else null;
                p.lock.unlock(p.io);
                const x = sent orelse break;
                if (!p.paused and hz != null) if (p.dueAt(x, now, hz.?)) |clock| if (s.clock < clock) {
                    due = clock;
                    break;
                };
                p.lock.lockUncancelable(p.io);
                _ = p.actions.orderedRemove(0);
                p.lock.unlock(p.io);
                const a = x.action;
                if (a == .quit) return;
                const was_paused = p.paused;
                var jumped = a == .load;
                switch (a) {
                    .pause => |on| p.paused = on,
                    .next_picture => if (s.monitor != null) {
                        p.to_next_picture = true;
                        p.paused = false;
                    },
                    .command => |q| jumped = try p.command(q),
                    .memory_visible => |visible| {
                        p.memory_visible = visible;
                        p.memory_dirty = true;
                    },
                    else => try p.act(a),
                }
                if (jumped or a == .set or was_paused != p.paused) p.memory_dirty = true;
                if (a == .pause) p.to_next_picture = false;
                if (jumped or (was_paused and !p.paused)) {
                    p.pace.restart(s.clock, p.time());
                    measured_time = p.time();
                    measured_clock = s.clock;
                }
                // Nothing more will come, so it must be right.
                if (p.paused and !was_paused) try p.keepExactly();
                if (jumped) try p.keepExactly() else if (a == .set) p.keep();
                p.lock.lockUncancelable(p.io);
                p.view.paused = p.paused;
                p.lock.unlock(p.io);
                if (jumped) p.showNow();
                if (x.request) |q| if (a == .set) {
                    try p.answerSet(q, a.set.control);
                };
                p.notify(p);
            }

            // 2. run for a few milliseconds
            const begin = p.time();
            var now = begin;
            const from = s.clock;
            // No whole piece fits before the real board gets there.
            var waits = p.paused;
            while (!waits and now - begin < 4_000_000) {
                const limit = if (hz) |x| @min(due +| x / close, p.pace.target(0)) else std.math.maxInt(u64);
                if (s.clock >= limit or p.waiting == p.queue.len) {
                    waits = true;
                    break;
                }
                const pictures = if (s.monitor) |*m| m.pictures else 0;
                const before = s.clock;
                // With a slow clock, a whole piece can be longer than the way to the action.
                // Then the rest is run one clock after the other.
                const waited = if (stuck) |x| now - x else 0;
                const exact = due <= limit and (waited > 50_000_000 or waited > 5_000_000 and due - before <= 20_000);
                try s.advance(.{
                    .limit = if (exact) @max(due, before + 1) else limit,
                    .exact = exact,
                    .hurry = behind,
                    .reserve = if (hz == null) 0 else p.pace.reserve(s.clock),
                    .pictures = if (p.to_next_picture) pictures + 1 else null,
                });
                now = p.time();
                waits = s.clock == before;
                stuck = if (!waits or due == std.math.maxInt(u64)) null else stuck orelse now;
                const new_picture = if (s.monitor) |*m| m.pictures != pictures else false;
                if (new_picture or s.clock - p.queued >= (hz orelse 0) / (std.time.ns_per_s / between)) {
                    if (new_picture and p.to_next_picture) try p.keepExactly() else p.keep();
                }
                if (new_picture and p.to_next_picture) {
                    p.to_next_picture = false;
                    p.paused = true;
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
            } else if (!p.paused) {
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
            p.show(shown, if (p.paused) null else speed);
            try p.refreshMemory(now);
            if (p.paused) {
                if (p.waiting == 0) try p.standStill();
            } else if (now - p.refreshed > 100_000_000) p.refresh(now);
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
        p.netlist = n;
        p.cells = n.cells.len;
        for (n.cells) |*c| {
            if (c.kind.isRegister()) p.registers += c.pin("Q").len;
        }
        p.advice = try advice.make(arena, p.log, n, &a, &p.session.r.engine, p.board);
        for (p.before) |x| p.watch(x.name, x.colour) catch {};
        if (p.watched.items.len == 0) for (p.first_signals) |name| p.watch(name, null) catch {};
        if (p.watched.items.len == 0) try p.chooseSignals(n);
        if (p.board) |b| if (digits.share(b)) {
            p.eyes = try .create(p.io, arena, &p.session.r);
        };
        try p.session.save("start");
        try p.keepExactly();
        p.showNow();
        p.refresh(p.time());
    }

    /// Something to look at, before the person chooses.
    fn chooseSignals(p: *Player, n: *const nl.Netlist) !void {
        for ([_]bool{ false, true }) |inside_only| for (n.signals) |x| {
            if (p.watched.items.len >= 8) return;
            const port = for (n.ports) |q| {
                if (std.mem.eql(u8, q.name, x.name)) break true;
            } else false;
            // First what the design itself keeps, then its ports.
            if (port != inside_only or std.mem.indexOfScalar(u8, x.name, '.') != null or x.bits.len > 64) continue;
            p.watch(x.name, null) catch {};
        };
    }

    /// Without a colour it keeps the one that it has, or gets that of its part.
    fn watch(p: *Player, name: []const u8, colour: ?Colour) !void {
        for (p.watched.items) |*x| if (std.ascii.eqlIgnoreCase(x.name, name)) {
            p.lock.lockUncancelable(p.io);
            defer p.lock.unlock(p.io);
            if (colour) |c| x.colour = c;
            p.stale = true;
            return;
        };
        _ = try p.session.find(p.arena.allocator(), name);
        const copy = try p.gpa.dupe(u8, name);
        errdefer p.gpa.free(copy);
        const c = colour orelse colourFor(p.watched.items, name);
        p.lock.lockUncancelable(p.io);
        defer p.lock.unlock(p.io);
        try p.watched.append(p.gpa, .{ .name = copy, .colour = c });
        p.view.watched = p.watched.items;
        p.stale = true;
    }

    fn unwatch(p: *Player, i: usize) void {
        p.lock.lockUncancelable(p.io);
        defer p.lock.unlock(p.io);
        p.gpa.free(p.watched.orderedRemove(i).name);
        p.view.watched = p.watched.items;
        p.stale = true;
    }

    /// The design does not move now, so everything can be shown exactly.
    fn standStill(p: *Player) !void {
        const s = &p.session;
        const current = p.view.trace;
        const inside = if (current) |t| s.clock >= t.from and s.clock < t.from + t.clocks() else false;
        // The window may also look far away from the clock where the design stands.
        const chosen = current != null and s.clock == p.last_clock;
        if ((inside or chosen) and !p.stale) return;
        p.stale = false;
        const t = try p.gpa.create(Trace);
        t.* = .{ .arena = .init(p.gpa) };
        const arena = t.arena.allocator();
        // Much of the past, and a little of what comes if nobody touches anything.
        t.from = if (inside or chosen) p.last_from else s.clock -| p.span / 10 * 6;
        p.last_from = t.from;
        p.last_clock = s.clock;
        const names = try arena.alloc([]const u8, p.watched.items.len);
        const colours = try arena.alloc(Colour, names.len);
        for (names, colours, p.watched.items) |*to, *c, x| {
            to.* = try arena.dupe(u8, x.name);
            c.* = x.colour;
        }
        t.names = names;
        t.colours = colours;
        t.signals = try s.waves(arena, names, t.from, p.span);
        p.traces += 1;
        p.freeTrace();
        p.lock.lockUncancelable(p.io);
        p.view.trace = t;
        p.view.trace_version = p.traces;
        p.lock.unlock(p.io);
        p.refresh(p.time());
        p.notify(p);
    }

    fn freeTrace(p: *Player) void {
        p.lock.lockUncancelable(p.io);
        const t = @constCast(p.view.trace);
        p.view.trace = null;
        p.lock.unlock(p.io);
        if (t) |x| {
            x.arena.deinit();
            p.gpa.destroy(x);
        }
    }

    /// The levels of the ports, and the place on the screen.
    fn refresh(p: *Player, now: i96) void {
        const s = &p.session;
        p.refreshed = now;
        p.lock.lockUncancelable(p.io);
        defer p.lock.unlock(p.io);
        @memcpy(p.view.inputs, s.r.levels);
        for (p.view.outputs, 0..) |*to, i| to.* = s.r.engine.get(@intCast(i));
        p.view.position = if (!p.paused) null else if (s.monitor) |*m| m.position() else null;
    }

    fn memoryPending(p: *const Player) bool {
        return p.memory_visible and p.memory_dirty and p.view.memories.len != 0;
    }

    /// Samples only the requested range and only while the tab is visible. The
    /// simulator runs ahead of the displayed board; the page carries its own clock.
    fn refreshMemory(p: *Player, now: i96) !void {
        if (!p.memory_visible or p.view.memories.len == 0) return;
        const s = &p.session;
        if (!p.memory_dirty) {
            if (s.clock == p.view.memory.?.clock) return;
            if (!p.paused and now - p.memory_time < 100_000_000) return;
        }
        var next: std.heap.ArenaAllocator = .init(p.gpa);
        errdefer next.deinit();
        const page = try memory.snapshot(next.allocator(), &s.r.engine, s.clock, p.memory_range);
        p.lock.lockUncancelable(p.io);
        p.view.memory = page;
        p.lock.unlock(p.io);
        if (p.memory_arena) |*arena| arena.deinit();
        p.memory_arena = next;
        p.memory_dirty = false;
        p.memory_time = now;
        p.notify(p);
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
        if (p.session.r.gpu) |g| p.gpu_name = try arena.dupe(u8, g.name());
        @memset(p.changed, 0);
        const view: View = .{
            .phase = .ready,
            .paused = p.paused,
            .memories = try memory.describe(arena, &p.session.r.engine),
            .picture = if (p.session.monitor != null) try arena.alloc(u8, screen.width * screen.height * 3) else &.{},
            .leds = try arena.alloc(bool, if (b) |x| x.leds.len else 0),
            .digits = try arena.alloc(u8, if (b) |x| x.digits.len else 0),
            .controls = try arena.alloc(bool, controls.items.len),
            .inputs = try arena.dupe(u64, p.session.r.levels),
            .outputs = try arena.alloc(u64, p.session.r.engine.outputs.len),
        };
        @memset(view.outputs, 0);
        const inputs = try arena.alloc([]const u8, view.inputs.len);
        for (inputs, p.session.r.engine.inputs) |*to, x| to.* = x.name;
        p.input_names = inputs;
        const outputs = try arena.alloc([]const u8, view.outputs.len);
        for (outputs, p.session.r.engine.outputs) |*to, x| to.* = x.name;
        p.output_names = outputs;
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
                p.stale = true;
                const part = p.controls[x.control];
                try s.setPart(part, x.on);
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
                if (!s.states.contains(name)) return p.say("Nothing is saved yet", .{});
                try p.record("{{\"do\":\"load\",\"name\":\"" ++ name ++ "\"}}\n", .{});
                s.load(p.arena.allocator(), name) catch |e| if (e == error.BadNetlist) return p.say("Nothing is saved yet", .{}) else return e;
                p.jump();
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
            .pause, .next_picture, .memory_visible, .command, .quit => unreachable,
        }
    }

    /// The design is at another clock now.
    fn jump(p: *Player) void {
        p.recorded = p.session.clock;
        p.queued_picture = null;
        p.waiting = 0;
        p.stale = true;
        @memset(p.changed, 0);
    }

    const Own = enum { pause, go, next, state, reset, watch, span, memory_view, recording, advice };

    /// Carries out one command and answers it.  Returns true if the design did not just
    /// run on, but is somewhere else now.
    fn command(p: *Player, q: *Request) !bool {
        var scratch: std.heap.ArenaAllocator = .init(p.gpa);
        defer scratch.deinit();
        const arena = scratch.allocator();
        // Before finish(), because then it may be gone.
        defer q.finish(p.io);
        const out = &q.answer.writer;
        const Any = struct {
            do: []const u8 = "",
            id: ?std.json.Value = null,
            name: ?[]const u8 = null,
            signals: ?[]const []const u8 = null,
            add: bool = false,
            remove: bool = false,
            colour: ?[]const u8 = null,
            clocks: ?u32 = null,
            from: ?u64 = null,
            file: ?[]const u8 = null,
            index: u32 = 0,
            address: ?u32 = null,
            count: u32 = memory.usual_count,
        };
        const c = std.json.parseFromSliceLeaky(Any, arena, q.text, .{ .ignore_unknown_fields = true }) catch Any{};
        return p.carryOut(arena, q.text, c, out) catch |e| {
            // Half an answer may be there already.
            q.answer.clearRetainingCapacity();
            const why = switch (e) {
                error.BadNetlist => p.session.problem.text,
                error.Unstable => "the design never settles: a register keeps triggering itself. Go back or reset it",
                error.OutOfMemory, error.WriteFailed => return e,
                else => @errorName(e),
            };
            try serve.refuse(out, c.id, why);
            try out.writeByte('\n');
            if (q.alone) try p.say("{s}", .{why});
            return false;
        };
    }

    fn carryOut(p: *Player, arena: Allocator, text: []const u8, c: anytype, out: *std.Io.Writer) !bool {
        const s = &p.session;
        const own = std.meta.stringToEnum(Own, c.do) orelse {
            const Moves = enum { run, back, load, set, save, press };
            const move = std.meta.stringToEnum(Moves, c.do);
            const from = s.clock;
            if (move) |m| switch (m) {
                .run, .back, .press => {
                    p.paused = true;
                    p.to_next_picture = false;
                },
                .load, .set, .save => {},
            };
            // The clocks before it, before it can change the clock.
            if (move != null and move != .run) try p.record("", .{});
            const begun = out.end;
            _ = try serve.answer(s, arena, text, out);
            const ok = std.mem.indexOf(u8, out.buffer[begun..out.end], "\"ok\":true") != null;
            const m = move orelse return false;
            if (ok and m != .run) try p.recording.writer.print("{s}\n", .{std.mem.trim(u8, text, " \r\n")});
            switch (m) {
                .run, .press => {
                    p.memory_dirty = true;
                    if (m == .press) p.recorded = s.clock;
                    p.stale = true;
                    p.queued_picture = null;
                    p.waiting = 0;
                    return s.clock != from;
                },
                .back, .load => {
                    if (ok) p.jump();
                    return ok;
                },
                .set => {
                    p.memory_dirty = true;
                    p.stale = true;
                    return false;
                },
                .save => {
                    if (ok) if (c.name) |x| if (std.mem.eql(u8, x, "window")) {
                        p.lock.lockUncancelable(p.io);
                        p.view.saved = true;
                        p.lock.unlock(p.io);
                        try p.say("Remembered this moment", .{});
                    };
                    return false;
                },
            }
        };
        var moved = false;
        switch (own) {
            .pause => p.paused = true,
            .go => p.paused = false,
            .next => {
                p.paused = true;
                _ = try serve.answer(s, arena, "{\"do\":\"run\",\"pictures\":1}", out);
                p.queued_picture = null;
                p.waiting = 0;
                return true;
            },
            .reset => {
                const reset = if (p.board) |b| (if (b.reset) |*x| x else null) else null;
                if (reset) |part| {
                    // Pressed for a millisecond of the board
                    const i = p.controls.len - 1;
                    try p.act(.{ .set = .{ .control = i, .on = true } });
                    const end = s.clock + p.board.?.hz / 1000;
                    while (s.clock < end) try s.advance(.{ .limit = end });
                    try p.act(.{ .set = .{ .control = i, .on = false } });
                    p.lock.lockUncancelable(p.io);
                    p.view.controls[i] = s.isSet(part);
                    p.lock.unlock(p.io);
                } else {
                    try p.record("{{\"do\":\"load\",\"name\":\"start\"}}\n", .{});
                    try s.load(arena, "start");
                    p.jump();
                }
                moved = true;
                try p.say("The board was reset", .{});
            },
            .watch => {
                const names = c.signals orelse &.{};
                const colour = if (c.colour) |x| std.meta.stringToEnum(Colour, x) orelse {
                    s.problem.text = try std.fmt.allocPrint(arena, "{s} is no colour here. There are turquoise, blue, green, orange, red, pink, purple and grey", .{x});
                    return error.BadNetlist;
                } else null;
                // All or nothing
                for (names) |x| _ = try s.find(arena, x);
                if (c.remove) {
                    for (names) |x| for (p.watched.items, 0..) |w, i| if (std.ascii.eqlIgnoreCase(w.name, x)) {
                        p.unwatch(i);
                        break;
                    };
                } else if (c.signals != null) {
                    if (!c.add) {
                        while (p.watched.items.len != 0) p.unwatch(p.watched.items.len - 1);
                    }
                    for (names) |x| try p.watch(x, colour);
                }
                p.stale = true;
            },
            .span => {
                p.span = std.math.clamp(c.clocks orelse usual_span, 10, most_span);
                p.stale = true;
                p.last_from = c.from orelse s.clock -| p.span / 10 * 6;
                p.last_clock = s.clock;
            },
            .memory_view => {
                const request: memory.Request = .{ .index = c.index, .address = c.address, .count = c.count };
                try s.checkMemory(arena, request);
                p.memory_range = request;
                p.memory_dirty = true;
            },
            .state, .recording, .advice => {},
        }
        var json = try serve.begin(out, c.id);
        switch (own) {
            .state => {
                try s.writeInfo(&json);
                try serve.field(&json, "paused", p.paused);
                try serve.field(&json, "clocks_per_second_now", @as(u64, @intFromFloat(p.view.speed)));
                if (s.monitor) |*m| {
                    try serve.field(&json, "pictures", m.pictures);
                    if (m.position()) |at| try serve.field(&json, "drawing_pixel", at);
                }
                // info has the names of the parts, this what they do now
                try json.objectField("now");
                try json.beginObject();
                try s.look(&json);
                try json.endObject();
                try p.writeWatched(&json);
            },
            .watch => try p.writeWatched(&json),
            .recording => {
                try p.record("", .{});
                if (c.file) |path| {
                    std.Io.Dir.cwd().writeFile(p.io, .{ .sub_path = path, .data = p.recording.written() }) catch |e| {
                        s.problem.text = try std.fmt.allocPrint(arena, "cannot write {s}: {s}", .{ path, @errorName(e) });
                        return error.BadNetlist;
                    };
                    try serve.field(&json, "file", path);
                } else try serve.field(&json, "recording", p.recording.written());
            },
            .advice => {
                try json.objectField("advice");
                try json.beginArray();
                for (p.advice) |x| {
                    try json.beginObject();
                    try serve.field(&json, "kind", x.kind.title());
                    try serve.field(&json, "text", x.text);
                    if (x.file.len != 0) try serve.field(&json, "file", x.file);
                    if (x.line != 0) try serve.field(&json, "line", x.line);
                    try serve.field(&json, "signals", x.signals);
                    try json.endObject();
                }
                try json.endArray();
            },
            else => {},
        }
        try serve.field(&json, "clock", s.clock);
        try json.endObject();
        try out.writeByte('\n');
        return moved;
    }

    fn writeWatched(p: *Player, json: *serve.Json) !void {
        inline for (.{ "watched", "colours" }) |key| {
            try json.objectField(key);
            try json.beginArray();
            for (p.watched.items) |x| try json.write(if (comptime std.mem.eql(u8, key, "watched")) x.name else @tagName(x.colour));
            try json.endArray();
        }
    }

    fn answerSet(p: *Player, q: *Request, control: usize) !void {
        defer q.finish(p.io);
        var json = try serve.begin(&q.answer.writer, null);
        try serve.field(&json, "name", p.controls[control].name);
        try serve.field(&json, "clock", p.session.clock);
        try json.endObject();
        try q.answer.writer.writeByte('\n');
    }

    /// While a long command runs, the person sees it.
    fn progress(context: *anyopaque) anyerror!bool {
        const p: *Player = @ptrCast(@alignCast(context));
        const now = p.time();
        if (now - p.refreshed > 16_000_000) {
            p.waiting = 0;
            p.keep();
            p.pace.shown = @floatFromInt(p.session.clock);
            p.show(p.session.clock, null);
            p.refresh(now);
            p.notify(p);
        }
        p.lock.lockUncancelable(p.io);
        defer p.lock.unlock(p.io);
        for (p.actions.items) |x| switch (x.action) {
            .quit, .pause => return false,
            .command => |q| if (std.mem.indexOf(u8, q.text, "\"pause\"") != null) return false,
            else => {},
        };
        return true;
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

test "colours of parts" {
    var list: [12]Watched = undefined;
    const names = [_][]const u8{ "clk", "u_a.x", "u_a.y", "u_b.x", "U_A.z", "u_a.u_c.x", "state" };
    for (names, 0..) |name, i| list[i] = .{ .name = name, .colour = colourFor(list[0..i], name) };
    for ([_]Colour{ .turquoise, .blue, .blue, .green, .blue, .orange, .turquoise }, list[0..names.len]) |want, x| try std.testing.expectEqual(want, x.colour);
}
