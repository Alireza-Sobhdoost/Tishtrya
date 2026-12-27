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
const Mode = @import("engine.zig").Mode;

const script = @embedFile("scripts/netlist.sh");
/// Boards that come with Tishtrya.
const own_boards = [_]struct { id: []const u8, text: []const u8 }{
    .{ .id = "de0-cv", .text = @embedFile("boards/de0-cv.zon") },
};
pub const file_name = "tishtrya.zon";

/// What is in tishtrya.zon.  Paths are seen from its folder.
pub const File = struct {
    name: []const u8,
    /// The entity that is the whole design.
    top: []const u8 = "",
    files: []const []const u8 = &.{},
    board: ?[]const u8 = null,
    /// Only if the names of the board and the design differ.
    pins: ?[]const u8 = null,
    /// Only without a board.
    clock: ?[]const u8 = null,
    mode: ?Mode = null,
    /// Shown as waves.
    signals: []const []const u8 = &.{},
};

/// What a person asks for, in the window or on the command line.
pub const Request = struct {
    /// VHDL files, a folder, a project, a pin file, or a netlist.
    paths: []const []const u8 = &.{},
    name: ?[]const u8 = null,
    top: ?[]const u8 = null,
    /// The name of a board, a board file, or a pin file.
    board: ?[]const u8 = null,
    pins: ?[]const u8 = null,
    clock: ?[]const u8 = null,
    mhz: ?u64 = null,
    mode: ?Mode = null,
};

