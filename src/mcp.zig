// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! `tishtrya mcp`: the way of AI agents to the board that is open.  Speaks the Model Context
//! Protocol on its standard input and output, one JSON message per line.
//!
//!   agent ──JSON-RPC──► this file ──words of the command line──► words.zig ──► host.zig
//!
//! It is thin on purpose: every tool turns into commands that a person could type, so an
//! agent can do exactly what a person can, and the person sees all of it in the window.
//!
//! There are two kinds of clients.  Since the version 2026-07-28 every request says its
//! version itself (`_meta`).  Older ones begin with `initialize`.  Both work.
//! https://modelcontextprotocol.io/specification/2026-07-28/basic/versioning
//!
//! Threads: one reads, one does the work, and one watches that no run takes too long.
const std = @import("std");
const system = @import("system.zig");
const Allocator = std.mem.Allocator;
const Json = std.json.Stringify;
const Value = std.json.Value;
const nl = @import("netlist.zig");
const client = @import("client.zig");
const host = @import("host.zig");
const words = @import("words.zig");
const update = @import("update.zig");

const newest = "2026-07-28";
const older = [_][]const u8{ "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05" };
const version = @import("system.zig").version;

pub const usage =
    \\       tishtrya mcp [--no-window]
    \\
    \\For AI agents: the board as an MCP server on standard input and output.
    \\  claude mcp add tishtrya -- tishtrya mcp
    \\  codex mcp add tishtrya -- tishtrya mcp
    \\  opencode mcp add tishtrya -- tishtrya mcp
    \\
;

/// So long a run may take.  Some clients give up after a minute.
const patience_ms = 25_000;

const instructions =
    \\Tishtrya is a virtual FPGA board: it runs VHDL and shows the screen, lights, digits, switches and buttons of a real board. Every clock is exact.
    \\The person sees the same board in a window, and everything you do on it.
    \\Usual loop: new_project or open; edit the VHDL files with your own tools; build; run; picture or state. Time stands still between runs, also after open, new_project and build, so the same steps give the same result. At the end use the command `go`, so that the person can play.
    \\Do not guess what a design does: look at the picture, read signals, or see waves around the clock where it goes wrong.
;

const Tool = struct {
    name: []const u8,
    title: []const u8,
    text: []const u8,
    /// The input, as a JSON schema.
    input: []const u8,
    only_looks: bool = false,
    /// It talks to GitHub.
    outside: bool = false,
};

