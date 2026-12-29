// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Looks for a newer Tishtrya and installs it, in a thread of its own, so that the window
//! goes on.  src/update.zig does the work, the question in dialogs.zig shows how far it is.
const std = @import("std");
const tishtrya = @import("tishtrya");
const main = @import("window.zig");
const update = tishtrya.update;

pub const Step = enum(u8) { nothing, looking, looked, installing, installed, failed };

pub const Newer = struct {
    step: std.atomic.Value(Step) = .init(.nothing),
    // Written by the thread, read by the window only after it changed `step`.
    arena: std.heap.ArenaAllocator = .init(std.heap.smp_allocator),
    found: update.Found = undefined,
    problem: tishtrya.netlist.Problem = .{},
    /// What a person should know after the installation
    said: []const u8 = "",
    /// What to start instead of this window
    program: []const u8 = "",

    pub fn look(n: *Newer, io: std.Io, environ: *const std.process.Environ.Map) void {
        switch (n.step.load(.acquire)) {
            // After an installation only a new start helps.
            .looking, .installing, .installed => return,
            else => {},
        }
        _ = n.arena.reset(.free_all);
        n.begin(.looking, io, environ);
    }

    pub fn install(n: *Newer, io: std.Io, environ: *const std.process.Environ.Map) void {
        if (n.step.load(.acquire) == .looked) n.begin(.installing, io, environ);
    }

    fn begin(n: *Newer, step: Step, io: std.Io, environ: *const std.process.Environ.Map) void {
        n.problem = .{};
        n.step.store(step, .release);
        const thread = std.Thread.spawn(.{}, work, .{ n, step, io, environ }) catch {
            n.problem.text = "no thread can be started";
            return n.step.store(.failed, .release);
        };
        thread.detach();
    }

    fn work(n: *Newer, step: Step, io: std.Io, environ: *const std.process.Environ.Map) void {
        const next: Step = if (n.carryOut(step, io, environ)) |next| next else |e| failed: {
            if (e != error.BadNetlist) n.problem.text = @errorName(e);
            break :failed .failed;
        };
        n.step.store(next, .release);
        main.refresh();
    }

    fn carryOut(n: *Newer, step: Step, io: std.Io, environ: *const std.process.Environ.Map) !Step {
        var u: update.Updater = .{ .io = io, .arena = n.arena.allocator(), .environ = environ, .self = .window, .problem = &n.problem };
        if (step == .looking) {
            n.program = try u.ownPath();
            n.found = try u.look();
            return .looked;
        }
        n.said = try u.install(&n.found);
        return .installed;
    }
};

/// Looks once a day by itself, unless the settings say no.  Then the bar at the top says that
/// there is a newer version; nothing is installed.
pub const Daily = struct {
    begun: bool = false,
    ready: std.atomic.Value(bool) = .init(false),
    /// Only after `ready`
    version: []const u8 = "",

    pub fn begin(d: *Daily, io: std.Io, environ: *const std.process.Environ.Map) void {
        if (d.begun) return;
        d.begun = true;
        (std.Thread.spawn(.{}, work, .{ d, io, environ }) catch return).detach();
    }

    fn work(d: *Daily, io: std.Io, environ: *const std.process.Environ.Map) void {
        // The window and its project come first.
        io.sleep(.fromSeconds(1), .awake) catch return;
        // It lives as long as the window.
        var arena: std.heap.ArenaAllocator = .init(std.heap.smp_allocator);
        d.version = (update.daily(io, arena.allocator(), environ) catch null) orelse return arena.deinit();
        d.ready.store(true, .release);
        main.refresh();
    }
};
