// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Reads the pin files of the usual FPGA tools: .qsf (Quartus), .xdc (Vivado),
//! .ucf (ISE), .lpf (Lattice, nextpnr-ecp5) and .pcf (iCE40).  They say which port of a
//! design is at which pin of the chip.  Everything else in them is skipped.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Format = enum { qsf, xdc, ucf, lpf, pcf };

pub const Location = struct { port: []const u8, at: []const u8 };
pub const Speed = struct { port: []const u8, hz: u64 };
/// What people write behind the pin of a port: "active-low", "24MHz on-board clock".
/// A resistor that keeps a pin at 1 (up) or 0 while nobody presses the button.
pub const Pull = struct { port: []const u8, up: bool };
pub const Remark = struct { port: []const u8, low: ?bool, hz: ?u64 };

pub const PinFile = struct {
    /// Only .qsf files name it.
    chip: ?[]const u8 = null,
    locations: []const Location = &.{},
    speeds: []const Speed = &.{},
    remarks: []const Remark = &.{},
    pulls: []const Pull = &.{},

    pub fn speedOf(p: *const PinFile, port: []const u8) ?u64 {
        for (p.speeds) |s| if (std.ascii.eqlIgnoreCase(s.port, port)) return s.hz;
        return null;
    }

    pub fn pulledUp(p: *const PinFile, port: []const u8) ?bool {
        for (p.pulls) |x| if (std.ascii.eqlIgnoreCase(x.port, port)) return x.up;
        return null;
    }

    pub fn remarkOn(p: *const PinFile, port: []const u8) ?Remark {
        for (p.remarks) |r| if (std.ascii.eqlIgnoreCase(r.port, port)) return r;
        return null;
    }
};

pub fn formatOf(path: []const u8) ?Format {
    const extension = std.fs.path.extension(path);
    if (extension.len == 0) return null;
    inline for (@typeInfo(Format).@"enum".fields) |f|
        if (std.ascii.eqlIgnoreCase(extension[1..], f.name)) return @enumFromInt(f.value);
    return null;
}

