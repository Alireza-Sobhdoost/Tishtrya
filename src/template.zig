// Copyright 2026 Alireza Sobhdoost
// SPDX-License-Identifier: Apache-2.0
//! Writes the first design of a new project: VHDL that already works on the board that
//! was chosen, with ports for everything the board has.
const std = @import("std");
const Allocator = std.mem.Allocator;
const nl = @import("netlist.zig");
const board = @import("board.zig");

pub const Example = enum {
    /// A counter on the lights and digits.
    lights,
    /// A picture on the screen that buttons move.
    screen,
    /// Only the ports.
    empty,
};

const Port = struct { name: []const u8, input: bool, bits: u32, whole: bool };

pub fn write(arena: Allocator, name: []const u8, b: *const board.File, example: Example, problem: *nl.Problem) ![]const u8 {
    if (example == .screen and b.screen == null) {
        problem.text = try std.fmt.allocPrint(arena, "{s} has no screen", .{b.name});
        return error.BadNetlist;
    }
    var ports: std.ArrayList(Port) = .empty;
    const clock = b.clocks[b.clocks.len - 1];
    try add(arena, &ports, b, clock.pin, true);
    if (b.reset) |r| try add(arena, &ports, b, r.pin, true);
    for (b.buttons) |x| try add(arena, &ports, b, x.pin, true);
    for (b.switches) |x| try add(arena, &ports, b, x.pin, true);
    for (b.leds) |x| try add(arena, &ports, b, x.pin, false);
    for (b.digits) |x| {
        var pins = std.mem.tokenizeAny(u8, x.pin, ", ");
        while (pins.next()) |pin| try add(arena, &ports, b, pin, false);
        if (x.select) |pin| try add(arena, &ports, b, pin, false);
    }
    if (b.screen) |s| for ([_][]const u8{ s.hsync, s.vsync, s.red, s.green, s.blue }) |pin| try add(arena, &ports, b, pin, false);

    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    try w.print(
        \\-- {s}, for the board "{s}".
        \\-- Change it as you like, then build it again: Ctrl+B in the window, or "tishtrya build".
        \\library ieee;
        \\use ieee.std_logic_1164.all;
        \\use ieee.numeric_std.all;
        \\
        \\entity {s} is
        \\    port (
        \\
    , .{ switch (example) {
        .lights => "A counter that counts tenths of a second",
        .screen => "A square on the screen that the buttons move",
        .empty => "A design that does nothing yet",
    }, b.name, name });
    for (ports.items, 0..) |p, i| {
        try w.print("        {s} : {s} ", .{ p.name, if (p.input) "in " else "out" });
        if (p.whole) try w.print("std_logic_vector({d} downto 0)", .{p.bits - 1}) else try w.writeAll("std_logic");
        try w.writeAll(if (i + 1 == ports.items.len) "\n" else ";\n");
    }
    try w.print("    );\nend entity;\n\narchitecture rtl of {s} is\n", .{name});
    const reset = if (b.reset) |r| try std.fmt.allocPrint(arena, "{f} = '{s}'", .{ pinOf(r.pin), if (r.active == .low) "0" else "1" }) else null;
    switch (example) {
        .empty => try w.writeAll("begin\n"),
        .lights => {
            try w.print("    constant last_tick : integer := {d}; -- a tenth of a second\n    signal tick : integer range 0 to last_tick := 0;\n", .{@max(1, clock.hz / 10) - 1});
            try w.writeAll("    signal count : unsigned(31 downto 0) := (others => '0');\n");
            if (b.digits.len != 0) try w.writeAll(
                \\
                \\    -- The segments of a digit, g downto a.
                \\    function segments(value : unsigned(3 downto 0)) return std_logic_vector is
                \\    begin
                \\        case value is
                \\            when x"0" => return "0111111";
                \\            when x"1" => return "0000110";
                \\            when x"2" => return "1011011";
                \\            when x"3" => return "1001111";
                \\            when x"4" => return "1100110";
                \\            when x"5" => return "1101101";
                \\            when x"6" => return "1111101";
                \\            when x"7" => return "0000111";
                \\            when x"8" => return "1111111";
                \\            when x"9" => return "1101111";
                \\            when x"A" => return "1110111";
                \\            when x"B" => return "1111100";
                \\            when x"C" => return "0111001";
                \\            when x"D" => return "1011110";
                \\            when x"E" => return "1111001";
                \\            when others => return "1110001";
                \\        end case;
                \\    end function;
                \\
            );
            try w.writeAll("begin\n    process (");
            try w.print("{s}) is\n    begin\n        if rising_edge({s}) then\n", .{ clock.pin, clock.pin });
            try w.writeAll(
                \\            if tick = last_tick then
                \\                tick <= 0;
                \\                count <= count + 1;
                \\            else
                \\                tick <= tick + 1;
                \\            end if;
                \\
            );
            if (reset) |r| try w.print("            if {s} then\n                tick <= 0;\n                count <= (others => '0');\n            end if;\n", .{r});
            try w.writeAll("        end if;\n    end process;\n\n");
        },
        .screen => {
            const divide = @max(1, (clock.hz + 12_500_000) / 25_000_000);
            try w.print(
                \\    constant last_divide : integer := {d}; -- one pixel takes one clock more than this
                \\    signal divide : integer range 0 to last_divide := 0;
                \\    signal x : integer range 0 to 799 := 0;
                \\    signal y : integer range 0 to 524 := 0;
                \\    signal left : integer range 0 to 600 := 300;
                \\    signal top : integer range 0 to 440 := 220;
                \\    signal visible, square : boolean;
                \\    signal colour : std_logic_vector(2 downto 0); -- red, green, blue
                \\begin
                \\    process ({s}) is
                \\    begin
                \\        if rising_edge({s}) then
                \\            if divide /= last_divide then
                \\                divide <= divide + 1;
                \\            else
                \\                divide <= 0;
                \\                if x /= 799 then
                \\                    x <= x + 1;
                \\                else
                \\                    x <= 0;
                \\                    if y /= 524 then
                \\                        y <= y + 1;
                \\                    else
                \\                        y <= 0;
                \\                        -- Once per picture, the square moves.
                \\
            , .{ divide - 1, clock.pin, clock.pin });
            const moves = [_][]const u8{
                "left /= 0 then left <= left - 4;",
                "left /= 600 then left <= left + 4;",
                "top /= 0 then top <= top - 4;",
                "top /= 440 then top <= top + 4;",
            };
            for (moves, 0..) |m, i| if (i < b.buttons.len) {
                const button = &b.buttons[b.buttons.len - 1 - i];
                try w.print("                        if {f} = '{s}' and {s} end if;\n", .{ pinOf(button.pin), if (button.active == .low) "0" else "1", m });
            };
            if (b.buttons.len == 0) try w.writeAll("                        if left /= 600 then left <= left + 4; else left <= 0; end if;\n");
            try w.writeAll("                    end if;\n                end if;\n            end if;\n");
            if (reset) |r| try w.print("            if {s} then\n                left <= 300;\n                top <= 220;\n            end if;\n", .{r});
            const s = &b.screen.?;
            try w.print(
                \\        end if;
                \\    end process;
                \\
                \\    -- 640 x 480 pixels, 60 pictures per second
                \\    {s} <= '0' when x < 96 else '1';
                \\    {s} <= '0' when y < 2 else '1';
                \\    visible <= x >= 144 and x < 784 and y >= 35 and y < 515;
                \\    square <= x - 144 >= left and x - 144 < left + 40 and y - 35 >= top and y - 35 < top + 40;
                \\    colour <= "000" when not visible else "110" when square else "001";
                \\
            , .{ s.hsync, s.vsync });
            for ([_][]const u8{ s.red, s.green, s.blue }, [_]u8{ 2, 1, 0 }) |pin, bit| {
                const p = find(ports.items, base(pin)).?;
                if (p.whole) try w.print("    {s} <= (others => colour({d}));\n", .{ pin, bit }) else try w.print("    {s} <= colour({d});\n", .{ pin, bit });
            }
        },
    }
    try outputs(w, b, ports.items, example);
    try w.writeAll("end architecture;\n");
    return out.written();
}

/// Everything that the example does not use, and the lights and digits.
fn outputs(w: *std.Io.Writer, b: *const board.File, ports: []const Port, example: Example) !void {
    var bit: usize = 0;
    for (b.leds) |x| {
        if (example == .lights) {
            try w.print("    {f} <= {s}count({d});\n", .{ pinOf(x.pin), if (x.active == .low) "not " else "", bit % 32 });
            bit += 1;
        } else try w.print("    {f} <= '{s}';\n", .{ pinOf(x.pin), if (x.active == .low) "1" else "0" });
    }
    var digit: usize = 0;
    for (b.digits, 0..) |x, i| {
        // Digits that share their wires all show the same here.
        const shared = x.select != null and i != 0;
        if (x.select) |pin| try w.print("    {f} <= '{s}';\n", .{ pinOf(pin), if (x.select_active == .low) "0" else "1" });
        if (shared) continue;
        const off = if (x.active == .low) "1" else "0";
        if (std.mem.indexOfScalar(u8, x.pin, ',') != null) {
            var pins = std.mem.tokenizeAny(u8, x.pin, ", ");
            var segment: usize = 0;
            while (pins.next()) |pin| : (segment += 1) {
                if (example == .lights and segment < 7)
                    try w.print("    {f} <= {s}segments(count({d} downto {d}))({d});\n", .{ pinOf(pin), if (x.active == .low) "not " else "", digit * 4 + 3, digit * 4, segment })
                else
                    try w.print("    {f} <= '{s}';\n", .{ pinOf(pin), off });
            }
        } else {
            const p = find(ports, base(x.pin)).?;
            if (example == .lights) {
                try w.print("    {s} <= {s}segments(count({d} downto {d}));\n", .{ x.pin, if (p.bits > 7) (if (x.active == .low) "'1' & not " else "'0' & ") else if (x.active == .low) "not " else "", digit * 4 + 3, digit * 4 });
            } else try w.print("    {s} <= (others => '{s}');\n", .{ x.pin, off });
        }
        digit = (digit + 1) % 8;
    }
    if (example != .screen) if (b.screen) |s| {
        try w.print("    {s} <= '1';\n    {s} <= '1';\n", .{ s.hsync, s.vsync });
        for ([_][]const u8{ s.red, s.green, s.blue }) |pin|
            try w.print("    {s} <= {s};\n", .{ pin, if (find(ports, base(pin)).?.whole) "(others => '0')" else "'0'" });
    };
}

fn base(pin: []const u8) []const u8 {
    return pin[0 .. std.mem.indexOfScalar(u8, pin, '[') orelse pin.len];
}

/// KEY[0] is KEY(0) in VHDL.
const Vhdl = struct {
    pin: []const u8,
    pub fn format(v: Vhdl, w: *std.Io.Writer) !void {
        for (v.pin) |c| try w.writeByte(if (c == '[') '(' else if (c == ']') ')' else c);
    }
};
fn pinOf(pin: []const u8) Vhdl {
    return .{ .pin = pin };
}

fn find(ports: []const Port, name: []const u8) ?*const Port {
    for (ports) |*p| if (std.ascii.eqlIgnoreCase(p.name, name)) return p;
    return null;
}

fn add(arena: Allocator, ports: *std.ArrayList(Port), b: *const board.File, pin: []const u8, input: bool) !void {
    const name = base(pin);
    if (find(ports.items, name) != null) return;
    // The file knows how many bits there are.
    var bits: u32 = 0;
    var whole = false;
    for (b.locations) |l| if (std.ascii.eqlIgnoreCase(base(l.pin), name)) {
        bits += 1;
        if (l.pin.len != name.len) whole = true;
    };
    if (bits == 0) {
        // Without places, go by what the board does with it.
        whole = pin.len != name.len;
        for ([_][]const board.File.Named{ b.buttons, b.switches, b.leds }) |list| for (list) |x| {
            if (std.ascii.eqlIgnoreCase(base(x.pin), name)) bits += 1;
        };
        for (b.digits) |x| {
            if (std.ascii.eqlIgnoreCase(x.pin, name)) {
                bits = 7;
                whole = true;
            }
            if (x.select) |s| if (std.ascii.eqlIgnoreCase(base(s), name)) {
                bits += 1;
            };
        }
        if (b.screen) |s| for ([_][]const u8{ s.red, s.green, s.blue }) |x| if (std.ascii.eqlIgnoreCase(x, name)) {
            bits = 4;
            whole = true;
        };
    }
    try ports.append(arena, .{ .name = name, .input = input, .bits = @max(1, bits), .whole = whole });
}

/// What a person tells about a board that has no pin file.
pub const NewBoard = struct { name: []const u8, mhz: f64 = 50, buttons: u32 = 4, switches: u32 = 8, leds: u32 = 8, digits: u32 = 4, screen: bool = true, buttons_low: bool = false };

/// A board file with names that everybody knows.
pub fn newBoard(arena: Allocator, q: *const NewBoard, problem: *nl.Problem) ![]const u8 {
    if (q.name.len == 0 or !(q.mhz > 0 and q.mhz <= 1000) or q.buttons > 32 or q.switches > 64 or q.leds > 64 or q.digits > 16) {
        problem.text = "a board has a name, a clock of up to 1000 MHz, and at most 32 buttons, 64 switches, 64 lights and 16 digits";
        return error.BadNetlist;
    }
    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    try w.print(".{{\n    .name = \"{f}\",\n    .clocks = .{{.{{ .pin = \"clk\", .hz = {d} }}}},\n    .reset = .{{ .pin = \"rst\" }},\n", .{ std.zig.fmtString(q.name), @as(u64, @intFromFloat(@round(q.mhz * 1e6))) });
    for ([_]struct { []const u8, []const u8, u32 }{ .{ "buttons", "btn", q.buttons }, .{ "switches", "sw", q.switches }, .{ "leds", "led", q.leds } }) |x| {
        if (x[2] == 0) continue;
        try w.print("    .{s} = .{{\n", .{x[0]});
        for (0..x[2]) |i| try w.print("        .{{ .name = \"{s}{d}\", .pin = \"{s}[{d}]\"{s} }},\n", .{ x[1], i, x[1], i, if (q.buttons_low and x[1][0] == 'b') ", .active = .low" else "" });
        try w.writeAll("    },\n");
    }
    if (q.digits != 0) {
        try w.writeAll("    .digits = .{\n");
        for (0..q.digits) |i| try w.print("        .{{ .name = \"hex{d}\", .pin = \"hex{d}\" }},\n", .{ i, i });
        try w.writeAll("    },\n");
    }
    if (q.screen) try w.writeAll("    .screen = .{ .hsync = \"vga_hs\", .vsync = \"vga_vs\", .red = \"vga_r\", .green = \"vga_g\", .blue = \"vga_b\" },\n");
    try w.writeAll("}\n");
    return out.written();
}

test "a new board and all examples" {
    var state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer state.deinit();
    const a = state.allocator();
    var problem: nl.Problem = .{};
    const f = try board.parseFile(a, try newBoard(a, &.{ .name = "Mine \"1\"", .mhz = 27.5 }, &problem), &problem);
    try std.testing.expectEqual(27_500_000, f.clocks[0].hz);
    const text = try write(a, "game", &f, .screen, &problem);
    try std.testing.expect(std.mem.indexOf(u8, text, "btn : in  std_logic_vector(3 downto 0)") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "vga_r <= (others => colour(2));") != null);
    _ = try write(a, "game", &f, .lights, &problem);
    _ = try write(a, "game", &f, .empty, &problem);
}
