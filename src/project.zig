//! Projects: a folder with a file `tishtrya.zon` that says which VHDL files belong
//! together, which entity is the whole design, and which board it runs on.
//!
//!   my-game/
//!   ├── tishtrya.zon      this project
//!   ├── board.zon         its own copy of the board
//!   ├── game.vhd          the design (or the VHDL stays where it was)
//!   └── .tishtrya/        netlist.json and build.log, made again when the VHDL changes
//!
//! Somebody who opens VHDL files never has to write that file: the design, the files it
//! needs and the pin file are found (see vhdl.zig).  It is then put into Tishtrya's own
//! folder, and nothing is written next to the VHDL.
//!
//! Tishtrya's own folder is ~/.local/share/tishtrya (or TISHTRYA_HOME):
//!
//!   boards/*.zon     boards that the person added
//!   projects/        projects of VHDL files that were opened
//!   recent.zon       the last projects
//!   settings.zon     settings of the window
const std = @import("std");
const system = @import("system.zig");
const Allocator = std.mem.Allocator;
const Dir = std.Io.Dir;
const nl = @import("netlist.zig");
const analysis = @import("analysis.zig");
const board = @import("board.zig");
const fleeting = @import("fleeting.zig");
const import = @import("import.zig");
const pinfile = @import("pinfile.zig");
const template = @import("template.zig");
const unread = @import("unread.zig");
const vhdl = @import("vhdl.zig");
const tools = @import("tools.zig");
const Mode = @import("engine.zig").Mode;

const script = @embedFile("scripts/netlist.sh");
/// Boards that come with Tishtrya.
const own_boards = [_]struct { id: []const u8, text: []const u8 }{
    .{ .id = "de0-cv", .text = @embedFile("boards/de0-cv.zon") },
};
pub const file_name = "tishtrya.zon";
const made_board = "Made for this design";

/// What is in tishtrya.zon.  Paths are seen from its folder.
pub const File = struct {
    name: []const u8,
    /// The entity that is the whole design.
    top: []const u8 = "",
    files: []const []const u8 = &.{},
    /// The folder that the person opened.  Without it, the one that has all files.
    folder: ?[]const u8 = null,
    board: ?[]const u8 = null,
    /// Only if the names of the board and the design differ.
    pins: ?[]const u8 = null,
    /// Only without a board.
    clock: ?[]const u8 = null,
    mode: ?Mode = null,
    /// Shown as waves.
    signals: []const []const u8 = &.{},
    /// What the person corrected about a board from a pin file, see import.zig.
    low: []const u8 = "",
    high: []const u8 = "",
    first_digit: ?import.Side = null,
};

/// What a person asks for, in the window or on the command line.
pub const Request = struct {
    /// VHDL files, a folder, a project, a pin file, or a netlist.
    paths: []const []const u8 = &.{},
    name: ?[]const u8 = null,
    top: ?[]const u8 = null,
    /// The name of a board, a board file, or a pin file.  Empty for none.
    board: ?[]const u8 = null,
    pins: ?[]const u8 = null,
    clock: ?[]const u8 = null,
    mhz: ?u64 = null,
    mode: ?Mode = null,
    /// Corrections of the board, see import.zig.
    low: []const u8 = "",
    high: []const u8 = "",
    first_digit: ?import.Side = null,
};

/// The board that a design would get, as a table: for a person who wants to correct it
/// before the design runs.
pub const Setup = struct {
    board: []const u8 = "",
    rows: []const Row = &.{},
    /// Names of the digits from left to right.
    digits: []const []const u8 = &.{},
    first_digit: import.Side = .right,
    /// Where the order of the digits comes from.
    digits_why: Why = .guess,

    pub const Why = enum { you, file, name, code, guess, known, last, board };
    pub const Part = enum { clock, reset, button, @"switch", light, digit, turn, screen, nothing };
    pub const Row = struct {
        port: []const u8,
        part: Part,
        /// Of the chip, bit by bit
        pins: []const u8 = "",
        /// On while it is 0.  Null for what has no level.
        low: ?bool = null,
        hz: ?u64 = null,
        why: Why = .guess,
    };
};

pub const Recent = struct { dir: []const u8, name: []const u8, board: []const u8 = "", hz: u64 = 0, speed: f64 = 0, folder: []const u8 = "" };

/// What is in a folder, for a person who has to say which entity is the whole design.
pub const Survey = struct {
    folder: []const u8,
    /// Already a project of its own.
    project: bool = false,
    /// The likely one first, then others that nobody uses, then parts.
    entities: []const Entity,
    /// Pin files that can be read.
    pins: []const []const u8,

    pub const Entity = struct {
        name: []const u8,
        file: []const u8,
        /// So many files belong to it.
        files: usize,
        /// Another entity uses it.
        part: bool,
        /// The pin file that would be taken.
        pins: ?[]const u8 = null,
        /// The board from last time.
        board: ?[]const u8 = null,
    };
};

/// A VHDL file that is not like it was when the project was built last.
pub const Change = struct { file: []const u8, what: enum { changed, new, gone }, design: bool };
/// What stood in the files then.
const Seen = struct {
    /// The folder that was looked through, or nothing for the surroundings of one file.
    folder: []const u8 = "",
    files: []const One = &.{},
    const One = struct { file: []const u8, hash: u64, design: bool };
};

pub const Settings = struct { light: bool = false, agent_may_press: bool = true, editor: []const u8 = "", mode: ?Mode = null, gpu: []const u8 = "", sizes: f32 = 1, tools: tools.Chosen = .{} };

pub const BoardInfo = struct {
    id: []const u8,
    name: []const u8,
    hz: u64 = 0,
    buttons: usize = 0,
    switches: usize = 0,
    leds: usize = 0,
    digits: usize = 0,
    screen: bool = false,
    /// It comes with Tishtrya, so nobody can remove it.
    built_in: bool = false,
};