/// Everything returned lives in `arena`.
pub fn parse(arena: Allocator, format: Format, text: []const u8) !PinFile {
    var file: PinFile = .{};
    var locations: std.ArrayList(Location) = .empty;
    var speeds: std.ArrayList(Speed) = .empty;
    // Only .ucf: names for groups of nets, which can have a speed.
    var groups: std.ArrayList(struct { name: []const u8, port: []const u8 }) = .empty;
    var remarks: std.ArrayList(Remark) = .empty;
    var pulls: std.ArrayList(Pull) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |whole| {
        const before = locations.items.len;
        const line = if (format == .ucf) try plain(arena, whole) else whole;
        const words = try split(arena, line);
        for (words, 0..) |word, i| {
            const rest = words[i + 1 ..];
            switch (format) {
                .qsf => if (is(word, "set_location_assignment")) {
                    const port = after(rest, "-to") orelse continue;
                    for (rest) |w| if (std.ascii.startsWithIgnoreCase(w, "PIN_")) {
                        try locations.append(arena, .{ .port = port, .at = w[4..] });
                        break;
                    };
                } else if (is(word, "set_global_assignment")) {
                    if (after(rest, "DEVICE")) |chip| file.chip = chip;
                },
                .xdc => if (is(word, "set_property")) {
                    const at = after(rest, "PACKAGE_PIN") orelse continue;
                    const port = after(rest, "get_ports") orelse continue;
                    try locations.append(arena, .{ .port = port, .at = at });
                } else if (is(word, "create_clock")) {
                    const period = std.fmt.parseFloat(f64, after(rest, "-period") orelse continue) catch continue;
                    const port = after(rest, "get_ports") orelse continue;
                    if (hertz(1000 / period)) |hz| try speeds.append(arena, .{ .port = port, .hz = hz });
                },
                // NET "clk" LOC = "P50" | PERIOD = 20 ns;  or, with a name for the clock:
                // NET "clk" TNM_NET = "c";  TIMESPEC "TS_c" = PERIOD "c" 50 MHz;
                .ucf => if (is(word, "NET") and rest.len >= 2) {
                    const more = until(rest[1..], "NET");
                    if (after(more, "LOC")) |at| try locations.append(arena, .{ .port = rest[0], .at = at });
                    if (after(more, "TNM_NET") orelse after(more, "TNM")) |name| try groups.append(arena, .{ .name = name, .port = rest[0] });
                    if (more.len != 0 and !has(more, "TIMESPEC")) if (speedAfter(more, "PERIOD")) |hz| try speeds.append(arena, .{ .port = rest[0], .hz = hz });
                } else if (is(word, "TIMESPEC")) {
                    const name = after(rest, "PERIOD") orelse continue;
                    const hz = speedAfter(rest, name) orelse continue;
                    for (groups.items) |g| if (is(g.name, name)) try speeds.append(arena, .{ .port = g.port, .hz = hz });
                },
                .lpf => if (is(word, "LOCATE")) {
                    const port = after(rest, "COMP") orelse continue;
                    const at = after(rest, "SITE") orelse continue;
                    try locations.append(arena, .{ .port = port, .at = at });
                } else if (is(word, "FREQUENCY") and rest.len >= 3 and is(rest[0], "PORT")) {
                    const mhz = std.fmt.parseFloat(f64, rest[2]) catch continue;
                    if (hertz(mhz)) |hz| try speeds.append(arena, .{ .port = rest[1], .hz = hz });
                },
                // set_io -nowarn -pullup yes NAME PIN
                .pcf => if (i == 0 and is(word, "set_io") and rest.len >= 2) {
                    try locations.append(arena, .{ .port = rest[rest.len - 2], .at = rest[rest.len - 1] });
                } else if (i == 0 and is(word, "set_frequency") and rest.len == 2) {
                    const mhz = std.fmt.parseFloat(f64, rest[1]) catch continue;
                    if (hertz(mhz)) |hz| try speeds.append(arena, .{ .port = rest[0], .hz = hz });
                },
            }
        }
        if (pullOf(words)) |up| if (switch (format) {
            .qsf => after(words, "-to"),
            .xdc => after(words, "get_ports"),
            .ucf => after(words, "NET"),
            .lpf => after(words, "PORT"),
            .pcf => if (words.len > 2) words[words.len - 2] else null,
        }) |port| try pulls.append(arena, .{ .port = port, .up = up });
        const comment = commentOf(whole);
        const low = isLow(comment);
        const hz = speedIn(comment);
        if (low != null or hz != null) for (locations.items[before..]) |l| try remarks.append(arena, .{ .port = l.port, .low = low, .hz = hz });
    }
    file.remarks = remarks.items;
    file.pulls = pulls.items;
    file.locations = locations.items;
    file.speeds = speeds.items;
    return file;
}

/// PULLUP, PULLUP true, -pullup yes, PULLMODE=UP, WEAK_PULL_UP_RESISTOR ON
fn pullOf(words: []const []const u8) ?bool {
    for (words, 1..) |w, i| {
        const up = is(w, "PULLUP") or is(w, "-pullup") or is(w, "PULLMODE=UP") or is(w, "WEAK_PULL_UP_RESISTOR");
        if (!up and !is(w, "PULLDOWN") and !is(w, "PULLMODE=DOWN")) continue;
        if (i < words.len) for ([_][]const u8{ "false", "no", "off", "none" }) |no| if (is(words[i], no)) return null;
        return up;
    }
    return null;
}

/// The comment at the end of a line.
fn commentOf(line: []const u8) []const u8 {
    const at = @min(std.mem.indexOfScalar(u8, line, '#') orelse line.len, std.mem.indexOf(u8, line, "//") orelse line.len);
    return line[at..];
}

fn isLow(comment: []const u8) ?bool {
    const at = std.ascii.indexOfIgnoreCase(comment, "active") orelse return null;
    const rest = std.mem.trimStart(u8, comment[at + 6 ..], " -_");
    if (std.ascii.startsWithIgnoreCase(rest, "low")) return true;
    if (std.ascii.startsWithIgnoreCase(rest, "high")) return false;
    return null;
}

