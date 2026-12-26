# Using Tishtrya

How to run a VHDL design on a virtual board. Every example uses
[Butterfly-Escape](https://github.com/Ohtears/Butterfly-Escape-VHDL), the game
that serves as Tishtrya's guinea pig. How Tishtrya works inside is in
[codebase.md](codebase.md).

There is no window yet, see the [roadmap](roadmap.md). For now the result is a
text file with the outputs of every clock.

```
 your VHDL ──► netlist.sh ──► NETLIST.json ──┐
                                             ├──► tishtrya run ──► outputs, speed
 boards/de0-cv.zon ──────────────────────────┤
 pins file, only if your names differ ───────┘
```

## 1. Build Tishtrya

You need Zig 0.16, GHDL and Yosys
([installing them](../README.md#installing-the-synthesis-tools)).

```sh
zig build -Doptimize=ReleaseFast
```

The program is `zig-out/bin/tishtrya`. The examples below just say `tishtrya`.

## 2. Make a netlist

```sh
scripts/netlist.sh TOP OUT.json FILE.vhd...
```

`TOP` is your top-level entity. The files can be in any order. For
Butterfly-Escape, which needs two extra GHDL options:

```sh
git clone https://github.com/Ohtears/Butterfly-Escape-VHDL.git
env GHDL_FLAGS="-fsynopsys -fexplicit" scripts/netlist.sh butterfly_escape \
    game.json $(find Butterfly-Escape-VHDL/rtl -name '*.vhd')
```

## 3. Connect it to a board

A board file describes one board, for every project. It is not tied to a brand:
a board that does not exist works just as well.

| Board | File |
| --- | --- |
| Terasic DE0-CV | `boards/de0-cv.zon` |

```sh
tishtrya board game.json boards/de0-cv.zon
```

```
Terasic DE0-CV
  clock     CLOCK_50      50000000 Hz
  clock     CLOCK2_50     50000000 Hz
  reset     RESET_N       low, first 4 clocks
  button    Key[0]        KEY0, active low
  ...
  screen    VGA_B         blue

  not used by the design: CLOCK3_50, CLOCK4_50
```

Butterfly-Escape uses the board's own names, so there is nothing else to do.
Upper and lower case are the same, as in VHDL.

### If your names are different

Write a pins file with one line for every pin whose name differs. It has the job
of the pin assignments in Quartus or of an `.lpf` file. This is a part of
[`bench/designs/vga.pins.zon`](../bench/designs/vga.pins.zon):

```zig
.{
    .{ .board = "CLOCK_50", .design = "clk" },
    .{ .board = "SW[0]", .design = "rst" },
    .{ .board = "VGA_R", .design = "q[15:12]" },
}
```

```sh
tishtrya board vga.json boards/de0-cv.zon bench/designs/vga.pins.zon
```

A pin is a whole port (`VGA_HS`), one bit (`KEY[0]`) or several (`q[15:12]`).
Bits are counted from 0 at the right.

## 4. Run it

This runs 900,000 clocks and holds a button down for a while:

```sh
tishtrya run game.json 900000 --board boards/de0-cv.zon \
    --press KEY2@50000-99999 --mode compiled --trace out.txt
```

| Option | Meaning |
| --- | --- |
| `--board FILE` | The board |
| `--pins FILE` | The pins file, if you need one |
| `--press KEY2@A-B` | Hold a button, or switch on a switch, from clock A to B |
| `--press SW0` | The same, all the time |
| `--mode compiled` | Fastest. The first run of a design first builds it, which took 26 seconds for Butterfly-Escape |
| `--trace FILE` | Write the outputs in hex, one line per clock |
| `--outputs A,B` | Only these outputs, in this order |

`tishtrya` without arguments lists all options. Time is counted in clocks: at
50 MHz, 50,000 clocks are one millisecond, and one VGA picture is 840,000.

## Describe your own board

Copy `boards/de0-cv.zon` and change it. This is a complete small one:

```zig
.{
    .name = "My board",
    .clocks = .{.{ .pin = "CLK", .hz = 25_000_000 }},
    .reset = .{ .pin = "RESET_N", .active = .low, .clocks = 4 },
    .buttons = .{.{ .name = "FIRE", .pin = "BTN[0]", .active = .low }},
    .leds = .{.{ .name = "LED0", .pin = "LED[0]" }},
}
```

| Field | Contains |
| --- | --- |
| `name` | Name of the board |
| `clocks` | Pin and speed. A design can use several, but only of one speed for now |
| `reset` | Pin, and how many clocks it is active at the start |
| `buttons`, `switches` | Name for `--press`, and pin |
| `leds`, `digits` | Name and pin. A digit has 7 or 8 bits, and segment a (top) is bit 0 |
| `screen` | VGA pins: `hsync`, `vsync`, `red`, `green`, `blue` |

Only `name` and `clocks` are required. `active = .low` means that 0 is pressed
or lit; without it, 1 is.

## If something goes wrong

| Message | What to do |
| --- | --- |
| `the design uses no clock of this board` | Connect your clock in a pins file |
| `the design has no input called ...` | A name in the pins file is wrong; the message lists the right ones |
| `the board has no pin called ...` | Look at the names in the board file |
| `two parts of the board drive the same input` | One port is connected twice |
| `the design never settles` | A register triggers itself through its own clock or reset |