pub const Recent = struct { dir: []const u8, name: []const u8, board: []const u8 = "", hz: u64 = 0, speed: f64 = 0 };
pub const Settings = struct { light: bool = false, agent_may_press: bool = true, editor: []const u8 = "", mode: ?Mode = null, gpu: []const u8 = "", sizes: f32 = 1 };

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

    pub fn init(io: std.Io, arena: Allocator, environ: *const std.process.Environ.Map) !Place {
        const home = if (environ.get("TISHTRYA_HOME")) |d|
            try absolute(io, arena, d)
        else if (environ.get("XDG_DATA_HOME")) |d|
            try std.fs.path.join(arena, &.{ d, "tishtrya" })
        else
            try std.fs.path.join(arena, &.{ environ.get("HOME") orelse ".", ".local/share/tishtrya" });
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
        var project: Project = if (std.mem.eql(u8, std.fs.path.basename(first), file_name) or exists(p.io, in_folder))
            try p.load(arena, first, problem)
        else if (std.mem.endsWith(u8, first, ".json"))
            .{ .place = p.*, .dir = "", .file = .{ .name = std.fs.path.stem(first) }, .ready = first }
        else
            try p.find(arena, paths, q, problem);

        if (q.name) |x| project.file.name = x;
        if (q.top) |x| project.file.top = x;
        if (q.mode) |x| project.file.mode = x;
        if (q.clock) |x| project.file.clock = x;
        if (q.board) |x| try project.setBoard(arena, x, q.mhz, problem);
        if (q.pins) |x| project.file.pins = try absolute(p.io, arena, x);
        try project.save(arena);
        return project;
    }

    /// A project of VHDL files that stay where they are.
    fn find(p: *const Place, arena: Allocator, paths: []const []const u8, q: *const Request, problem: *nl.Problem) !Project {
        var chosen: std.ArrayList([]const u8) = .empty;
        var all: std.ArrayList([]const u8) = .empty;
        var pins: std.ArrayList([]const u8) = .empty;
        var whole = false;
        for (paths) |path| {
            if (vhdl.isVhdl(path)) {
                try chosen.append(arena, path);
            } else if (pinfile.formatOf(path) != null) {
                try pins.append(arena, path);
            } else if (isDir(p.io, path)) {
                whole = true;
                try p.gather(arena, path, 0, &all, &pins);
            } else return fail(arena, problem, "{s} is not a VHDL file, a pin file, a folder or a project", .{path});
        }
        const given_pins = pins.items.len != 0 and !whole;
        // What the chosen files need is often next to them.
        if (!whole) for (paths) |path| {
            const dir = std.fs.path.dirname(path) orelse continue;
            var unused: std.ArrayList([]const u8) = .empty;
            try p.gather(arena, dir, max_depth, &all, if (given_pins) &unused else &pins);
        };
        for (chosen.items) |c| if (!has(all.items, c)) try all.append(arena, c);
        if (all.items.len == 0) return fail(arena, problem, "there are no VHDL files in {s}", .{std.fs.path.dirname(paths[0]) orelse paths[0]});

        const files = try arena.alloc(vhdl.File, all.items.len);
        for (files, all.items) |*to, path| {
            const text = Dir.cwd().readFileAlloc(p.io, path, arena, .limited(1 << 26)) catch |e|
                return fail(arena, problem, "cannot read {s}: {s}", .{ path, @errorName(e) });
            to.* = try vhdl.scan(arena, path, text);
        }
        const tops = try vhdl.tops(arena, files, chosen.items);
        const told = q.top orelse told: {
            // Quartus writes the name of the design into its pin file.
            for (pins.items) |path| if (try p.topIn(arena, path)) |t| for (tops) |x| if (std.ascii.eqlIgnoreCase(x, t)) break :told x;
            break :told null;
        };
        const top = told orelse if (tops.len != 0) tops[0] else return fail(arena, problem, "none of these files has an entity with ports that is not part of another one", .{});
        const needed = try vhdl.needed(arena, files, top, chosen.items);

        // The same files give the same project again.
        const home_of = search: for (files) |f| {
            if (!has(needed, f.path)) continue;
            for (f.units) |u| if (std.ascii.eqlIgnoreCase(u.name, top)) break :search f.path;
        } else files[0].path;
        const dir = try std.fmt.allocPrint(arena, "{s}/projects/{s}-{x}", .{ p.home, try slug(arena, top), @as(u32, @truncate(std.hash.Wyhash.hash(0, home_of))) });
        var project: Project = if (exists(p.io, try std.fs.path.join(arena, &.{ dir, file_name })))
            try p.load(arena, dir, problem)
        else
            .{ .place = p.*, .dir = dir, .file = .{ .name = top } };
        project.file.top = top;
        project.file.files = needed;
        if (q.board == null and pins.items.len != 0 and (given_pins or project.file.board == null)) {
            if (try p.choosePins(arena, pins.items, &.{ std.fs.path.stem(home_of), top })) |path| {
                try project.setBoard(arena, path, q.mhz, problem);
                project.board_found = !given_pins;
            } else if (given_pins) try project.setBoard(arena, pins.items[0], q.mhz, problem);
        } else if (given_pins and q.board != null) project.file.pins = pins.items[0];
        return project;
    }

    /// Of several pin files the one that is called like the design or its file.  Without
    /// that, and if more than one could be meant, only the person knows which.  Some tools
    /// write files of their own that only have the same ending, so each is tried.
    fn choosePins(p: *const Place, arena: Allocator, paths: []const []const u8, names: []const []const u8) !?[]const u8 {
        var usable: std.ArrayList([]const u8) = .empty;
        for (paths) |path| {
            var problem: nl.Problem = .{};
            _ = import.makeFromFile(p.io, arena, path, &.{ .name = "x", .otherwise_mhz = 50 }, &problem) catch |e| {
                if (e == error.OutOfMemory) return e;
                continue;
            };
            try usable.append(arena, path);
        }
        for (names) |name| for (usable.items) |x| if (std.ascii.eqlIgnoreCase(std.fs.path.stem(x), name)) return x;
        return if (usable.items.len == 1) usable.items[0] else null;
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
        return std.fs.path.join(arena, &.{ p.environ.get("HOME") orelse ".", "Tishtrya" });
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

    pub fn path(p: *const Project, arena: Allocator, name: []const u8) ![]const u8 {
        return if (std.fs.path.isAbsolute(name) or p.dir.len == 0) name else std.fs.path.join(arena, &.{ p.dir, name });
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
            const made = try import.makeFromFile(p.place.io, arena, full, &.{ .name = std.fs.path.stem(full), .mhz = mhz, .otherwise_mhz = 50 }, problem);
            p.note = made.note;
            p.pin_file = full;
            p.mhz = mhz;
            break :pins made.zon;
        } else try p.place.boardText(arena, name, problem);
        try p.setBoardText(arena, zon);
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
                for ([_][]const u8{ "ghdl", "yosys" }) |tool| if (!onPath(io, arena, p.place.environ, tool))
                    return fail(arena, problem, "{s} is not on PATH. Tishtrya needs GHDL and Yosys to read VHDL", .{tool});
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
            try fleeting.run(io, arena, new, problem);
            try cwd.writeFile(io, .{ .sub_path = log_path, .data = text.written() });
            try cwd.rename(new, cwd, out, io);
            try cwd.writeFile(io, .{ .sub_path = key_path, .data = key_now });
        }
        if (p.file.board == null) return p.guessBoard(arena, out, problem);
        // Now the ports are known, so none is left out because of its name.
        if (p.pin_file) |from| {
            const n = try nl.load(arena, try cwd.readFileAlloc(io, out, arena, .limited(1 << 32)), problem);
            const made = try import.makeFromFile(io, arena, from, &.{ .name = std.fs.path.stem(from), .mhz = p.mhz, .otherwise_mhz = 50, .ports = n.ports }, problem);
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
        const made = import.makeFromDesign(arena, &n, clocks.items, "Made for this design", null, problem) catch |e| {
            if (e == error.BadNetlist) return;
            return e;
        };
        try p.setBoardText(arena, made.zon);
        try p.save(arena);
    }

    pub fn log(p: *const Project, arena: Allocator) []const u8 {
        if (p.ready != null) return "";
        return Dir.cwd().readFileAlloc(p.place.io, p.path(arena, ".tishtrya/build.log") catch return "", arena, .limited(1 << 24)) catch "";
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
    if (std.mem.indexOfScalar(u8, name, '/') != null) return exists(io, name);
    var dirs = std.mem.tokenizeScalar(u8, environ.get("PATH") orelse "", ':');
    while (dirs.next()) |d| if (exists(io, std.fs.path.join(arena, &.{ d, name }) catch return false)) return true;
    return false;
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