pub const Place = struct {
    io: std.Io,
    environ: *const std.process.Environ.Map,
    /// Tishtrya's own folder.
    home: []const u8,
    tools: tools.Chosen = .{},

    pub fn init(io: std.Io, arena: Allocator, environ: *const std.process.Environ.Map) !Place {
        const home = if (environ.get("TISHTRYA_HOME")) |d|
            try absolute(io, arena, d)
        else if (environ.get("XDG_DATA_HOME")) |d|
            try std.fs.path.join(arena, &.{ d, "tishtrya" })
        else
            try std.fs.path.join(arena, &.{ system.home(environ), ".local/share/tishtrya" });
        return .{ .io = io, .environ = environ, .home = home };
    }

    fn readZon(p: *const Place, T: type, arena: Allocator, name: []const u8, default: T) T {
        const path = std.fs.path.join(arena, &.{ p.home, name }) catch return default;
        const text = Dir.cwd().readFileAlloc(p.io, path, arena, .limited(1 << 24)) catch return default;
        return std.zon.parse.fromSliceAlloc(T, arena, arena.dupeZ(u8, text) catch return default, null, .{ .ignore_unknown_fields = true, .free_on_error = false }) catch default;
    }

    fn writeZon(p: *const Place, arena: Allocator, name: []const u8, value: anytype) !void {
        try Dir.cwd().createDirPath(p.io, p.home);
        try write(p.io, arena, try std.fs.path.join(arena, &.{ p.home, name }), value);
    }

    pub fn settings(p: *const Place, arena: Allocator) Settings {
        return p.readZon(Settings, arena, "settings.zon", .{});
    }
    pub fn saveSettings(p: *const Place, arena: Allocator, s: Settings) !void {
        try p.writeZon(arena, "settings.zon", s);
    }

    /// The last one first.  Projects that are gone are left out.
    pub fn recent(p: *const Place, arena: Allocator) ![]const Recent {
        var list: std.ArrayList(Recent) = .empty;
        for (p.readZon([]const Recent, arena, "recent.zon", &.{})) |r| {
            Dir.cwd().access(p.io, try std.fs.path.join(arena, &.{ r.dir, file_name }), .{}) catch continue;
            try list.append(arena, r);
        }
        return list.items;
    }

    pub fn remember(p: *const Place, arena: Allocator, r: Recent) !void {
        var list: std.ArrayList(Recent) = .empty;
        try list.append(arena, r);
        for (try p.recent(arena)) |x| {
            if (std.mem.eql(u8, x.dir, r.dir)) {
                if (r.speed == 0) list.items[0].speed = x.speed;
            } else if (list.items.len < 30) try list.append(arena, x);
        }
        try p.writeZon(arena, "recent.zon", list.items);
    }

    /// Takes a project out of the list.  Its files stay.
    /// By its folder or its name.  The files stay.
    pub fn forget(p: *const Place, arena: Allocator, which: []const u8, problem: *nl.Problem) !void {
        const all = try p.recent(arena);
        var list: std.ArrayList(Recent) = .empty;
        for (all) |x| if (!std.mem.eql(u8, x.dir, which) and !std.ascii.eqlIgnoreCase(x.name, std.fs.path.basename(which))) try list.append(arena, x);
        if (list.items.len == all.len) return fail(arena, problem, "there is no project called {s}", .{std.fs.path.basename(which)});
        try p.writeZon(arena, "recent.zon", list.items);
    }

    /// The sides of digits that the person corrected, on any board.
    fn knownDigits(p: *const Place, arena: Allocator) []const import.KnownDigits {
        return p.readZon([]const import.KnownDigits, arena, "digits.zon", &.{});
    }

    /// The next design on the same board has its digits the right way round at once.
    fn learnDigits(p: *const Place, arena: Allocator, zon: []const u8, first: import.Side) !void {
        var problem: nl.Problem = .{};
        const pins = try import.digitPins(arena, &(board.parseFile(arena, zon, &problem) catch return));
        if (pins.len == 0) return;
        var list: std.ArrayList(import.KnownDigits) = .empty;
        try list.append(arena, .{ .pins = pins, .first = first });
        for (p.knownDigits(arena)) |x| if (!std.ascii.eqlIgnoreCase(x.pins, pins)) try list.append(arena, x);
        try p.writeZon(arena, "digits.zon", list.items);
    }

    /// What open() would do with the same request, without doing it.
    pub fn setup(p: *const Place, arena: Allocator, q: *const Request, problem: *nl.Problem) !Setup {
        const paths = try arena.alloc([]const u8, q.paths.len);
        for (paths, q.paths) |*to, from| {
            to.* = try absolute(p.io, arena, from);
            if (!exists(p.io, to.*)) return fail(arena, problem, "there is no {s}", .{from});
        }
        if (paths.len == 0) return fail(arena, problem, "which folder?", .{});
        const c = try p.collect(arena, paths, q.top, problem);
        const top = q.top orelse try p.likelyTop(arena, &c, try vhdl.tops(arena, c.files, c.chosen)) orelse
            return fail(arena, problem, "none of these files has an entity with ports that is not part of another one", .{});
        const needed = try vhdl.needed(arena, c.files, top, c.chosen);
        const home_of = homeOf(c.files, needed, top);
        var texts: std.ArrayList([]const u8) = .empty;
        for (needed) |f| try texts.append(arena, Dir.cwd().readFileAlloc(p.io, f, arena, .limited(1 << 26)) catch continue);
        const ports = try vhdl.ports(arena, texts.items, top);
        const own_dir = try std.fs.path.join(arena, &.{ paths[0], file_name });
        const last: ?Project = if (exists(p.io, own_dir)) try p.load(arena, own_dir, problem) else p.load(arena, try p.dirOf(arena, top, home_of), problem) catch |e| if (e == error.OutOfMemory) return e else null;

        // Which board, in the order of find()
        var pin_file: ?[]const u8 = null;
        var name = q.board;
        if (name == null and c.given_pins) name = c.pins[0];
        if (name == null) if (last) |l| if (l.file.board) |b| {
            var project = l;
            try project.knownOrder(arena);
            const text = Dir.cwd().readFileAlloc(p.io, try l.path(arena, b), arena, .limited(1 << 24)) catch "";
            if (text.len != 0) return table(arena, text, &.{}, .last, ports, problem);
        };
        if (name == null and c.pins.len != 0) name = pick(try p.usablePins(arena, c.pins), &.{ std.fs.path.stem(home_of), top });
        if (name) |n| if (n.len != 0) {
            if (pinfile.formatOf(n) == null) return table(arena, try p.boardText(arena, n, problem), &.{}, .board, ports, problem);
            pin_file = try absolute(p.io, arena, n);
        };

        const all = try arena.alloc(nl.Port, ports.len);
        for (all, ports) |*to, x| {
            const bits = try arena.alloc(nl.Bit, x.width);
            @memset(bits, @enumFromInt(0));
            to.* = .{ .name = x.name, .input = x.input, .bits = bits };
        }
        const o: import.Options = .{
            .name = if (pin_file) |f| std.fs.path.stem(f) else made_board,
            .otherwise_mhz = 50,
            .mhz = q.mhz,
            .ports = all,
            .tested = try vhdl.tested(arena, texts.items),
            .known = p.knownDigits(arena),
        };
        const made = if (pin_file) |f| try import.makeFromFile(p.io, arena, f, &o, problem) else made: {
            var clocks: std.ArrayList([]const u8) = .empty;
            for (ports) |x| if (x.clock) try clocks.append(arena, x.name);
            const n: nl.Netlist = .{ .top = top, .ports = all, .cells = &.{}, .names = &.{}, .signals = &.{}, .initial = &.{} };
            break :made try import.makeFromDesign(arena, &n, clocks.items, &o, problem);
        };
        return table(arena, made.zon, made.reasons, .guess, ports, problem);
    }

    /// A board file as a table.  `reasons` are for its parts, `otherwise` for the rest.
    fn table(arena: Allocator, zon: []const u8, reasons: []const import.Reason, otherwise: Setup.Why, ports: []const vhdl.Port, problem: *nl.Problem) !Setup {
        const f = try board.parseFile(arena, zon, problem);
        const Table = struct {
            arena: Allocator,
            f: *const board.File,
            reasons: []const import.Reason,
            otherwise: Setup.Why,
            rows: std.ArrayList(Setup.Row) = .empty,

            fn why(t: *@This(), port: []const u8) Setup.Why {
                for (t.reasons) |r| if (std.ascii.eqlIgnoreCase(r.port, port)) switch (r.why) {
                    inline else => |x| return @field(Setup.Why, @tagName(x)),
                };
                return t.otherwise;
            }

            fn add(t: *@This(), part: Setup.Part, pin: []const u8, low: ?bool, hz: ?u64) !void {
                const port = pin[0 .. std.mem.indexOfScalar(u8, pin, '[') orelse pin.len];
                for (t.rows.items) |x| if (std.ascii.eqlIgnoreCase(x.port, port)) return;
                var places: []const u8 = "";
                var names = std.mem.tokenizeScalar(u8, port, ',');
                while (names.next()) |one| for (t.f.locations) |l| {
                    const base = l.pin[0 .. std.mem.indexOfScalar(u8, l.pin, '[') orelse l.pin.len];
                    if (std.ascii.eqlIgnoreCase(base, one)) places = try std.fmt.allocPrint(t.arena, "{s}{s}{s}", .{ places, if (places.len == 0) "" else " ", l.at });
                };
                try t.rows.append(t.arena, .{ .port = port, .part = part, .pins = places, .low = low, .hz = hz, .why = t.why(port) });
            }
        };
        var t: Table = .{ .arena = arena, .f = &f, .reasons = reasons, .otherwise = otherwise };
        for (f.clocks) |x| try t.add(.clock, x.pin, null, x.hz);
        if (f.reset) |x| try t.add(.reset, x.pin, x.active == .low, null);
        for (f.buttons) |x| try t.add(.button, x.pin, x.active == .low, null);
        for (f.switches) |x| try t.add(.@"switch", x.pin, x.active == .low, null);
        for (f.leds) |x| try t.add(.light, x.pin, x.active == .low, null);
        for (f.digits) |x| {
            try t.add(.digit, x.pin, x.active == .low, null);
            if (x.select) |s| try t.add(.turn, s, x.select_active == .low, null);
        }
        if (f.screen) |s| for ([_][]const u8{ s.hsync, s.vsync, s.red, s.green, s.blue }) |x| try t.add(.screen, x, null, null);

        // Of a pin file with every pin of a board, only what this design has.  With other
        // names than the design, all of it.
        const used = struct {
            fn used(names: []const u8, list: []const vhdl.Port) bool {
                var all = std.mem.tokenizeScalar(u8, names, ',');
                while (all.next()) |n| for (list) |x| if (std.ascii.eqlIgnoreCase(x.name, n)) return true;
                return false;
            }
        }.used;
        var rows: std.ArrayList(Setup.Row) = .empty;
        for (t.rows.items) |r| if (used(r.port, ports)) try rows.append(arena, r);
        const same = rows.items.len != 0;
        if (same) {
            next: for (ports) |x| {
                for (rows.items) |r| if (used(r.port, &.{x})) continue :next;
                try rows.append(arena, .{ .port = x.name, .part = .nothing });
            }
        } else rows = t.rows;

        var names: std.ArrayList([]const u8) = .empty;
        var i = f.digits.len;
        while (i > 0) {
            i -= 1;
            const d = &f.digits[i];
            const name = d.select orelse d.pin[0 .. std.mem.indexOfScalar(u8, d.pin, ',') orelse d.pin.len];
            if (!same or used(name[0 .. std.mem.indexOfScalar(u8, name, '[') orelse name.len], ports)) try names.append(arena, name);
        }
        return .{
            .board = f.name,
            .rows = rows.items,
            .digits = names.items,
            .first_digit = if (f.digits.len == 0) .right else import.sideOf(f.digits),
            .digits_why = if (f.digits.len != 0 and f.digits[0].select == null and reasons.len != 0) .name else t.why(import.first_digit_name),
        };
    }

    // Boards

    pub fn boards(p: *const Place, arena: Allocator) ![]const BoardInfo {
        var list: std.ArrayList(BoardInfo) = .empty;
        for (own_boards) |b| if (describe(arena, b.id, b.text, true)) |x| try list.append(arena, x);
        const path = try std.fs.path.join(arena, &.{ p.home, "boards" });
        var dir = Dir.cwd().openDir(p.io, path, .{ .iterate = true }) catch return list.items;
        defer dir.close(p.io);
        var files = dir.iterate();
        const start = list.items.len;
        while (try files.next(p.io)) |f| {
            if (!std.mem.endsWith(u8, f.name, ".zon")) continue;
            const text = dir.readFileAlloc(p.io, f.name, arena, .limited(1 << 24)) catch continue;
            if (describe(arena, try arena.dupe(u8, f.name[0 .. f.name.len - 4]), text, false)) |x| try list.append(arena, x);
        }
        std.mem.sort(BoardInfo, list.items[start..], {}, struct {
            fn earlier(_: void, a: BoardInfo, b: BoardInfo) bool {
                return std.ascii.lessThanIgnoreCase(a.name, b.name);
            }
        }.earlier);
        return list.items;
    }

    fn describe(arena: Allocator, id: []const u8, text: []const u8, built_in: bool) ?BoardInfo {
        var problem: nl.Problem = .{};
        const f = board.parseFile(arena, text, &problem) catch return null;
        return .{ .id = id, .name = f.name, .hz = if (f.clocks.len != 0) f.clocks[0].hz else 0, .buttons = f.buttons.len, .switches = f.switches.len, .leds = f.leds.len, .digits = f.digits.len, .screen = f.screen != null, .built_in = built_in };
    }

    /// The text of a board file: by its name, or by its path.
    pub fn boardText(p: *const Place, arena: Allocator, name: []const u8, problem: *nl.Problem) ![]const u8 {
        if (std.ascii.endsWithIgnoreCase(name, ".zon")) return Dir.cwd().readFileAlloc(p.io, name, arena, .limited(1 << 24)) catch |e|
            fail(arena, problem, "cannot read {s}: {s}", .{ name, @errorName(e) });
        const list = try p.boards(arena);
        for (list) |b| if (std.ascii.eqlIgnoreCase(b.id, name) or std.ascii.eqlIgnoreCase(b.name, name)) {
            if (b.built_in) for (own_boards) |x| if (std.mem.eql(u8, x.id, b.id)) return x.text;
            const path = try std.fmt.allocPrint(arena, "{s}/boards/{s}.zon", .{ p.home, b.id });
            return Dir.cwd().readFileAlloc(p.io, path, arena, .limited(1 << 24)) catch |e|
                fail(arena, problem, "cannot read {s}: {s}", .{ path, @errorName(e) });
        };
        const names = try arena.alloc([]const u8, list.len);
        for (names, list) |*n, b| n.* = b.id;
        return fail(arena, problem, "there is no board called {s}. There are: {s}. A .zon or a pin file is possible too", .{ name, try std.mem.join(arena, ", ", names) });
    }

    /// Puts a board into the list of boards.  Returns its id.
    pub fn addBoard(p: *const Place, arena: Allocator, name: []const u8, zon: []const u8, replace: bool, problem: *nl.Problem) ![]const u8 {
        const f = try board.parseFile(arena, zon, problem);
        const id = try slug(arena, name);
        for (own_boards) |b| if (std.mem.eql(u8, b.id, id)) return fail(arena, problem, "{s} comes with Tishtrya; choose another name", .{id});
        const dir = try std.fs.path.join(arena, &.{ p.home, "boards" });
        try Dir.cwd().createDirPath(p.io, dir);
        const path = try std.fmt.allocPrint(arena, "{s}/{s}.zon", .{ dir, id });
        if (!replace and exists(p.io, path)) return fail(arena, problem, "there is already a board called {s}", .{id});
        Dir.cwd().writeFile(p.io, .{ .sub_path = path, .data = zon }) catch |e| return fail(arena, problem, "cannot write {s}: {s}", .{ path, @errorName(e) });
        _ = f;
        return id;
    }

    pub fn removeBoard(p: *const Place, arena: Allocator, id: []const u8, problem: *nl.Problem) !void {
        const path = try std.fmt.allocPrint(arena, "{s}/boards/{s}.zon", .{ p.home, try slug(arena, id) });
        Dir.cwd().deleteFile(p.io, path) catch return fail(arena, problem, "there is no added board called {s}", .{id});
    }

    // Projects

    pub fn load(p: *const Place, arena: Allocator, path: []const u8, problem: *nl.Problem) !Project {
        const full = try absolute(p.io, arena, path);
        const dir = if (std.mem.eql(u8, std.fs.path.basename(full), file_name)) std.fs.path.dirname(full).? else full;
        const file = try std.fs.path.join(arena, &.{ dir, file_name });
        const text = Dir.cwd().readFileAlloc(p.io, file, arena, .limited(1 << 24)) catch |e|
            return fail(arena, problem, "cannot read {s}: {s}", .{ file, @errorName(e) });
        var diagnostics: std.zon.parse.Diagnostics = .{};
        const f = std.zon.parse.fromSliceAlloc(File, arena, try arena.dupeZ(u8, text), &diagnostics, .{ .free_on_error = false }) catch |e| {
            if (e == error.OutOfMemory) return error.OutOfMemory;
            return fail(arena, problem, "{s}:{f}", .{ file, &diagnostics });
        };
        return .{ .place = p.*, .dir = dir, .file = f };
    }

    /// Finds or makes the project that the person means.
    pub fn open(p: *const Place, arena: Allocator, q: *const Request, problem: *nl.Problem) !Project {
        const paths = try arena.alloc([]const u8, q.paths.len);
        for (paths, q.paths) |*to, from| {
            to.* = try absolute(p.io, arena, from);
            if (!exists(p.io, to.*)) {
                // Maybe the name of a project
                for (try p.recent(arena)) |r| if (std.ascii.eqlIgnoreCase(r.name, from)) {
                    to.* = r.dir;
                    break;
                } else {} else return fail(arena, problem, "there is no file or project called {s}", .{from});
            }
        }
        if (paths.len == 0) return fail(arena, problem, "which files?", .{});

        const first = paths[0];
        const in_folder = try std.fs.path.join(arena, &.{ first, file_name });
        var project: Project = if (std.mem.eql(u8, std.fs.path.basename(first), file_name) or exists(p.io, in_folder)) own: {
            var x = try p.load(arena, first, problem);
            if (q.top) |top| if (!std.ascii.eqlIgnoreCase(top, x.file.top)) {
                // Another entity needs other files.
                const c = try p.collect(arena, &.{x.dir}, null, problem);
                const list = try arena.dupe([]const u8, try vhdl.needed(arena, c.files, top, &.{}));
                for (list) |*l| if (std.mem.startsWith(u8, l.*, x.dir)) {
                    l.* = std.mem.trimStart(u8, l.*[x.dir.len..], "/");
                };
                x.file.files = list;
            };
            break :own x;
        } else if (std.mem.endsWith(u8, first, ".json"))
            .{ .place = p.*, .dir = "", .file = .{ .name = std.fs.path.stem(first) }, .ready = first }
        else
            try p.find(arena, paths, q, problem);

        try project.knownOrder(arena);
        if (q.name) |x| project.file.name = x;
        if (q.top) |x| project.file.top = x;
        if (q.mode) |x| project.file.mode = x;
        if (q.clock) |x| project.file.clock = x;
        if (q.board) |x| if (x.len != 0) try project.setBoard(arena, x, q.mhz, problem) else {
            project.file.board = null;
            project.file.pins = null;
            project.forgetCorrections();
        };
        // The board of a pin file is made again after the build, so then they only wait.
        const waits = project.pin_file != null or project.file.board == null;
        if (q.low.len != 0 or q.high.len != 0 or q.first_digit != null or (q.mhz != null and !waits and project.dir.len != 0)) {
            if (!waits) try project.correct(arena, q.low, q.high, q.first_digit, q.mhz, problem) else {
                try project.addCorrections(arena, q.low, q.high, q.first_digit);
                project.mhz = q.mhz;
                if (q.first_digit) |side| if (project.pin_file != null) try p.learnDigits(arena, try p.boardText(arena, try project.path(arena, project.file.board.?), problem), side);
            }
        }
        if (waits) project.mhz = q.mhz;
        if (q.pins) |x| project.file.pins = try absolute(p.io, arena, x);
        try project.save(arena);
        return project;
    }

    /// The VHDL and pin files that somebody meant.
    const Collection = struct { chosen: []const []const u8, files: []const vhdl.File, pins: []const []const u8, given_pins: bool, folder: ?[]const u8 };

    fn collect(p: *const Place, arena: Allocator, paths: []const []const u8, top: ?[]const u8, problem: *nl.Problem) !Collection {
        var chosen: std.ArrayList([]const u8) = .empty;
        var all: std.ArrayList([]const u8) = .empty;
        var pins: std.ArrayList([]const u8) = .empty;
        var folder: ?[]const u8 = null;
        for (paths) |path| {
            if (vhdl.isVhdl(path)) {
                try chosen.append(arena, path);
            } else if (pinfile.formatOf(path) != null) {
                try pins.append(arena, path);
            } else if (isDir(p.io, path)) {
                if (folder == null) folder = path;
                try p.gather(arena, path, 0, &all, &pins);
            } else return fail(arena, problem, "{s} is not a VHDL file, a pin file, a folder or a project", .{path});
        }
        const given_pins = pins.items.len != 0 and folder == null;
        var unused: std.ArrayList([]const u8) = .empty;
        const pins_too = if (given_pins) &unused else &pins;
        // What the chosen files need is often next to them.
        if (folder == null) for (paths) |path| {
            try p.gather(arena, std.fs.path.dirname(path) orelse continue, max_depth, &all, pins_too);
        };
        for (chosen.items) |c| if (!has(all.items, c)) try all.append(arena, c);
        if (all.items.len == 0) return fail(arena, problem, "there are no VHDL files in {s}", .{folder orelse std.fs.path.dirname(paths[0]) orelse paths[0]});

        var files: std.ArrayList(vhdl.File) = .empty;
        try p.scan(arena, all.items, &files, problem);
        // Or in the folders below, or beside: rtl/top.vhd with rtl/utils/types.vhd or core/fsm.vhd.
        if (folder == null) for ([_]bool{ false, true }) |above| {
            const names = try vhdl.tops(arena, files.items, chosen.items);
            const now = top orelse if (names.len != 0) names[0] else break;
            if (try vhdl.complete(arena, files.items, now, chosen.items)) break;
            for (paths) |path| {
                const dir = std.fs.path.dirname(path) orelse continue;
                const from = if (above) std.fs.path.dirname(dir) orelse continue else dir;
                // Never through everything that the person has.
                if (p.isAboveHome(from)) continue;
                try p.gather(arena, from, 0, &all, pins_too);
            }
            try p.scan(arena, all.items, &files, problem);
        };
        return .{ .chosen = chosen.items, .files = files.items, .pins = pins.items, .given_pins = given_pins, .folder = folder };
    }

    /// Reads those that are new in the list.
    fn scan(p: *const Place, arena: Allocator, paths: []const []const u8, files: *std.ArrayList(vhdl.File), problem: *nl.Problem) !void {
        for (paths[files.items.len..]) |path| {
            const text = Dir.cwd().readFileAlloc(p.io, path, arena, .limited(1 << 26)) catch |e|
                return fail(arena, problem, "cannot read {s}: {s}", .{ path, @errorName(e) });
            try files.append(arena, try vhdl.scan(arena, path, text));
        }
    }

    /// The home folder itself, or one that contains it.
    fn isAboveHome(p: *const Place, dir: []const u8) bool {
        const home = system.home(p.environ);
        return dir.len <= 1 or std.mem.startsWith(u8, home, dir) and (home.len == dir.len or home[dir.len] == '/');
    }

    /// Quartus writes the name of the design into its pin file.
    fn likelyTop(p: *const Place, arena: Allocator, c: *const Collection, tops: []const []const u8) !?[]const u8 {
        for (c.pins) |path| if (try p.topIn(arena, path)) |t| for (tops) |x| {
            if (!std.ascii.eqlIgnoreCase(x, t)) continue;
            // Somebody who opens one file does not mean what a pin file beside it is for.
            if (c.chosen.len == 0 or has(c.chosen, homeOf(c.files, try vhdl.needed(arena, c.files, x, c.chosen), x))) return x;
        };
        return if (tops.len != 0) tops[0] else null;
    }

    /// The file with this entity.
    fn homeOf(files: []const vhdl.File, needed: []const []const u8, top: []const u8) []const u8 {
        for (files) |f| {
            if (!has(needed, f.path)) continue;
            for (f.units) |u| if (std.ascii.eqlIgnoreCase(u.name, top)) return f.path;
        }
        return files[0].path;
    }

    /// The same files give the same project again.
    fn dirOf(p: *const Place, arena: Allocator, top: []const u8, home_of: []const u8) ![]const u8 {
        return std.fmt.allocPrint(arena, "{s}/projects/{s}-{x}", .{ p.home, try slug(arena, top), @as(u32, @truncate(std.hash.Wyhash.hash(0, home_of))) });
    }

    /// Shows what could be opened, without opening it.
    pub fn survey(p: *const Place, arena: Allocator, given: []const []const u8, problem: *nl.Problem) !Survey {
        if (given.len == 0) return fail(arena, problem, "which folder?", .{});
        const paths = try arena.alloc([]const u8, given.len);
        for (paths, given) |*to, from| {
            to.* = try absolute(p.io, arena, from);
            if (!exists(p.io, to.*)) return fail(arena, problem, "there is no {s}", .{from});
        }
        const c = try p.collect(arena, paths, null, problem);
        const pins = try p.usablePins(arena, c.pins);
        const tops = try vhdl.tops(arena, c.files, c.chosen);
        var names: std.ArrayList([]const u8) = .empty;
        if (try p.likelyTop(arena, &c, tops)) |x| try names.append(arena, x);
        try names.appendSlice(arena, tops);
        for (c.files) |*f| for (f.units) |u| if (u.entity and u.ports) try names.append(arena, u.shown);
        var list: std.ArrayList(Survey.Entity) = .empty;
        next: for (names.items, 0..) |name, i| {
            for (names.items[0..i]) |x| if (std.ascii.eqlIgnoreCase(x, name)) continue :next;
            const needed = try vhdl.needed(arena, c.files, name, c.chosen);
            const file = homeOf(c.files, needed, name);
            const last = p.load(arena, try p.dirOf(arena, name, file), problem) catch |e| if (e == error.OutOfMemory) return e else null;
            try list.append(arena, .{
                .name = name,
                .file = file,
                .files = needed.len,
                .part = !has(tops, name),
                .pins = if (pins.len == 0) null else pick(pins, &.{ std.fs.path.stem(file), name }),
                .board = board: {
                    const x = &(last orelse break :board null);
                    const zon = Dir.cwd().readFileAlloc(p.io, try x.path(arena, x.file.board orelse break :board null), arena, .limited(1 << 24)) catch break :board null;
                    break :board (describe(arena, "", zon, false) orelse break :board null).name;
                },
            });
        }
        if (list.items.len == 0) return fail(arena, problem, "none of the VHDL files in {s} has an entity with ports", .{c.folder orelse paths[0]});
        return .{
            .folder = c.folder orelse std.fs.path.dirname(paths[0]) orelse "/",
            .project = c.folder != null and exists(p.io, try std.fs.path.join(arena, &.{ paths[0], file_name })),
            .entities = list.items,
            .pins = pins,
        };
    }

    /// A project of VHDL files that stay where they are.
    fn find(p: *const Place, arena: Allocator, paths: []const []const u8, q: *const Request, problem: *nl.Problem) !Project {
        const c = try p.collect(arena, paths, q.top, problem);
        const top = q.top orelse try p.likelyTop(arena, &c, try vhdl.tops(arena, c.files, c.chosen)) orelse
            return fail(arena, problem, "none of these files has an entity with ports that is not part of another one", .{});
        const needed = try vhdl.needed(arena, c.files, top, c.chosen);
        const home_of = homeOf(c.files, needed, top);
        const dir = try p.dirOf(arena, top, home_of);
        var project: Project = if (exists(p.io, try std.fs.path.join(arena, &.{ dir, file_name })))
            try p.load(arena, dir, problem)
        else
            .{ .place = p.*, .dir = dir, .file = .{ .name = top } };
        project.file.top = top;
        project.file.files = needed;
        if (c.folder) |x| project.file.folder = x;
        if (q.board == null and c.pins.len != 0 and (c.given_pins or project.file.board == null)) {
            if (pick(try p.usablePins(arena, c.pins), &.{ std.fs.path.stem(home_of), top })) |path| {
                try project.setBoard(arena, path, q.mhz, problem);
                project.board_found = !c.given_pins;
            } else if (c.given_pins) try project.setBoard(arena, c.pins[0], q.mhz, problem);
        } else if (c.given_pins and q.board != null) project.file.pins = c.pins[0];
        return project;
    }

    /// Some tools write files of their own that only have the same ending, so each is tried.
    fn usablePins(p: *const Place, arena: Allocator, paths: []const []const u8) ![]const []const u8 {
        var usable: std.ArrayList([]const u8) = .empty;
        for (paths) |path| {
            var problem: nl.Problem = .{};
            _ = import.makeFromFile(p.io, arena, path, &.{ .name = "x", .otherwise_mhz = 50 }, &problem) catch |e| {
                if (e == error.OutOfMemory) return e;
                continue;
            };
            try usable.append(arena, path);
        }
        return usable.items;
    }

    /// Of several pin files the one that is called like the design or its file.  Without
    /// that, and if more than one could be meant, only the person knows which.
    fn pick(usable: []const []const u8, names: []const []const u8) ?[]const u8 {
        for (names) |name| for (usable) |x| if (std.ascii.eqlIgnoreCase(std.fs.path.stem(x), name)) return x;
        return if (usable.len == 1) usable[0] else null;
    }

    const max_depth = 5;

    /// All VHDL and pin files of a folder.
    fn gather(p: *const Place, arena: Allocator, path: []const u8, depth: u32, files: *std.ArrayList([]const u8), pins: *std.ArrayList([]const u8)) !void {
        var dir = Dir.cwd().openDir(p.io, path, .{ .iterate = true }) catch return;
        defer dir.close(p.io);
        var list = dir.iterate();
        while (try list.next(p.io)) |f| {
            if (f.name[0] == '.') continue;
            const full = try std.fs.path.join(arena, &.{ path, f.name });
            if (f.kind == .directory) {
                if (depth < max_depth) try p.gather(arena, full, depth + 1, files, pins);
            } else if (vhdl.isVhdl(f.name)) {
                if (!has(files.items, full)) try files.append(arena, full);
            } else if (pinfile.formatOf(f.name) != null) {
                if (!has(pins.items, full)) try pins.append(arena, full);
            }
        }
    }

    fn topIn(p: *const Place, arena: Allocator, path: []const u8) !?[]const u8 {
        if (pinfile.formatOf(path) != .qsf) return null;
        const text = Dir.cwd().readFileAlloc(p.io, path, arena, .limited(1 << 24)) catch return null;
        const at = std.mem.indexOf(u8, text, "TOP_LEVEL_ENTITY") orelse return null;
        var words = std.mem.tokenizeAny(u8, text[at..], " \t\r\n\"");
        _ = words.next();
        return words.next();
    }

    pub const New = struct { name: []const u8, folder: ?[]const u8 = null, board: []const u8 = "de0-cv", example: template.Example = .lights };

    /// Where new projects go if nobody says where.
    pub fn projects(p: *const Place, arena: Allocator) ![]const u8 {
        if (p.environ.get("TISHTRYA_PROJECTS")) |d| return absolute(p.io, arena, d);
        return std.fs.path.join(arena, &.{ system.home(p.environ), "Tishtrya" });
    }

    /// `name`, with a number if there is already a project like that.
    pub fn freeName(p: *const Place, arena: Allocator, name: []const u8) ![]const u8 {
        const parent = try p.projects(arena);
        var free = name;
        var n: u32 = 2;
        while (exists(p.io, try std.fs.path.join(arena, &.{ parent, try slug(arena, free) }))) : (n += 1)
            free = try std.fmt.allocPrint(arena, "{s} {d}", .{ name, n });
        return free;
    }

    /// A new folder with a small design that already works on the board.
    pub fn create(p: *const Place, arena: Allocator, q: *const New, problem: *nl.Problem) !Project {
        const id = try slug(arena, q.name);
        if (id.len == 0) return fail(arena, problem, "a project needs a name", .{});
        const parent = if (q.folder) |f| try absolute(p.io, arena, f) else try p.projects(arena);
        const dir = try std.fs.path.join(arena, &.{ parent, id });
        if (exists(p.io, dir)) return fail(arena, problem, "{s} already exists", .{dir});
        var project: Project = .{ .place = p.*, .dir = dir, .file = .{ .name = q.name } };
        // First everything that can go wrong
        const zon = if (pinfile.formatOf(q.board) != null)
            (try import.makeFromFile(p.io, arena, q.board, &.{ .name = std.fs.path.stem(q.board), .otherwise_mhz = 50 }, problem)).zon
        else
            try p.boardText(arena, q.board, problem);
        const f = try board.parseFile(arena, zon, problem);
        const top = try identifier(arena, id);
        const text = try template.write(arena, top, &f, q.example, problem);
        Dir.cwd().createDirPath(p.io, dir) catch |e| return fail(arena, problem, "cannot make {s}: {s}", .{ dir, @errorName(e) });
        const vhd = try std.fmt.allocPrint(arena, "{s}.vhd", .{top});
        try Dir.cwd().writeFile(p.io, .{ .sub_path = try project.path(arena, vhd), .data = text });
        try Dir.cwd().writeFile(p.io, .{ .sub_path = try project.path(arena, "board.zon"), .data = zon });
        project.file.board = "board.zon";
        project.file.top = top;
        project.file.files = try arena.dupe([]const u8, &.{vhd});
        try project.save(arena);
        return project;
    }
};