const tools = [_]Tool{
    .{
        .name = "open",
        .title = "Open a VHDL design",
        .text = "Build VHDL files and run them on a virtual board. Finds the top entity, the files it needs and a pin file next to them by itself. Opens a window for the person if there is none. Answers with the errors of the VHDL, with file and line, if there are any.",
        .input =
        \\{"type":"object","properties":{"paths":{"type":"array","items":{"type":"string"},"minItems":1,"description":"VHDL files, one folder, a tishtrya.zon, or the name of a project from before. May include a pin file (.qsf .xdc .ucf .lpf .pcf)"},"board":{"type":"string","description":"Name of a board (see the command `boards`), or a pin file. Left out: found, or made to fit the ports"},"top":{"type":"string","description":"Top entity, only if the wrong one was chosen"},"mhz":{"type":"number","description":"Clock speed, only if no file says it"},"mode":{"type":"string","enum":["gpu","compiled","changed"],"description":"Left out: the fastest one"}},"required":["paths"],"additionalProperties":false}
        ,
    },
    .{
        .name = "new_project",
        .title = "Make a new project",
        .text = "Make a folder with a small VHDL design that already works on the board, with a port for every part of it, and open it. Then edit that file. Best start for a new idea: names and levels of the ports are right.",
        .input =
        \\{"type":"object","properties":{"name":{"type":"string"},"example":{"type":"string","enum":["lights","screen","empty"],"description":"screen: a square on a VGA screen that the buttons move. lights: a running light"},"board":{"type":"string","description":"Name of a board or a pin file. Left out: Terasic DE0-CV, 50 MHz"},"folder":{"type":"string","description":"Where to make it. Left out: ~/Tishtrya"}},"required":["name"],"additionalProperties":false}
        ,
    },
    .{
        .name = "build",
        .title = "Build again after a change",
        .text = "Read the VHDL of the open project again. It then stands still at clock 0, so the same steps give the same result. If there is a mistake, answers with file and line, and the design from before keeps running.",
        .input =
        \\{"type":"object","additionalProperties":false}
        ,
    },
    .{
        .name = "state",
        .title = "What the board does",
        .text = "Design, board, clock number, speed, which lights are on, what the digits say, what is pressed, and the names of all buttons and switches.",
        .input =
        \\{"type":"object","additionalProperties":false}
        ,
        .only_looks = true,
    },
    .{
        .name = "run",
        .title = "Run exactly so long",
        .text = "Run the design for an exact time of the board, or until a signal has a value, then stand still. The time is that of the board, not yours: a slow design may need longer. After 25 s it stops and says how far it got; call it again to go on.",
        .input =
        \\{"type":"object","properties":{"for":{"type":"string","description":"\"20ms\", \"2s\", \"5000\" (clocks) or \"3 pictures\". With until: the longest time, 1s if left out"},"until":{"type":"string","description":"\"lives=0\", or only \"lives\" to stop at its next change"},"picture":{"type":"boolean","description":"Also give the picture of the screen afterwards"}},"additionalProperties":false}
        ,
    },
    .{
        .name = "press",
        .title = "Press a button or turn a switch",
        .text = "Press a button or turn a switch, by its name in `state`. With `for`, exactly so long; if time stands still, the design runs for that time. With `hold`, it stays so until you let go with hold false.",
        .input =
        \\{"type":"object","properties":{"name":{"type":"string"},"for":{"type":"string","description":"Such as \"100ms\", which it is if both are left out"},"hold":{"type":"boolean","description":"true: press and keep, or switch on. false: let go, or switch off"}},"required":["name"],"additionalProperties":false}
        ,
    },
    .{
        .name = "picture",
        .title = "See the screen",
        .text = "The last complete picture that the design drew on its VGA screen, or a picture of the whole window as the person sees it.",
        .input =
        \\{"type":"object","properties":{"of":{"type":"string","enum":["screen","window"]},"file":{"type":"string","description":"Also save the PNG here"}},"additionalProperties":false}
        ,
        .only_looks = true,
    },
    .{
        .name = "signals",
        .title = "Find and read signals",
        .text = "Read signals inside the design, or find their names. Signals in a part of the design are called like part.signal.",
        .input =
        \\{"type":"object","properties":{"read":{"type":"array","items":{"type":"string"},"description":"Names, to get their values now"},"find":{"type":"string","description":"Part of a name; \"\" lists all"},"regex":{"type":"boolean","description":"find is a regular expression, like ^u_cpu.*state$"}},"additionalProperties":false}
        ,
        .only_looks = true,
    },
    .{
        .name = "waves",
        .title = "See how signals changed",
        .text = "Values of signals in the clocks around now, as clock:value for every change. You do not have to record anything before. The tool to find out why something happened: run until it happens, then look at the clocks before.",
        .input =
        \\{"type":"object","properties":{"signals":{"type":"array","items":{"type":"string"},"minItems":1},"before":{"type":"integer","minimum":0,"description":"Clocks before now, 50 if left out"},"after":{"type":"integer","minimum":0,"description":"Clocks after now, 50 if left out: how it would go on"}},"required":["signals"],"additionalProperties":false}
        ,
        .only_looks = true,
    },
    .{
        .name = "advice",
        .title = "What could be better",
        .text = "What Tishtrya found in the design: latches, signals that nothing reads, loops, slow logic and work for nothing, with file and line. Look at it after every bigger change.",
        .input =
        \\{"type":"object","additionalProperties":false}
        ,
        .only_looks = true,
    },
    .{
        .name = "commands",
        .title = "Commands of the command line",
        .text = "Carry out several commands of the command line `tishtrya`, one after the other, without the word tishtrya. Stops at the first that fails. For tests with several steps, and for everything without a tool of its own. `picture` without a file gives the picture, so [\"press KEY2 --for 100ms\",\"run 5 pictures\",\"picture\",\"run 5 pictures\",\"picture\"] shows a movement. Also: go (run at real speed, for the person), pause, reset, back CLOCKS, remember, go-back, watch SIGNAL... (waves in the window), show board|waves|memory|advice|terminal, boards, board add PINFILE --name N, board new NAME --buttons 4 --leds 8 --mhz 50, board use NAME, projects, close, log (what the person did). `help` lists all.",
        .input =
        \\{"type":"object","properties":{"lines":{"type":"array","items":{"type":"string"},"minItems":1}},"required":["lines"],"additionalProperties":false}
        ,
    },
    .{
        .name = "update",
        .title = "Look for a newer Tishtrya",
        .text = "Ask GitHub if there is a newer Tishtrya, and say which programs here are older. With install true, download it, check it and replace them: only after the person said yes, because it changes programs on their computer, and may ask for their password. This server and an open window stay the old ones until they are started again.",
        .input =
        \\{"type":"object","properties":{"install":{"type":"boolean","description":"true: install it, after the person agreed. Left out: only look"}},"additionalProperties":false}
        ,
        .outside = true,
    },
};