fn speedIn(comment: []const u8) ?u64 {
    const unit = std.ascii.indexOfIgnoreCase(comment, "mhz") orelse return null;
    const text = std.mem.trimEnd(u8, comment[0..unit], " -_");
    var start = text.len;
    while (start > 0 and (std.ascii.isDigit(text[start - 1]) or text[start - 1] == '.')) start -= 1;
    return hertz(std.fmt.parseFloat(f64, text[start..]) catch return null);
}

fn is(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

fn after(words: []const []const u8, name: []const u8) ?[]const u8 {
    for (words, 1..) |w, i| if (is(w, name)) return if (i < words.len) words[i] else null;
    return null;
}

fn has(words: []const []const u8, name: []const u8) bool {
    for (words) |w| if (is(w, name)) return true;
    return false;
}

fn until(words: []const []const u8, name: []const u8) []const []const u8 {
    for (words, 0..) |w, i| if (is(w, name)) return words[0..i];
    return words;
}

/// The number after a word: "20 ns", "20ns", "50 MHz".  Without a unit it is nanoseconds.
fn speedAfter(words: []const []const u8, name: []const u8) ?u64 {
    const at = for (words, 0..) |w, i| {
        if (is(w, name)) break i + 1;
    } else return null;
    if (at >= words.len) return null;
    const word = words[at];
    const end = for (word, 0..) |c, i| {
        if (!std.ascii.isDigit(c) and c != '.') break i;
    } else word.len;
    const number = std.fmt.parseFloat(f64, word[0..end]) catch return null;
    const unit = if (end != word.len) word[end..] else if (at + 1 < words.len) words[at + 1] else "";
    if (is(unit, "MHz")) return hertz(number);
    if (is(unit, "kHz")) return hertz(number / 1000);
    if (is(unit, "ps")) return hertz(1e6 / number);
    if (is(unit, "us")) return hertz(1 / number);
    return hertz(1000 / number);
}

/// A line of a .ucf file, written like the others.
fn plain(arena: Allocator, line: []const u8) ![]const u8 {
    const copy = try arena.dupe(u8, line);
    for (copy) |*c| c.* = switch (c.*) {
        '=', '|' => ' ',
        '<', '(' => '[',
        '>', ')' => ']',
        else => c.*,
    };
    return copy;
}

fn hertz(mhz: f64) ?u64 {
    if (!(mhz > 0 and mhz < 100_000)) return null;
    return @intFromFloat(@round(mhz * 1e6));
}

/// Cuts a line into words.  Quotes and braces only group in these languages, so
/// they are dropped, but the brackets of KEY[0] stay.
fn split(arena: Allocator, line: []const u8) ![]const []const u8 {
    var words: std.ArrayList([]const u8) = .empty;
    var parts = std.mem.tokenizeAny(u8, line, " \t\r\"{};");
    while (parts.next()) |part| {
        if (part[0] == '#' or std.mem.startsWith(u8, part, "//")) break;
        var word = std.mem.trimStart(u8, part, "[");
        while (word.len != 0 and word[word.len - 1] == ']' and std.mem.count(u8, word, "]") > std.mem.count(u8, word, "["))
            word = word[0 .. word.len - 1];
        if (std.mem.indexOfScalar(u8, word, '\\') != null) word = try std.mem.replaceOwned(u8, arena, word, "\\", "");
        if (word.len != 0) try words.append(arena, word);
    }
    return words.items;
}

test "reads every format" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const cases = [_]struct { Format, []const u8 }{
        .{
            .qsf,
            \\# set_location_assignment PIN_A1 -to nothing
            \\set_global_assignment -name DEVICE 5CEBA4F23C7
            \\set_global_assignment -name TOP_LEVEL_ENTITY top
            \\set_location_assignment PIN_M9 -to clk
            \\set_location_assignment PIN_U7 -to "key[0]"
            \\set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to key[0]
        },
        .{
            .xdc,
            \\#set_property PACKAGE_PIN A1 [get_ports nothing]
            \\set_property -dict { PACKAGE_PIN M9 IOSTANDARD LVCMOS33 } [get_ports { clk }]; #IO_L12P
            \\create_clock -add -name sys_clk -period 40.00 -waveform {0 5} [get_ports { clk }];
            \\set_property PACKAGE_PIN U7 [get_ports {key[0]}]
            \\set_property IOSTANDARD LVCMOS33 [get_ports {key[0]}]
        },
        .{
            .ucf,
            \\# NET "nothing" LOC = A1;
            \\NET "clk" LOC = "M9" | IOSTANDARD = LVCMOS33;
            \\NET "clk" TNM_NET = sys;
            \\TIMESPEC TS_sys = PERIOD "sys" 40 ns HIGH 50%;
            \\NET "key<0>" LOC=U7 | PULLUP; # a button
        },
        .{
            .lpf,
            \\// LOCATE COMP "nothing" SITE "A1";
            \\LOCATE COMP "clk" SITE "M9"; IOBUF PORT "clk" IO_TYPE=LVCMOS33;
            \\FREQUENCY PORT "clk" 25 MHZ;
            \\LOCATE COMP "key[0]" SITE "U7";
        },
        .{
            .pcf,
            \\# set_io nothing A1
            \\set_io clk M9
            \\set_frequency clk 25
            \\set_io -nowarn -pullup yes key[0] U7 # a button
        },
    };
    for (cases) |c| {
        const p = try parse(arena.allocator(), c[0], c[1]);
        try std.testing.expectEqualDeep(&[_]Location{ .{ .port = "clk", .at = "M9" }, .{ .port = "key[0]", .at = "U7" } }, p.locations);
        if (c[0] == .qsf) {
            try std.testing.expectEqualStrings("5CEBA4F23C7", p.chip.?);
        } else try std.testing.expectEqual(25_000_000, p.speedOf("CLK").?);
        if (c[0] == .ucf or c[0] == .pcf) try std.testing.expectEqual(true, p.pulledUp("key[0]").?);
        try std.testing.expectEqual(null, p.pulledUp("clk"));
    }
    for ([_][]const u8{ "NET clk PERIOD = 40ns;", "NET \"clk\" LOC = P50 | PERIOD = 25 MHz HIGH 50%;" }) |line|
        try std.testing.expectEqual(25_000_000, (try parse(arena.allocator(), .ucf, line)).speedOf("clk").?);
    try std.testing.expectEqual(Format.lpf, formatOf("a/b.LPF").?);
    try std.testing.expectEqual(null, formatOf("pins.zon"));
}