pub const Project = struct {
    place: Place,
    /// Empty for a netlist without a project.
    dir: []const u8,
    file: File,
    /// A netlist that somebody else made.
    ready: ?[]const u8 = null,
    /// Its new board comes from this one.
    pin_file: ?[]const u8 = null,
    mhz: ?u64 = null,
    /// The board comes from a pin file that was only lying around.
    board_found: bool = false,
    /// What the person should know about its new board.
    note: []const u8 = "",
    /// The files as compare() found them.
    seen: Seen = .{},

    pub fn path(p: *const Project, arena: Allocator, name: []const u8) ![]const u8 {
        return if (std.fs.path.isAbsolute(name) or p.dir.len == 0) name else std.fs.path.join(arena, &.{ p.dir, name });
    }

    /// Finds the files again, because a design may use others by now, and compares them
    /// with those of the last build.  Null if there was none.
    pub fn compare(p: *Project, arena: Allocator) !?[]const Change {
        if (p.dir.len == 0 or p.ready != null or p.file.files.len == 0) return null;
        const io = p.place.io;
        var paths: std.ArrayList([]const u8) = .empty;
        for (p.file.files) |f| {
            const full = try p.path(arena, f);
            if (exists(io, full)) try paths.append(arena, full);
        }
        const preferred = paths.items;
        const own = !std.fs.path.isAbsolute(p.file.files[0]);
        const whole: ?[]const u8 = if (own) p.dir else if (p.file.folder) |f| (if (isDir(io, f)) f else null) else null;
        var problem: nl.Problem = .{};
        const c = p.place.collect(arena, if (whole) |w| &.{w} else preferred, p.file.top, &problem) catch |e| return if (e == error.OutOfMemory) e else null;
        const needed = try vhdl.needed(arena, c.files, p.file.top, preferred);
        // Without its top entity, the person has to say what they mean.
        if (needed.len != 0) {
            const list = try arena.dupe([]const u8, needed);
            if (own) for (list) |*l| {
                l.* = std.mem.trimStart(u8, l.*[p.dir.len..], "/");
            };
            p.file.files = list;
        }
        const now = try arena.alloc(Seen.One, c.files.len);
        for (now, c.files) |*to, f| to.* = .{ .file = f.path, .hash = f.hash, .design = has(needed, f.path) };
        p.seen = .{ .folder = whole orelse "", .files = now };

        const text = Dir.cwd().readFileAlloc(io, try p.path(arena, seen_name), arena, .limited(1 << 24)) catch return null;
        const seen = std.zon.parse.fromSliceAlloc(Seen, arena, try arena.dupeZ(u8, text), null, .{ .ignore_unknown_fields = true, .free_on_error = false }) catch return null;
        const old = seen.files;
        // Files that only were not looked at last time are not new.
        const same_place = std.mem.eql(u8, seen.folder, p.seen.folder);
        var changes: std.ArrayList(Change) = .empty;
        for (now) |n| {
            const before = for (old) |o| {
                if (std.mem.eql(u8, o.file, n.file)) break o;
            } else {
                if (same_place or n.design) try changes.append(arena, .{ .file = n.file, .what = .new, .design = n.design });
                continue;
            };
            if (before.hash != n.hash) try changes.append(arena, .{ .file = n.file, .what = .changed, .design = n.design });
        }
        for (old) |o| for (now) |n| {
            if (std.mem.eql(u8, o.file, n.file)) break;
        } else if (same_place or !exists(io, o.file)) try changes.append(arena, .{ .file = o.file, .what = .gone, .design = o.design });
        std.mem.sort(Change, changes.items, {}, struct {
            fn first(_: void, a: Change, b: Change) bool {
                return if (a.design != b.design) a.design else std.mem.lessThan(u8, a.file, b.file);
            }
        }.first);
        return changes.items;
    }

    const seen_name = ".tishtrya/seen.zon";

    /// From now on these files are the ones to compare with.
    pub fn remember(p: *const Project, arena: Allocator) !void {
        if (p.seen.files.len != 0) try write(p.place.io, arena, try p.path(arena, seen_name), p.seen);
    }

    /// Where the person has it: file windows begin there.
    pub fn folder(p: *const Project, arena: Allocator) ![]const u8 {
        if (p.file.folder) |f| if (isDir(p.place.io, f)) return f;
        var same: ?[]const u8 = null;
        for (p.file.files) |f| {
            var dir = std.fs.path.dirname(try p.path(arena, f)) orelse continue;
            if (same) |x| while (!(std.mem.startsWith(u8, x, dir) and (x.len == dir.len or x[dir.len] == '/'))) {
                dir = std.fs.path.dirname(dir) orelse break;
            };
            same = dir;
        }
        return same orelse if (p.ready) |r| std.fs.path.dirname(r) orelse p.dir else p.dir;
    }

    pub fn netlist(p: *const Project, arena: Allocator) ![]const u8 {
        return p.ready orelse p.path(arena, ".tishtrya/netlist.json");
    }

    pub fn save(p: *const Project, arena: Allocator) !void {
        if (p.dir.len == 0) return;
        try Dir.cwd().createDirPath(p.place.io, p.dir);
        try write(p.place.io, arena, try p.path(arena, file_name), p.file);
    }

    /// `name` is the name of a board, a board file or a pin file.
    pub fn setBoard(p: *Project, arena: Allocator, name: []const u8, mhz: ?u64, problem: *nl.Problem) !void {
        if (p.dir.len == 0) {
            p.file.board = name;
            return;
        }
        const zon = if (pinfile.formatOf(name) != null) pins: {
            const full = try absolute(p.place.io, arena, name);
            // Corrections are for this board only.
            const old = if (p.file.board) |b| Place.describe(arena, "", Dir.cwd().readFileAlloc(p.place.io, try p.path(arena, b), arena, .limited(1 << 24)) catch "", false) else null;
            if (old == null or !std.mem.eql(u8, old.?.name, std.fs.path.stem(full))) p.forgetCorrections();
            p.pin_file = full;
            p.mhz = mhz;
            const made = try import.makeFromFile(p.place.io, arena, full, &try p.importOptions(arena), problem);
            p.note = made.note;
            break :pins made.zon;
        } else other: {
            p.forgetCorrections();
            break :other try p.place.boardText(arena, name, problem);
        };
        try p.setBoardText(arena, zon);
    }

    fn forgetCorrections(p: *Project) void {
        p.file.low = "";
        p.file.high = "";
        p.file.first_digit = null;
    }

    /// For the board that comes from `pin_file`.
    fn importOptions(p: *const Project, arena: Allocator) !import.Options {
        var texts: std.ArrayList([]const u8) = .empty;
        for (p.file.files) |f| try texts.append(arena, Dir.cwd().readFileAlloc(p.place.io, try p.path(arena, f), arena, .limited(1 << 26)) catch continue);
        return .{
            .name = if (p.pin_file) |x| std.fs.path.stem(x) else made_board,
            .mhz = p.mhz,
            .otherwise_mhz = 50,
            .low = p.file.low,
            .high = p.file.high,
            .first_digit = p.file.first_digit,
            .remembered = true,
            .tested = try vhdl.tested(arena, texts.items),
            .known = p.place.knownDigits(arena),
        };
    }

    /// The person sees that a part is the wrong way round.  This stays, also if the pin
    /// file is read again.
    pub fn correct(p: *Project, arena: Allocator, low: []const u8, high: []const u8, first_digit: ?import.Side, mhz: ?u64, problem: *nl.Problem) !void {
        const name = p.file.board orelse return fail(arena, problem, "the project has no board", .{});
        if (p.dir.len == 0) return fail(arena, problem, "a netlist without a project uses the board file as it is; change that file", .{});
        const old = try p.place.boardText(arena, try p.path(arena, name), problem);
        const digits = (try board.parseFile(arena, old, problem)).digits;
        const side: ?import.Side = if (first_digit != .other) first_digit else if (digits.len != 0 and import.sideOf(digits) == .left) .right else .left;
        const zon = try import.correct(arena, old, low, high, side, mhz, problem);
        const pins = p.file.pins;
        try p.setBoardText(arena, zon);
        p.file.pins = pins;
        try p.addCorrections(arena, low, high, side);
        if (side) |x| try p.place.learnDigits(arena, zon, x);
    }

    /// A board that was made before anybody knew the side of its first digit.  Only for our
    /// own copies, and only while the person has not said it.
    fn knownOrder(p: *Project, arena: Allocator) !void {
        const name = p.file.board orelse return;
        if (p.file.first_digit != null or p.dir.len == 0 or !std.mem.startsWith(u8, p.dir, p.place.home)) return;
        const path_of_board = try p.path(arena, name);
        const zon = Dir.cwd().readFileAlloc(p.place.io, path_of_board, arena, .limited(1 << 24)) catch return;
        var problem: nl.Problem = .{};
        const f = board.parseFile(arena, zon, &problem) catch return;
        const pins = try import.digitPins(arena, &f);
        const side = import.knownSide(p.place.knownDigits(arena), pins) orelse return;
        if (pins.len == 0 or side == import.sideOf(f.digits)) return;
        try p.setBoardText(arena, import.correct(arena, zon, "", "", side, null, &problem) catch return);
    }

    fn addCorrections(p: *Project, arena: Allocator, low: []const u8, high: []const u8, first_digit: ?import.Side) !void {
        const both = [_]*[]const u8{ &p.file.low, &p.file.high };
        for (both, [_][]const u8{ low, high }, 0..) |to, more, i| {
            var names = std.mem.tokenizeScalar(u8, more, ',');
            while (names.next()) |x| {
                to.* = try with(arena, try without(arena, to.*, x), x);
                both[1 - i].* = try without(arena, both[1 - i].*, x);
            }
        }
        if (first_digit) |x| p.file.first_digit = x;
    }

    fn with(arena: Allocator, list: []const u8, name: []const u8) ![]const u8 {
        return if (list.len == 0) arena.dupe(u8, name) else std.fmt.allocPrint(arena, "{s},{s}", .{ list, name });
    }
    fn without(arena: Allocator, list: []const u8, name: []const u8) ![]const u8 {
        var left: []const u8 = "";
        var names = std.mem.tokenizeScalar(u8, list, ',');
        while (names.next()) |x| if (!std.ascii.eqlIgnoreCase(x, name)) {
            left = try with(arena, left, x);
        };
        return left;
    }

    pub fn setBoardText(p: *Project, arena: Allocator, zon: []const u8) !void {
        try Dir.cwd().createDirPath(p.place.io, p.dir);
        try Dir.cwd().writeFile(p.place.io, .{ .sub_path = try p.path(arena, "board.zon"), .data = zon });
        p.file.board = "board.zon";
        p.file.pins = null;
    }

    /// The newest change of a VHDL file, to see when it must be built again.
    pub fn changed(p: *const Project, arena: Allocator) i96 {
        var newest: i96 = 0;
        for (p.file.files) |f| {
            const s = Dir.cwd().statFile(p.place.io, p.path(arena, f) catch continue, .{}) catch continue;
            newest = @max(newest, s.mtime.nanoseconds);
        }
        return newest;
    }

    fn key(p: *const Project, arena: Allocator) ![]const u8 {
        var h: std.hash.Wyhash = .init(0);
        h.update(script);
        h.update(p.file.top);
        for (p.file.files) |f| {
            h.update("\x00");
            h.update(f);
        }
        // Another GHDL may do something else.
        for ([_][]const u8{ p.place.tools.ghdl, p.place.tools.yosys }) |x| h.update(x);
        return std.fmt.allocPrint(arena, "{x}", .{h.final()});
    }

    /// Makes the netlist, if the VHDL changed.  Afterwards the project has a board, if one
    /// can be guessed.  With an error, `problem` has what GHDL or Yosys says.
    pub fn build(p: *Project, gpa: Allocator, arena: Allocator, again: bool, problem: *nl.Problem) !void {
        const io = p.place.io;
        const cwd = Dir.cwd();
        if (p.ready != null) return;
        const out = try p.netlist(arena);
        const key_path = try p.path(arena, ".tishtrya/key");
        const log_path = try p.path(arena, ".tishtrya/build.log");
        const key_now = try p.key(arena);
        for (p.file.files) |f| if (!exists(io, try p.path(arena, f))) return fail(arena, problem, "{s} is gone", .{try p.path(arena, f)});
        const fresh = !again and fresh: {
            const s = cwd.statFile(io, out, .{}) catch break :fresh false;
            const old = cwd.readFileAlloc(io, key_path, arena, .limited(100)) catch break :fresh false;
            break :fresh std.mem.eql(u8, old, key_now) and s.mtime.nanoseconds > p.changed(arena);
        };
        if (!fresh) {
            try cwd.createDirPath(io, try p.path(arena, ".tishtrya"));
            // Tishtrya does its own part here, without a second program.
            var environ = try p.place.environ.clone(gpa);
            defer environ.deinit();
            try environ.put("TISHTRYA", "none");
            for ([_]tools.Tool{ .ghdl, .yosys }) |t| try environ.put(t.variable(), p.place.tools.program(p.place.environ, t));
            var argv: std.ArrayList([]const u8) = .empty;
            const new = try std.fmt.allocPrint(arena, "{s}.new", .{out});
            try argv.appendSlice(arena, &.{ "bash", "-c", script, "tishtrya", p.file.top, new });
            for (p.file.files) |f| try argv.append(arena, try p.path(arena, f));
            const result = std.process.run(gpa, io, .{ .argv = argv.items, .environ_map = &environ, .stderr_limit = .limited(1 << 24), .stdout_limit = .limited(1 << 24) }) catch |e|
                return fail(arena, problem, "cannot start bash: {s}", .{@errorName(e)});
            defer gpa.free(result.stdout);
            defer gpa.free(result.stderr);
            const said = std.mem.trim(u8, result.stderr, " \n\r");
            if (result.term != .exited or result.term.exited != 0) {
                for ([_]tools.Tool{ .ghdl, .yosys }) |tool| if (p.place.tools.where(io, arena, p.place.environ, tool) == null)
                    return fail(arena, problem, "{s} is not on PATH. Tishtrya needs GHDL and Yosys to read VHDL. If you have it, choose its folder in the settings, or with tishtrya settings --{s} FOLDER", .{ p.place.tools.program(p.place.environ, tool), @tagName(tool) });
                return fail(arena, problem, "{s}", .{if (said.len == 0) "the netlist could not be made" else try p.shorten(arena, said)});
            }
            var text: std.Io.Writer.Allocating = .init(arena);
            if (said.len != 0) try text.writer.print("{s}\n", .{said});
            var first = true;
            for (p.file.files) |f| {
                const source = cwd.readFileAlloc(io, try p.path(arena, f), arena, .limited(1 << 26)) catch continue;
                for (try unread.find(arena, source)) |n| {
                    if (first) try text.writer.writeAll("Warning: these get a value, but nothing reads them:\n");
                    first = false;
                    try text.writer.print("  {s}:{d}: \"{s}\"\n", .{ std.fs.path.basename(f), n.line, n.shown });
                }
            }
            try fleeting.run(io, arena, new, p.place.tools.program(p.place.environ, .yosys), problem);
            try cwd.writeFile(io, .{ .sub_path = log_path, .data = text.written() });
            try cwd.rename(new, cwd, out, io);
            try cwd.writeFile(io, .{ .sub_path = key_path, .data = key_now });
        }
        if (p.file.board == null) return p.guessBoard(arena, out, problem);
        // Now the ports are known, so none is left out because of its name.
        if (p.pin_file) |from| {
            const n = try nl.load(arena, try cwd.readFileAlloc(io, out, arena, .limited(1 << 32)), problem);
            var o = try p.importOptions(arena);
            o.ports = n.ports;
            const made = try import.makeFromFile(io, arena, from, &o, problem);
            try p.setBoardText(arena, made.zon);
        }
    }

    /// The names of the files are enough; their folders make it hard to read.
    fn shorten(p: *const Project, arena: Allocator, text: []const u8) ![]const u8 {
        var short = text;
        for (p.file.files) |f| {
            const full = try p.path(arena, f);
            short = try std.mem.replaceOwned(u8, arena, short, full, std.fs.path.basename(full));
        }
        return short;
    }

    fn guessBoard(p: *Project, arena: Allocator, path_of_netlist: []const u8, problem: *nl.Problem) !void {
        const text = try Dir.cwd().readFileAlloc(p.place.io, path_of_netlist, arena, .limited(1 << 32));
        const n = try nl.load(arena, text, problem);
        const a = try analysis.analyse(arena, &n, problem);
        var clocks: std.ArrayList([]const u8) = .empty;
        for (a.clocks) |c| if (c.from_input) try clocks.append(arena, c.name);
        if (clocks.items.len == 0) return;
        // Without a board it still runs.
        const made = import.makeFromDesign(arena, &n, clocks.items, &try p.importOptions(arena), problem) catch |e| {
            if (e == error.BadNetlist) return;
            return e;
        };
        try p.setBoardText(arena, made.zon);
        try p.save(arena);
    }

    pub fn log(p: *const Project, arena: Allocator) []const u8 {
        if (p.ready != null) return "";
        const said = Dir.cwd().readFileAlloc(p.place.io, p.path(arena, ".tishtrya/build.log") catch return "", arena, .limited(1 << 24)) catch "";
        return p.withNever(arena, said) catch said;
    }

    /// Not a part of the build, so designs that were built before have it as well.
    fn withNever(p: *const Project, arena: Allocator, said: []const u8) ![]const u8 {
        var text: std.Io.Writer.Allocating = .init(arena);
        for (p.file.files) |f| {
            const source = Dir.cwd().readFileAlloc(p.place.io, try p.path(arena, f), arena, .limited(1 << 26)) catch continue;
            for (try vhdl.never(arena, source)) |n| {
                if (text.written().len == 0) try text.writer.writeAll("Warning: an edge inside the edge of another signal never happens:\n");
                try text.writer.print("  {s}:{d}: \"{s}\"\n", .{ std.fs.path.basename(f), n.line, n.signal });
            }
        }
        try text.writer.writeAll(said);
        return text.written();
    }
};