/// What one call gives back.
const Result = struct {
    arena: Allocator,
    text: std.Io.Writer.Allocating,
    /// PNG files as base64
    pictures: std.ArrayList([]const u8) = .empty,
    failed: bool = false,
};

const Server = struct {
    io: std.Io,
    gpa: Allocator,
    environ: *const std.process.Environ.Map,
    windowed: bool,
    /// Long-lived things of the connection
    connection_arena: std.heap.ArenaAllocator,
    connection: ?*client.Connection = null,

    out_lock: std.Io.Mutex = .init,

    lock: std.Io.Mutex = .init,
    wake: std.Io.Condition = .init,
    calls: std.ArrayList(*Call) = .empty,
    current: ?*Call = null,
    /// There are no more calls.
    ended: bool = false,

    const Call = struct {
        arena: std.heap.ArenaAllocator,
        id: Value,
        modern: bool,
        name: []const u8 = "",
        input: std.json.ObjectMap = .empty,
        progress: ?Value = null,
        begun: i96 = 0,
        told: i96 = 0,
        /// It runs the design, so it can be stopped with a pause.
        runs: bool = false,
        cancelled: bool = false,
        stopped: bool = false,
    };

    fn now(s: *Server) i96 {
        return std.Io.Clock.now(.awake, s.io).nanoseconds;
    }

    // Messages

    fn send(s: *Server, text: []const u8) void {
        s.out_lock.lockUncancelable(s.io);
        defer s.out_lock.unlock(s.io);
        const out = std.Io.File.stdout();
        out.writeStreamingAll(s.io, text) catch std.process.exit(0);
    }

    fn open(w: *std.Io.Writer, id: Value) !Json {
        var j: Json = .{ .writer = w };
        try j.beginObject();
        try j.objectField("jsonrpc");
        try j.write("2.0");
        try j.objectField("id");
        try j.write(id);
        return j;
    }

    fn refuse(s: *Server, arena: Allocator, id: Value, code: i32, message: []const u8, data: anytype) !void {
        var w: std.Io.Writer.Allocating = .init(arena);
        var j = try open(&w.writer, id);
        try j.objectField("error");
        try j.beginObject();
        try j.objectField("code");
        try j.write(code);
        try j.objectField("message");
        try j.write(message);
        if (@TypeOf(data) != void) {
            try j.objectField("data");
            try j.write(data);
        }
        try j.endObject();
        try j.endObject();
        try w.writer.writeByte('\n');
        s.send(w.written());
    }

    /// The beginning of `result`.  Only new clients know these fields.
    fn begin(j: *Json, modern: bool, lasts: bool) !void {
        try j.objectField("result");
        try j.beginObject();
        if (!modern) return;
        try j.objectField("resultType");
        try j.write("complete");
        try j.objectField("_meta");
        try j.write(.{ .@"io.modelcontextprotocol/serverInfo" = .{ .name = "tishtrya", .version = version } });
        if (lasts) {
            try j.objectField("ttlMs");
            try j.write(3_600_000);
            try j.objectField("cacheScope");
            try j.write("public");
        }
    }

    fn end(s: *Server, w: *std.Io.Writer.Allocating, j: *Json) !void {
        try j.endObject();
        try j.endObject();
        try w.writer.writeByte('\n');
        s.send(w.written());
    }

    /// Returns after the last message.
    fn read(s: *Server) !void {
        const buffer = try s.gpa.alloc(u8, 1 << 22);
        var in = std.Io.File.stdin().readerStreaming(s.io, buffer);
        var old_client = false;
        while (true) {
            const line = (in.interface.takeDelimiter('\n') catch return) orelse return;
            if (std.mem.trim(u8, line, " \r\t").len == 0) continue;
            var state: std.heap.ArenaAllocator = .init(s.gpa);
            errdefer state.deinit();
            // A call keeps it.
            if (!try s.receive(&state, line, &old_client)) state.deinit();
        }
    }

    fn receive(s: *Server, state: *std.heap.ArenaAllocator, line: []const u8, old_client: *bool) !bool {
        const arena = state.allocator();
        const m = std.json.parseFromSliceLeaky(Value, arena, line, .{ .allocate = .alloc_always }) catch {
            try s.refuse(arena, .null, -32700, "this is not JSON", {});
            return false;
        };
        const method = if (m == .object) textOf(m.object.get("method")) else null;
        if (method == null) {
            try s.refuse(arena, .null, -32600, "\"method\" is missing", {});
            return false;
        }
        const params: std.json.ObjectMap = if (m.object.get("params")) |p| (if (p == .object) p.object else .empty) else .empty;
        const id = m.object.get("id") orelse {
            // Nobody waits for an answer.
            if (std.mem.eql(u8, method.?, "notifications/cancelled")) if (params.get("requestId")) |x| s.cancel(x);
            return false;
        };
        const meta: std.json.ObjectMap = if (params.get("_meta")) |p| (if (p == .object) p.object else .empty) else .empty;
        const asked = textOf(meta.get("io.modelcontextprotocol/protocolVersion"));
        if (asked) |v| if (!std.mem.eql(u8, v, newest)) {
            for (older) |x| {
                if (std.mem.eql(u8, v, x)) break;
            } else {
                try s.refuse(arena, id, -32022, "Unsupported protocol version", .{ .supported = [_][]const u8{newest} ++ older, .requested = v });
                return false;
            }
        };
        const modern = asked != null and std.mem.eql(u8, asked.?, newest);

        const Method = enum { initialize, ping, @"server/discover", @"tools/list", @"tools/call" };
        const which = std.meta.stringToEnum(Method, method.?) orelse {
            try s.refuse(arena, id, -32601, "Method not found", {});
            return false;
        };
        if (!modern and !old_client.* and asked == null and which != .initialize and which != .ping) {
            try s.refuse(arena, id, -32602, "\"_meta\" with \"io.modelcontextprotocol/protocolVersion\" is missing, and there was no \"initialize\"", {});
            return false;
        }
        var w: std.Io.Writer.Allocating = .init(arena);
        var j = try open(&w.writer, id);
        switch (which) {
            .initialize => {
                old_client.* = true;
                const wish = textOf(params.get("protocolVersion")) orelse "";
                const agreed = for (older) |x| {
                    if (std.mem.eql(u8, x, wish)) break x;
                } else older[0];
                try begin(&j, false, false);
                try j.objectField("protocolVersion");
                try j.write(agreed);
                try j.objectField("capabilities");
                try j.write(.{ .tools = struct {}{} });
                try j.objectField("serverInfo");
                try j.write(.{ .name = "tishtrya", .version = version });
                try j.objectField("instructions");
                try j.write(instructions);
            },
            .ping => try begin(&j, modern, false),
            .@"server/discover" => {
                try begin(&j, modern, true);
                try j.objectField("supportedVersions");
                try j.write([_][]const u8{newest} ++ older);
                try j.objectField("capabilities");
                try j.write(.{ .tools = struct {}{} });
                try j.objectField("instructions");
                try j.write(instructions);
            },
            .@"tools/list" => {
                try begin(&j, modern, true);
                try j.objectField("tools");
                try j.beginArray();
                for (tools) |t| {
                    try j.beginObject();
                    try j.objectField("name");
                    try j.write(t.name);
                    try j.objectField("title");
                    try j.write(t.title);
                    try j.objectField("description");
                    try j.write(t.text);
                    try j.objectField("inputSchema");
                    try j.write(try std.json.parseFromSliceLeaky(Value, arena, t.input, .{}));
                    try j.objectField("annotations");
                    try j.write(.{ .readOnlyHint = t.only_looks, .destructiveHint = false, .openWorldHint = t.outside });
                    try j.endObject();
                }
                try j.endArray();
            },
            .@"tools/call" => {
                const name = textOf(params.get("name")) orelse "";
                for (tools) |t| {
                    if (std.mem.eql(u8, t.name, name)) break;
                } else {
                    try s.refuse(arena, id, -32602, try std.fmt.allocPrint(arena, "Unknown tool: {s}", .{name}), {});
                    return false;
                }
                const call = try s.gpa.create(Call);
                call.* = .{
                    .arena = undefined,
                    .id = id,
                    .modern = modern,
                    .name = name,
                    .input = if (params.get("arguments")) |a| (if (a == .object) a.object else .empty) else .empty,
                    .progress = meta.get("progressToken"),
                };
                call.arena = state.*;
                s.lock.lockUncancelable(s.io);
                defer s.lock.unlock(s.io);
                try s.calls.append(s.gpa, call);
                s.wake.signal(s.io);
                return true;
            },
        }
        try s.end(&w, &j);
        return false;
    }

    fn cancel(s: *Server, id: Value) void {
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        for (s.calls.items) |c| if (same(c.id, id)) {
            c.cancelled = true;
        };
        const c = s.current orelse return;
        if (!same(c.id, id)) return;
        c.cancelled = true;
        c.stopped = true;
        if (c.runs) s.pause();
    }

    /// Ends a run.  Its own connection waits for the end of the run, so this needs another.
    fn pause(s: *Server) void {
        var state: std.heap.ArenaAllocator = .init(s.gpa);
        defer state.deinit();
        const c = (client.Connection.open(s.io, state.allocator(), s.environ) catch return) orelse return;
        defer c.close();
        _ = c.ask("{\"do\":\"pause\"}") catch {};
    }

    /// Tells the client that something goes on, and ends what takes too long.
    fn watch(s: *Server) void {
        while (true) {
            s.io.sleep(.fromMilliseconds(200), .awake) catch return;
            s.lock.lockUncancelable(s.io);
            defer s.lock.unlock(s.io);
            const c = s.current orelse continue;
            const time = s.now();
            const ms = @divTrunc(time - c.begun, 1_000_000);
            if (c.runs and !c.stopped and ms > patience_ms) {
                c.stopped = true;
                s.pause();
            }
            if (c.progress) |token| if (!c.cancelled and time - c.told > 3 * std.time.ns_per_s) {
                c.told = time;
                var state: std.heap.ArenaAllocator = .init(s.gpa);
                defer state.deinit();
                const text = Json.valueAlloc(state.allocator(), .{
                    .jsonrpc = "2.0",
                    .method = "notifications/progress",
                    .params = .{ .progressToken = token, .progress = @as(i64, @intCast(@divTrunc(ms, 1000))), .message = if (c.runs) "the design runs" else if (std.mem.eql(u8, c.name, "update")) "downloading" else "building" },
                }, .{}) catch continue;
                s.send(text);
                s.send("\n");
            };
        }
    }

    // Work

    fn work(s: *Server) void {
        while (true) {
            s.lock.lockUncancelable(s.io);
            while (s.calls.items.len == 0) {
                if (s.ended) std.process.exit(0);
                s.wake.waitUncancelable(s.io, &s.lock);
            }
            const c = s.calls.orderedRemove(0);
            c.begun = s.now();
            c.told = c.begun;
            if (!c.cancelled) s.current = c;
            s.lock.unlock(s.io);

            var r: Result = .{ .arena = c.arena.allocator(), .text = .init(c.arena.allocator()) };
            if (!c.cancelled) {
                var problem: nl.Problem = .{};
                s.carryOut(c, &r, &problem) catch |e| {
                    r.failed = true;
                    r.text.writer.print("{s}\n", .{if (e == error.BadNetlist) problem.text else @errorName(e)}) catch {};
                };
            }
            s.lock.lockUncancelable(s.io);
            s.current = null;
            const silent = c.cancelled;
            s.lock.unlock(s.io);
            if (!silent) s.answer(c, &r) catch {};
            c.arena.deinit();
            s.gpa.destroy(c);
        }
    }

    fn answer(s: *Server, c: *const Call, r: *Result) !void {
        var w: std.Io.Writer.Allocating = .init(r.arena);
        var j = try open(&w.writer, c.id);
        try begin(&j, c.modern, false);
        try j.objectField("content");
        try j.beginArray();
        const text = std.mem.trimEnd(u8, r.text.written(), "\n");
        if (text.len != 0 or r.pictures.items.len == 0) try j.write(.{ .type = "text", .text = text });
        for (r.pictures.items) |p| try j.write(.{ .type = "image", .data = p, .mimeType = "image/png" });
        try j.endArray();
        try j.objectField("isError");
        try j.write(r.failed);
        try s.end(&w, &j);
    }

    /// The input of a tool becomes words of the command line.
    fn carryOut(s: *Server, c: *Call, r: *Result, problem: *nl.Problem) !void {
        const arena = r.arena;
        const Which = enum { open, new_project, build, state, run, press, picture, signals, waves, advice, commands, update };
        var line: Line = .{ .arena = arena, .input = &c.input, .problem = problem };
        switch (std.meta.stringToEnum(Which, c.name).?) {
            .open => {
                try line.add("open");
                try line.all("paths");
                for ([_][]const u8{ "board", "top", "mhz", "mode" }) |k| try line.option(k);
            },
            .new_project => {
                try line.add("new");
                try line.add(try line.text("name"));
                for ([_][]const u8{ "example", "board", "folder" }) |k| try line.option(k);
            },
            .build => try line.add("build"),
            .state => {
                try s.project(c, r, problem);
                try s.do(c, &.{"state"}, r, problem);
                return;
            },
            .run => {
                const long = line.given("for");
                if (line.given("until")) |u| {
                    if (u != .string) return line.wrong("until", "text, such as \"lives=0\"");
                    try line.words.appendSlice(arena, &.{ "until", u.string });
                    if (long != null) try line.words.appendSlice(arena, &.{ "--within", try line.text("for") });
                } else {
                    if (long == null) return line.wrong("for", "a time: \"20ms\", \"5000\" (clocks) or \"3 pictures\"");
                    try line.add("run");
                    var parts = std.mem.tokenizeScalar(u8, try line.text("for"), ' ');
                    while (parts.next()) |x| try line.add(x);
                }
                try s.do(c, line.words.items, r, problem);
                if (line.given("picture")) |x| if (x == .bool and x.bool) try s.do(c, &.{"picture"}, r, problem);
                return;
            },
            .press => {
                const name = try line.text("name");
                if (line.given("hold")) |h| {
                    if (h != .bool) return line.wrong("hold", "true or false");
                    if (line.given("for") != null) return line.wrong("hold", "left out if there is \"for\"");
                    try line.words.appendSlice(arena, &.{ if (h.bool) "press" else "release", name });
                } else try line.words.appendSlice(arena, &.{ "press", name, "--for", if (line.given("for") != null) try line.text("for") else "100ms" });
            },
            .picture => {
                const of = if (line.given("of") != null) try line.text("of") else "screen";
                try line.add(if (std.mem.eql(u8, of, "window")) "window" else "picture");
                if (line.given("file") != null) try line.add(try line.text("file"));
            },
            .signals => {
                const find = line.given("find");
                if (line.given("read") != null) {
                    try line.add("read");
                    try line.all("read");
                    try s.do(c, line.words.items, r, problem);
                    if (find == null) return;
                    line.words = .empty;
                }
                try line.add("signals");
                if (find != null) try line.add(try line.text("find"));
                if (line.given("regex")) |x| if (x == .bool and x.bool) try line.add("--regex");
            },
            .waves => {
                try line.add("waves");
                try line.all("signals");
                for ([_][]const u8{ "before", "after" }) |k| try line.option(k);
            },
            .advice => try line.add("advice"),
            .update => {
                var u: update.Updater = .{ .io = s.io, .arena = arena, .environ = s.environ, .self = .cli, .problem = problem };
                const found = try u.look();
                const w = &r.text.writer;
                try w.writeAll(try update.describe(arena, &found));
                if (found.old.len == 0) return;
                const install = line.given("install") orelse Value{ .bool = false };
                if (install != .bool) return line.wrong("install", "true or false");
                if (!install.bool) return w.writeAll("Ask the person if you should install it. Then: update with install true\n");
                try w.writeAll(try u.install(&found));
                return w.writeAll("Say to the person: start your agent again, and the window if it is open, to use the new version\n");
            },
            .commands => {
                const lines = try line.list("lines");
                for (lines, 0..) |x, i| {
                    const w = &r.text.writer;
                    if (lines.len > 1) try w.print("$ {s}\n", .{x});
                    const typed = try words.split(arena, x);
                    if (typed.len == 0) continue;
                    const from: usize = if (std.mem.eql(u8, typed[0], "tishtrya")) 1 else 0;
                    if (typed.len > from and std.mem.eql(u8, typed[from], "help")) {
                        try w.writeAll(words.usage);
                        continue;
                    }
                    s.do(c, typed[from..], r, problem) catch |e| {
                        if (e != error.BadNetlist) return e;
                        if (i + 1 < lines.len) problem.text = try std.fmt.allocPrint(arena, "{s}\nThe {d} commands after it were not carried out.", .{ problem.text, lines.len - i - 1 });
                        return e;
                    };
                    if (c.stopped and i + 1 < lines.len) {
                        try w.print("The {d} commands after it were not carried out.\n", .{lines.len - i - 1});
                        return;
                    }
                }
                return;
            },
        }
        try s.do(c, line.words.items, r, problem);
    }

    /// Which files the agent has to change.
    fn project(s: *Server, c: *Call, r: *Result, problem: *nl.Problem) !void {
        const reply = try s.ask(c, .{ .verb = .state, .text = "", .json = "{\"do\":\"status\"}" }, problem);
        const v = try std.json.parseFromSliceLeaky(Value, r.arena, reply, .{});
        const w = &r.text.writer;
        if (textOf(v.object.get("project"))) |name| try w.print("project   {s} in {s}\n", .{ name, textOf(v.object.get("folder")) orelse "" });
        if (v.object.get("files")) |files| for (files.array.items) |f| try w.print("file      {s}\n", .{f.string});
        if (v.object.get("files_changed")) |x| if (x == .bool and x.bool) try w.writeAll("The VHDL was changed after this design was built: use build\n");
        if (textOf(v.object.get("message"))) |x| if (x.len != 0) try w.print("{s}\n", .{x});
    }

    /// Carries out one command, and adds its answer.
    fn do(s: *Server, c: *Call, typed: []const []const u8, r: *Result, problem: *nl.Problem) !void {
        const arena = r.arena;
        var given = typed;
        // Without a file, a picture is for the agent itself.
        const picture = typed.len != 0 and (std.mem.eql(u8, typed[0], "picture") or std.mem.eql(u8, typed[0], "window"));
        const own: ?[]const u8 = if (picture and typed.len == 1) own: {
            const folder = try host.Host.directory(arena, s.environ);
            std.Io.Dir.cwd().createDirPath(s.io, folder) catch {};
            break :own try std.fmt.allocPrint(arena, "{s}/agent-{d}.png", .{ folder, system.processId() });
        } else null;
        if (own) |path| given = try arena.dupe([]const u8, &.{ typed[0], path });
        defer if (own) |path| std.Io.Dir.cwd().deleteFile(s.io, path) catch {};

        // The next command of the agent must not depend on how long it thought about it.
        const begins = typed.len != 0 and for ([_][]const u8{ "open", "new", "build" }) |x| {
            if (std.mem.eql(u8, typed[0], x)) break true;
        } else typed.len > 1 and std.mem.eql(u8, typed[0], "board") and (std.mem.eql(u8, typed[1], "use") or std.mem.eql(u8, typed[1], "fix"));
        if (begins) given = try std.mem.concat(arena, []const u8, &.{ typed, &.{"--paused"} });

        const steps = try words.translate(s.io, arena, given, problem);
        const w = &r.text.writer;
        for (steps) |step| {
            const reply = try s.ask(c, step, problem);
            var said: std.Io.Writer.Allocating = .init(arena);
            const good = try words.show(arena, &said.writer, step.verb, reply);
            if (!good) {
                problem.text = std.mem.trimEnd(u8, said.written(), "\n");
                return error.BadNetlist;
            }
            if (own == null) try w.writeAll(said.written());
            if (begins) try w.writeAll("It stands still at clock 0\n");
            if (c.stopped and !c.cancelled) {
                try w.print("Stopped after {d} seconds, before the end: this design is slower than the real board. Run again to go on from here, or use shorter times.\n", .{patience_ms / 1000});
                return;
            }
        }
        if (picture) {
            const path = own orelse for (steps) |step| {
                const v = try std.json.parseFromSliceLeaky(Value, arena, step.json, .{});
                break textOf(v.object.get("file")).?;
            } else unreachable;
            const png = std.Io.Dir.cwd().readFileAlloc(s.io, path, arena, .limited(1 << 26)) catch |e| {
                problem.text = try std.fmt.allocPrint(arena, "cannot read {s}: {s}", .{ path, @errorName(e) });
                return error.BadNetlist;
            };
            const base64 = std.base64.standard.Encoder;
            const text = try arena.alloc(u8, base64.calcSize(png.len));
            try r.pictures.append(arena, base64.encode(text, png));
        }
    }

    /// Gives one command to the open board.  Starts one if this is what opens a design.
    fn ask(s: *Server, c: *Call, step: words.Step, problem: *nl.Problem) ![]const u8 {
        s.lock.lockUncancelable(s.io);
        c.runs = switch (step.verb) {
            .run, .until, .play, .press, .next, .back => true,
            else => false,
        };
        s.lock.unlock(s.io);
        // The one from before may be gone, if the person closed the window.
        if (s.connection) |x| {
            if (x.ask("{\"do\":\"status\"}")) |_| {} else |_| {
                x.close();
                s.connection = null;
                _ = s.connection_arena.reset(.retain_capacity);
            }
        }
        if (s.connection == null) {
            const lasting = s.connection_arena.allocator();
            const found = try client.Connection.open(s.io, lasting, s.environ) orelse switch (step.verb) {
                .open, .new => try client.start(s.io, lasting, s.environ, s.windowed, problem),
                else => if (client.needsBoard(step.verb)) {
                    problem.text = "no board is open. Use open or new_project first";
                    return error.BadNetlist;
                } else return client.alone(s.io, c.arena.allocator(), s.environ, step.json),
            };
            _ = try found.ask("{\"do\":\"hello\",\"who\":\"agent\"}");
            s.connection = found;
        }
        return s.connection.?.ask(step.json) catch {
            s.connection.?.close();
            s.connection = null;
            _ = s.connection_arena.reset(.retain_capacity);
            problem.text = "the window was closed. Open the design again with open";
            return error.BadNetlist;
        };
    }
};