test "remarks behind a pin" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const f = try parse(arena.allocator(), .ucf,
        \\# active-low everything, 99 MHz
        \\NET "clk"   LOC = P50;   # 24MHz on-board clock
        \\NET "reset" LOC = p133;  # active-low USER_PB button
        \\NET "btn"   LOC = P78;   # Active High
        \\NET "led"   LOC = P79;   # active most of the time
    );
    try std.testing.expectEqual(3, f.remarks.len);
    try std.testing.expectEqual(24_000_000, f.remarkOn("clk").?.hz.?);
    try std.testing.expectEqual(true, f.remarkOn("reset").?.low.?);
    try std.testing.expectEqual(false, f.remarkOn("btn").?.low.?);
}

test "resistors that keep a pin at one side" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const cases = [_]struct { Format, []const u8, ?bool }{
        .{ .ucf, "NET \"b\" IOSTANDARD = LVCMOS33 | PULLUP;", true },
        .{ .ucf, "NET \"b\" PULLDOWN;", false },
        .{ .xdc, "set_property PULLUP true [get_ports b]", true },
        .{ .xdc, "set_property PULLUP false [get_ports b]", null },
        .{ .qsf, "set_instance_assignment -name WEAK_PULL_UP_RESISTOR ON -to b", true },
        .{ .lpf, "IOBUF PORT \"b\" PULLMODE=DOWN IO_TYPE=LVCMOS33;", false },
        .{ .pcf, "set_io -pullup no b 12", null },
    };
    for (cases) |c| try std.testing.expectEqual(c[2], (try parse(arena.allocator(), c[0], c[1])).pulledUp("b"));
}