pub fn fail(arena: Allocator, problem: *nl.Problem, comptime fmt: []const u8, args: anytype) error{ OutOfMemory, BadNetlist } {
    problem.text = try std.fmt.allocPrint(arena, fmt, args);
    return error.BadNetlist;
}

fn write(io: std.Io, arena: Allocator, path: []const u8, value: anytype) !void {
    var text: std.Io.Writer.Allocating = .init(arena);
    try std.zon.stringify.serialize(value, .{ .emit_default_optional_fields = false }, &text.writer);
    try text.writer.writeByte('\n');
    // Never half a file, also if two programs write at once.
    const new = try std.fmt.allocPrint(arena, "{s}.{d}.new", .{ path, std.Thread.getCurrentId() });
    try Dir.cwd().writeFile(io, .{ .sub_path = new, .data = text.written() });
    try Dir.cwd().rename(new, Dir.cwd(), path, io);
}

pub fn exists(io: std.Io, path: []const u8) bool {
    Dir.cwd().access(io, path, .{}) catch return false;
    return true;
}
fn isDir(io: std.Io, path: []const u8) bool {
    return (Dir.cwd().statFile(io, path, .{}) catch return false).kind == .directory;
}
fn has(list: []const []const u8, text: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, text)) return true;
    return false;
}