/// Reads the input of a tool, and collects words.
const Line = struct {
    arena: Allocator,
    input: *const std.json.ObjectMap,
    problem: *nl.Problem,
    words: std.ArrayList([]const u8) = .empty,

    fn wrong(l: *Line, name: []const u8, what: []const u8) error{ OutOfMemory, BadNetlist } {
        l.problem.text = try std.fmt.allocPrint(l.arena, "\"{s}\" must be {s}", .{ name, what });
        return error.BadNetlist;
    }
    fn given(l: *Line, name: []const u8) ?Value {
        const v = l.input.get(name) orelse return null;
        return if (v == .null) null else v;
    }
    fn add(l: *Line, word: []const u8) !void {
        try l.words.append(l.arena, word);
    }
    fn text(l: *Line, name: []const u8) ![]const u8 {
        return switch (l.given(name) orelse return l.wrong(name, "there")) {
            .string => |x| x,
            .integer => |x| std.fmt.allocPrint(l.arena, "{d}", .{x}),
            .float => |x| std.fmt.allocPrint(l.arena, "{d}", .{x}),
            else => l.wrong(name, "text"),
        };
    }
    fn list(l: *Line, name: []const u8) ![]const []const u8 {
        const v = l.given(name) orelse return l.wrong(name, "a list");
        // Some agents give one text instead of a list.
        if (v == .string) return l.arena.dupe([]const u8, &.{v.string});
        if (v != .array or v.array.items.len == 0) return l.wrong(name, "a list of texts");
        const out = try l.arena.alloc([]const u8, v.array.items.len);
        for (out, v.array.items) |*to, x| to.* = if (x == .string) x.string else return l.wrong(name, "a list of texts");
        return out;
    }
    fn all(l: *Line, name: []const u8) !void {
        try l.words.appendSlice(l.arena, try l.list(name));
    }
    fn option(l: *Line, name: []const u8) !void {
        if (l.given(name) == null) return;
        try l.add(try std.fmt.allocPrint(l.arena, "--{s}", .{name}));
        try l.add(try l.text(name));
    }
};

