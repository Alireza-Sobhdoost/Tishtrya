//! Reads the pin files of the usual FPGA tools: .qsf (Quartus), .xdc (Vivado),
//! .lpf (Lattice, nextpnr-ecp5) and .pcf (iCE40).  They say which port of a
//! design is at which pin of the chip.  Everything else in them is skipped.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Format = enum { qsf, xdc, lpf, pcf };

pub const Location = struct { port: []const u8, at: []const u8 };
pub const Speed = struct { port: []const u8, hz: u64 };

pub const PinFile = struct {
    /// Only .qsf files name it.
    chip: ?[]const u8 = null,
    locations: []const Location = &.{},
    speeds: []const Speed = &.{},

    pub fn speedOf(p: *const PinFile, port: []const u8) ?u64 {
        for (p.speeds) |s| if (std.ascii.eqlIgnoreCase(s.port, port)) return s.hz;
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
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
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
    }
    file.locations = locations.items;
    file.speeds = speeds.items;
    return file;
}

fn is(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

fn after(words: []const []const u8, name: []const u8) ?[]const u8 {
    for (words, 1..) |w, i| if (is(w, name)) return if (i < words.len) words[i] else null;
    return null;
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
    }
    try std.testing.expectEqual(Format.lpf, formatOf("a/b.LPF").?);
    try std.testing.expectEqual(null, formatOf("pins.zon"));
}