pub fn absolute(io: std.Io, arena: Allocator, path: []const u8) ![]const u8 {
    if (std.fs.path.isAbsolute(path)) return std.fs.path.resolve(arena, &.{path});
    return std.fs.path.resolve(arena, &.{ try std.process.currentPathAlloc(io, arena), path });
}

pub fn onPath(io: std.Io, arena: Allocator, environ: *const std.process.Environ.Map, name: []const u8) bool {
    return tools.find(io, arena, environ, name) != null;
}

/// "Ball game!" becomes "ball-game".
pub fn slug(arena: Allocator, name: []const u8) ![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    for (name) |c| {
        if (std.ascii.isAlphanumeric(c)) try text.append(arena, std.ascii.toLower(c)) else if (text.items.len != 0 and text.items[text.items.len - 1] != '-') try text.append(arena, '-');
    }
    return std.mem.trimEnd(u8, text.items, "-");
}

/// A name that VHDL accepts.
fn identifier(arena: Allocator, id: []const u8) ![]const u8 {
    const text = try std.mem.replaceOwned(u8, arena, id, "-", "_");
    return if (std.ascii.isDigit(text[0])) std.fmt.allocPrint(arena, "design_{s}", .{text}) else if (isWord(text)) std.fmt.allocPrint(arena, "{s}_design", .{text}) else text;
}
fn isWord(text: []const u8) bool {
    for ([_][]const u8{ "entity", "signal", "process", "block", "bus", "register", "array", "open", "out", "in", "new", "next", "test", "work", "range", "select", "wait", "loop", "file", "begin", "end", "is", "on", "of", "port", "map", "label", "exit", "use", "type", "body", "all", "access", "after", "alias" }) |x| if (std.mem.eql(u8, x, text)) return true;
    return false;
}