fn textOf(v: ?Value) ?[]const u8 {
    const x = v orelse return null;
    return if (x == .string) x.string else null;
}

fn same(a: Value, b: Value) bool {
    if (a == .string and b == .string) return std.mem.eql(u8, a.string, b.string);
    return a == .integer and b == .integer and a.integer == b.integer;
}

pub fn run(io: std.Io, gpa: Allocator, environ: *const std.process.Environ.Map, args: []const [:0]const u8) !void {
    var s: Server = .{ .io = io, .gpa = gpa, .environ = environ, .windowed = client.hasDisplay(environ), .connection_arena = .init(gpa) };
    for (args) |a| if (std.mem.eql(u8, a, "--no-window")) {
        s.windowed = false;
    };
    update.tidy(io, s.connection_arena.allocator());
    (try std.Thread.spawn(.{}, Server.work, .{&s})).detach();
    (try std.Thread.spawn(.{}, Server.watch, .{&s})).detach();
    s.read() catch {};
    // The client is gone.  What it asked for last may still end, but a run does not go on.
    s.lock.lockUncancelable(s.io);
    s.ended = true;
    if (s.current) |c| if (c.runs) {
        c.stopped = true;
        s.pause();
    };
    s.wake.signal(s.io);
    s.lock.unlock(s.io);
    // work() ends the program after the last call.  A build that hangs does not keep it
    // alive, but an update is not left half done.
    while (true) {
        io.sleep(.fromSeconds(2), .awake) catch {};
        s.lock.lockUncancelable(s.io);
        const updates = if (s.current) |c| std.mem.eql(u8, c.name, "update") else false;
        s.lock.unlock(s.io);
        // The other threads still use what is here, so this does not return.
        if (!updates) std.process.exit(0);
    }
}

test "the inputs of all tools are JSON schemas" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    for (tools) |t| {
        const v = try std.json.parseFromSliceLeaky(Value, state.allocator(), t.input, .{});
        try std.testing.expectEqualStrings("object", v.object.get("type").?.string);
        // Longer ones are cut off by some clients.
        try std.testing.expect(t.text.len < 2000);
    }
}
