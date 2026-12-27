# Using Tishtrya

How to run a VHDL design on a virtual board. Every example uses
[Butterfly-Escape](https://github.com/Ohtears/Butterfly-Escape-VHDL), the game
that serves as Tishtrya's guinea pig. How Tishtrya works inside is in
[codebase.md](codebase.md).

You can play in a [window](#play-in-the-window), save pictures of the screen, or
write the outputs of every clock to a text file. A program or an AI agent can also
[play](#5-let-a-program-or-an-agent-play).

```
 your VHDL ──► netlist.sh ──► NETLIST.json ──┐
                                             ├──► tishtrya-window   play
 boards/de0-cv.zon ──────────────────────────┼──► tishtrya run      pictures, outputs
 your .qsf, only if your names differ ───────┴──► tishtrya serve    programs, agents
```

## 1. Build Tishtrya

You need Zig 0.16, GHDL and Yosys
([installing them](../README.md#installing-the-synthesis-tools)).

```sh
zig build -Doptimize=ReleaseFast
```

The program is `zig-out/bin/tishtrya`. The examples below just say `tishtrya`.

The window is built separately, because it needs SDL3 and DVUI. The first time, Zig
downloads them (about 1.4 GB unpacked, in `app/zig-pkg`) and builds them:

```sh
cd app
zig build -Doptimize=ReleaseFast
```

That gives `app/zig-out/bin/tishtrya-window`.

## 2. Make a netlist

```sh
scripts/netlist.sh TOP OUT.json FILE.vhd...
```

`TOP` is your top-level entity. The files can be in any order. For Butterfly-Escape:

```sh
git clone https://github.com/Ohtears/Butterfly-Escape-VHDL.git
scripts/netlist.sh butterfly_escape \
    game.json $(find Butterfly-Escape-VHDL/rtl -name '*.vhd')
```

You do not have to say which VHDL it is:

| Your code | What happens |
| --- | --- |
| VHDL-2008 or VHDL-93 | The first is tried, then the second. To choose: `GHDL_FLAGS=--std=93c` |
| Old packages such as `std_logic_unsigned` | Accepted |
| A signal that keeps its value without a clock (a latch) | A warning, because it is usually a mistake |
| `inout` ports that nothing uses | Accepted |
| A signal or variable that gets a value but is never read | A warning, with the lines. It costs work and is often a mistake |
| A register that loads without a clock (`if start = '0' then r <= other`) | Accepted |
| The same, but it loads a value made from itself (`r <= next(r)`) | A warning, with the lines. On a real board this gives a random number. Here it makes one step per clock of the board, so every run gives the same numbers |
| Other logic that feeds itself without a clock | Refused, with the lines. It never settles |

`x**2` with a signal `x` needs our build of GHDL.
Older versions of GHDL lose the start value of registers with an asynchronous reset or
load. They then start with 0. Use one that is built from its current source.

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

Give Tishtrya the pin file that your project already has. You do not have to
write anything:

```sh
tishtrya board game.json boards/de0-cv.zon Butterfly_Escape.qsf
```

| File | From |
| --- | --- |
| `.qsf` | Quartus |
| `.xdc` | Vivado |
| `.ucf` | ISE, for Spartan-6 and older |
| `.lpf` | Lattice tools, nextpnr-ecp5 |
| `.pcf` | iCE40 tools |

The file says that your port `fire` is at pin U7 of the chip, and the board file
says that the button `KEY[0]` is at pin U7. So `fire` is that button, whatever
its name is.

No such file yet? Then write a small pins file, with one line for every name
that differs, like [`vga.pins.zon`](../bench/designs/vga.pins.zon):

```zig
.{
    .{ .board = "CLOCK_50", .design = "clk" },
    .{ .board = "SW[0]", .design = "rst" },
    .{ .board = "VGA_R", .design = "q[15:12]" },
}
```

A pin is a whole port (`VGA_HS`), one bit (`KEY[0]`) or several (`q[15:12]`).
Bits are counted from 0 at the right.

## 4. Run it

This presses the start button for one millisecond and saves the picture:

```sh
tishtrya run game.json 2600000 --board boards/de0-cv.zon \
    --press KEY2@50000-99999 --mode compiled --picture game.png
```

```
2600000 clocks in 1.84 s: 1413779 clocks per second, 1467 of 12053 steps per clock
2 pictures of 640 x 480, 59.5 per second on the board
note: the picture starts at column 112, line 12 after the syncs; 144 and 35 are standard
```

The note is about this game: its back and front porch are swapped. The virtual
screen adjusts itself, like a real monitor.

| Option | Meaning |
| --- | --- |
| `--board FILE` | The board |
| `--pins FILE` | Your `.qsf`, `.xdc`, `.ucf`, `.lpf` or `.pcf` file, or a pins file, if your names differ |
| `--press KEY2@A-B` | Hold a button, or switch on a switch, from clock A to B |
| `--press SW0` | The same, all the time |
| `--mode compiled` | Fastest. The first run of a design first builds it, which took 26 seconds for Butterfly-Escape |
| `--picture FILE.png` | Save the last complete picture |
| `--pictures FOLDER` | Save every picture: `0001.png`, `0002.png`, ... |
| `--trace FILE` | Write the outputs in hex, one line per clock |
| `--outputs A,B` | Only these outputs, in this order |

`tishtrya` without arguments lists all options. Time is counted in clocks: at
50 MHz, 50,000 clocks are one millisecond, and one VGA picture is 840,000. The
first complete picture can take two of those, because it starts with a vsync.
The screen shows 640 x 480 only, for now.

## 5. Let a program or an agent play

```sh
tishtrya serve game.json --board boards/de0-cv.zon --mode compiled
```

This reads commands, one JSON object per line, and answers each with one line:

```
{"do":"run","clocks":50000}
{"ok":true,"stopped":"clocks","pictures":0,"clock":50000}
{"do":"press","name":"KEY2"}
{"ok":true,"clock":50000}
{"do":"run","clocks":50000}
{"ok":true,"stopped":"clocks","pictures":0,"clock":100000}
{"do":"release","name":"KEY2"}
{"ok":true,"clock":100000}
{"do":"run","pictures":2}
{"ok":true,"stopped":"pictures","pictures":2,"clock":2520004}
{"do":"picture","file":"game.png"}
{"ok":true,"picture":2,"width":640,"height":480,"file":"game.png","clock":2520004}
```

| Command | Other fields | What it does |
| --- | --- | --- |
| `info` | | What the design and the board have |
| `run` | `clocks`, `pictures`, or both | Runs until that many clocks or new pictures |
| | `until`: `signal`, `is` | Also stops when the signal has that value, or changes if `is` is left out. Needs `clocks` as a limit |
| `press`, `release` | `name` | Holds or releases a button; switches a switch on or off |
| `set` | `name`, `value` | Gives an input a value, also without a board |
| `look` | | Lights, digits and pressed buttons |
| `picture` | `file` | The last complete picture; without `file`, as base64 in `png` |
| `signals` | `match` | Names of signals inside the design that contain this text |
| `read` | `signals` | Their values. `null` if a value is not known, see below |
| `save`, `load` | `name` | Remembers everything, and goes back to it. Only until `quit` |
| `quit` | | Ends. The end of the input does the same |

- The design stands still between commands. A press is only seen when you `run`.
- An error is `{"ok":false,"error":"..."}`, and you can go on.
- An `id` in a command comes back in its answer.
- Numbers of more than 53 bits are text, like `"0x1F..."`, because many languages
  would round them.
- `null` is rare. Some variables always get a new value before they are used, so their old
  value changes nothing, and many pieces of time run without checking it. If you read one,
  Tishtrya runs the last clocks again to find its value. Only when it had no new value
  since then, for example just after `load`, the answer is `null`, never a wrong number.
  With `--threads 1` every value is always known.
- `until` looks at every clock. That costs little for a register, but for the result
  of a lot of logic it can be slower than a plain `run`.

**A file with commands is a recording.** Time is counted in clocks, so the same
commands always give the same answers:

```sh
tishtrya serve game.json --board boards/de0-cv.zon --mode compiled < play.jsonl
```

## Play in the window

```sh
tishtrya-window game.json --board boards/de0-cv.zon
```

It shows the screen, digits, lights, switches and buttons that your design uses. The
first time, it builds machine code for your design, which takes about 5 seconds
for a game.

| To do this | Use |
| --- | --- |
| Hold a button | Hold the mouse on it, or the key with its number: `2` for `KEY2` |
| Turn a switch | Click it |
| Pause and continue | `Pause`, or the space bar |
| Go on by one picture | `Next picture`, or `N` |
| Remember this moment, and return to it | `Save point`, `Go back` |
| Keep the screen as a PNG | `Save picture` |
| Keep everything you did | `Save recording` |

- At the top right you see how many times slower than the real board it runs. It is
  never faster than the board, and no clock is ever left out.
- Every press shows 100 ms late, always the same. If your computer is too slow for the
  board, the window looks for a slower speed that it can hold.
- Files are saved in the folder where you started the window.
- A recording has the [commands of `serve`](#5-let-a-program-or-an-agent-play), so an agent can go on exactly where you stopped:
  `tishtrya serve game.json --board boards/de0-cv.zon < recording-5984004.jsonl`
- `--pins`, `--mode` and `--clock` work as in `tishtrya run`.

## Add your own board

Make the board file from a pin file of that board. The makers of most boards
offer one, or take it from any project that runs on it:

```sh
tishtrya import Butterfly_Escape.qsf boards/my-board.zon --name "My board"
```

```
206 pins, chip 5CEBA4F23C7
  clock     CLOCK_50      50000000 Hz
  reset     RESET_N       active low
  button    KEY           4, active low
  switch    SW            10, active high
  ...
Left out: DRAM_ADDR, DRAM_BA, ...
```

Parts are recognised by their names, such as `KEY`, `btnC`, `SW`, `LEDR`, `HEX0`
and `VGA_R`. **Check the active levels**, because a pin file does not contain
them. If something is wrong, delete the file and run it again with:

| Option | Meaning |
| --- | --- |
| `--low KEY,LEDR` | These are pressed or lit when they are 0 |
| `--high KEY` | These when they are 1 |
| `--switches KEY` | These are switches that stay on, not buttons |
| `--first-digit left` | Digits that share their wires: digit 0 is on the left |
| `--mhz 25` | Speed of the clocks, if the file does not say it |

If the maker's file has a `#` in front of every line, remove it from the lines
of the parts you want.

You can also change the board file by hand:

| Field | Contains |
| --- | --- |
| `name`, `chip` | Name of the board, and its FPGA |
| `clocks` | Pin and speed. A design can use several, but only of one speed for now |
| `reset` | Pin, and how many clocks it is active at the start |
| `buttons`, `switches` | Name for `--press`, and pin |
| `leds`, `digits` | Name and pin. A digit has 7 or 8 bits, and segment a (top) is bit 0 |
| `screen` | VGA pins: `hsync`, `vsync`, `red`, `green`, `blue` |
| `locations` | Where every pin is on the chip. Needed to use a `.qsf` or similar file |

**Digits that share their wires** have the same `pin`, and `select` says whose turn it is:

```
.digits = .{
    .{ .name = "digit0", .pin = "seg", .active = .low, .select = "an[0]", .select_active = .low },
    .{ .name = "digit1", .pin = "seg", .active = .low, .select = "an[1]", .select_active = .low },
},
```

`tishtrya import` writes this if it finds one port for the segments and one called `an` or
similar. It takes bit 0 as the digit on the right. If it is on the left of your board, add
`--first-digit left`. The first digit in the file is shown on the right.

If every segment has a pin of its own, `pin` names them all, from segment a on:
`"seg_a,seg_b,seg_c,seg_d,seg_e,seg_f,seg_g"`.

Only `name` and `clocks` are required. `active = .low` means that 0 is pressed
or lit; without it, 1 is.

## Use all processor cores

`--mode compiled` runs many pieces of time at once, if that is faster. You do not
have to do anything. The result is always the same as without
([how](codebase.md#how-pieceszig-works)). After a run you see what happened:

```
2997 pieces of 20000 clocks on 18 threads, 7 wrong predictions
```

| Option | Meaning |
| --- | --- |
| `--threads 1` | One clock after the other |
| `--threads N` | Always run N pieces at once, even if that is slower |
| `--piece N` | Clocks in one piece, 20000 if you leave it out |

`run`, `serve` and the window take these options. To keep the computer free for other
work, use a small number like `--threads 6`.

## Use the GPU

```bash
tishtrya run game.json 1000000000 --board boards/de0-cv.zon --mode gpu
```

You need an NVIDIA GPU, its driver, and `nvcc` from the CUDA toolkit on PATH (or its path
in `NVCC`). The first run of a design builds it, which took 21 seconds for
Butterfly-Escape. The result is always the same as without a GPU.

| Option | Meaning |
| --- | --- |
| `--threads N` | The most pieces in a batch, as many as your GPU runs well if you leave it out, at most 16384. Fewer if it has too little memory |
| `--piece N` | Clocks in one piece, 400 if you leave it out |

The GPU pays for long runs of a large design that can be predicted. For a short run, or a
small design, `--mode compiled` is faster.

`serve` and the window take the same option. The GPU then runs ahead while nobody touches
the board. When you press a button, it goes back and calculates again. The window shows
everything 100 ms late to hide that. Sometimes 100 ms are not enough, and the picture
stands still for a moment. That happens less when you play longer, because Tishtrya
learns which registers it must predict. It remembers them for the next start, in
`~/.cache/tishtrya/learned`, one small file for each design. You can delete that folder at
any time: results never depend on it, only the speed.

## How predictable is your design?

Pieces only help if the state of a design can be predicted. This shows it for yours:

```sh
tishtrya run game.json 40000000 --board boards/de0-cv.zon --mode compiled --predict 200000
```

```
195 of 200 predictions right, 200000 clocks ahead. 9 of 174 registers predicted, ...
  random_32bit: xor of bits, every 1 clocks
  u_vga_controller.currentvpos: repeats after 840000 clocks
  u_ball_shift.spawn_counter: changes by 1 in 1 clocks
  ...
  wrong 3 times: u_ball_shift.spawn_counter, now predicted
```

The middle part shows the [formulas](codebase.md#how-formulaszig-works) that were found.
"No formula" means that predicting this design takes longer.

The run itself gives the same results as always.

## If something goes wrong

| Message | What to do |
| --- | --- |
| `This GHDL is too old` | Install a newer GHDL, or put the right one first on `PATH` |
| `the design uses no clock of this board` | Add the pin file of your project |
| `the design has no input called ...` | A name in the pins file is wrong; the message lists the right ones |
| `the board has no pin called ...` | Look at the names in the board file |
| `the pin file is for chip ...` | The project was made for another board |
| `they must be neighbouring bits` | The colours or segments are spread over your ports, which is not possible yet |
| `no complete picture yet` | Run more clocks; the message says how many |
| `the design uses no screen of this board` | Connect the VGA pins, for example with your `.qsf` file |
| `two parts of the board drive the same input` | One port is connected twice |
| `no signal called ...` | Synthesis removes signals that nothing uses. Search with `signals` |
| `the design never settles` | A register triggers itself through its own clock or reset |
