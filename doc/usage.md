# Using Tishtrya

How to run a VHDL design on a virtual board. How Tishtrya works inside is in
[codebase.md](codebase.md).

| You want to | Read |
| --- | --- |
| Write hardware and play with it | [The window](#2-the-window) |
| Do the same from a terminal or a script | [The command line](#3-the-command-line) |
| Use your own board | [Boards](#4-boards) |
| Let an AI agent write and test hardware | [Agents](#5-ai-agents) |
| Test a design in a script, clock by clock | [Working with files](#working-with-files) |

```
 your VHDL ────────┐                          ┌──► window
                   ├──► the open board ◄──────┼──► command line
 board or pin file ┘    (one for all)         └──► programs, AI agents
```

The window and the command line use the same open board. Press a button with one, and
you see it in the other.

## 1. Get Tishtrya

Every [release](https://github.com/Alireza-Sobhdoost/Tishtrya/releases) has the window and the
command line as separate files; the [README](../README.md#download) says which one you need.
Or build it yourself. You need Zig 0.16, GHDL and Yosys
([installing them](../README.md#installing-the-synthesis-tools)).

```sh
zig build -Doptimize=ReleaseFast
```

The program is `zig-out/bin/tishtrya`.

The window is built separately, because it needs SDL3 and DVUI. The first time, Zig
downloads them (about 1.4 GB unpacked, in `app/zig-pkg`) and builds them:

```sh
cd app
zig build -Doptimize=ReleaseFast
```

If it stops at `libdecor` with `ReadFailed`: since December 2026 its server packs that file
with bzip2, which Zig cannot read. Pack it again, still in `app`, and build once more:

```sh
curl -L https://gitlab.freedesktop.org/libdecor/libdecor/-/archive/0.2.5/libdecor-0.2.5.tar.gz |
    bzip2 -dc | gzip > libdecor.tar.gz
zig fetch libdecor.tar.gz && rm libdecor.tar.gz
```

That gives `app/zig-out/bin/tishtrya-window`. To type only `tishtrya` and
`tishtrya-window`, as this guide does, put both folders on your `PATH`:

```sh
export PATH="$PATH:$PWD/../zig-out/bin:$PWD/zig-out/bin"      # bash, zsh, in app/
set -gx PATH $PATH $PWD/../zig-out/bin $PWD/zig-out/bin       # fish, in app/
```

### Get a newer version

| Where | How |
| --- | --- |
| Window | **Help**, **Look for a newer version**. It shows what it would replace, and waits for **Update** |
| Terminal | `tishtrya update`, or `tishtrya update --check` to only look |
| AI agent | Ask it to look for a newer Tishtrya. It should ask you before it installs one |

Each of them replaces the command line and the window, if they are older. Start the window and
your agent again afterwards.

- A download must have the SHA-256 that GitHub says, and must start on your computer. Otherwise
  the old version stays.
- An AppImage and `Tishtrya.app` are replaced where they are and keep their names. Packages
  (`.deb`) go through `apt`, which asks for your password.
- What you built from source stays: use `git pull` and build again.
- The window looks by itself once a day, in the background, and shows a small note at the top
  if there is something. Without internet nothing happens until the next day. To switch it off:
  **Settings**, **New versions**, or `tishtrya settings --updates off`.
- It uses `curl` if you have it, also through your proxy (`https_proxy`). GitHub sees your
  address, as with every download, and nothing about you or your designs.

## 2. The window

```sh
tishtrya-window                      # start page
tishtrya-window game.vhd             # open a design
tishtrya-window my-game/ board.qsf   # a folder, with a pin file
```

| On the start page | What happens |
| --- | --- |
| New project | A folder in `~/Tishtrya` with a small design that already works on your board. Change it as you like |
| Open a folder | Choose the folder of your project, or drop it on the window. Then a page asks which entity is the whole design (the likely one is already chosen) and shows its [board as a table](#the-table-of-the-board) |
| Choose a pin file | Makes a board from the pin file of any project |
| Your projects | Opens one again with its board and its settings, and tells which files changed since last time |

The mouse, `Tab` or `←` and `→` choose a door, `Enter` opens it. Single VHDL files can be
opened in the menu File: what they need is found in the folders around them. Every file
window begins in the folder of your project. **File > Top entity and board**
shows the page again.

### The table of the board

Before a design runs for the first time, you see a row for every port: which part it is,
its pins, whether it is on at 0 or at 1, the speed of the clock, and on which side the
first digit is. Click a cell to change it.

The last column says where a value comes from. **A guess** means that no file says it, so
look at these: if buttons do nothing or lights are the wrong way round, it is one of them.
Once you have turned the digits of a board around, every design with the same digit pins
is right from the start. In a terminal, `tishtrya setup FOLDER` shows the same table, and
`open` takes `--low`, `--high`, `--first-digit` and `--mhz`.

Your VHDL stays where it is, and nothing is written next to it. The first time, Tishtrya
builds machine code for your design, which takes about 5 seconds for a game.

| To do this | Use |
| --- | --- |
| Hold a button | Hold the mouse on it, or the key with its number: `2` for `KEY2` |
| Turn a switch | Click it, or `Shift` and its number |
| See what a part is connected to | Click it: signal, pin and value are listed |
| Pause and go on | `Space` |
| Go on by one picture | `N` |
| Remember this moment, and go back to it | `F5`, `F9` |
| Press the reset button | `R` |
| Open the VHDL in your editor, reload it | `Ctrl+E`, `Ctrl+R` |
| Waves, advice, terminal | `Ctrl+2`, `Ctrl+3`, `Ctrl+4` |
| Memory debugger | `Ctrl+5` |
| All shortcuts | `F1` |

- **After a change of the VHDL**, a message lists the changed files, those of the design
  and others. Press **Reload** or `Ctrl+R`. If there is a mistake, you see its file and
  line, and the design from before goes on running.
- **If the VHDL reads a file**, as the program of a processor or a picture
  (`file_open`, `readline`), put it in the folder of that VHDL file or up to 3 folders above.
  A new version of it counts as a change too.
- **An icon in the dock of Linux**: Settings > Add Tishtrya with its icon. This makes an
  entry for you alone, in `~/.local/share/applications`.
- **Waves** of any signal inside the design. On the left are all its parts, by the names
  that they have in the VHDL (`u_ball : entity ...` is `u_ball`). Click a part to open it, and
  a signal to show it or take it away. **+ all** adds up to 64 signals of a part at once.
  Pause, then drag the line, or step with `←` and `→`.
- **Find a signal** with `Ctrl+F`, in all parts. The text can be a
  [regular expression](#find-signals-with-regular-expressions). `Enter` adds the first one
  that was found, `Esc` shows all parts again.
- **Colours**: the signals of each part have their own colour. To choose another one, click the
  coloured square before the name. Colours and signals stay after a reload, but not after closing.
- **Closer and wider**: turn the wheel of the mouse over the waves, or click Closer and
  Wider, to see from 10 to 250,000 clocks. To go to the side, turn a wheel that goes sideways, or two fingers.
- **Advice** shows waste, slow logic and probable mistakes in your design.
- **"A part of this design never runs"** stands above the board if the code waits for the
  edge of one signal inside the edge of another, as `rising_edge(tick)` inside
  `rising_edge(clk)`. What it controls stands still, in a VHDL simulator too.
- At the bottom you see how the speed compares with the real board. It is never faster,
  and no clock is ever left out.
- Every press shows 100 ms late, always the same. If your computer is too slow for the
  board, the window looks for a slower speed that it can hold.
- `--board`, `--pins`, `--top`, `--clock` and `--mode` can be added to the command.

### Inspecting memory

Open **Memory** in the sidebar, press `Ctrl+5`, or run `tishtrya show memory`.
Choose an inferred array. The grid shows one hexadecimal word per cell. Add the
column offset to the row address to get the word’s address. Use **Previous** and
**Next** to page through it, or enter a word address in decimal or `0x` hex.
These are synthesized word addresses, not CPU byte addresses or necessarily the
original VHDL array indices.

The snapshot has its own simulator clock. During live play the simulator can be
slightly ahead of the displayed board. Click **Pause to step**, then use **−1 clock**
and **+1 clock** (or `←` and `→`) to inspect one simulator clock at a time.
The view is read-only.

This works for RAM and ROM that remain as memory cells after synthesis, including
arrays that represent cache banks or model external SRAM/DRAM. It does not show
physical chips, decode cache tags or ways automatically, or recover arrays that
synthesis optimized away or turned into individual registers. Undefined
initialization bits display as zero, matching the simulator’s stored values.

Try the [memory debugger sample](../tests/memory-debug/README.md).

## 3. The command line

These commands work on the board that is open in the window. Without a window, start
`tishtrya host` first and leave it running in another terminal.

```sh
tishtrya new "Ball game" --example screen      # or: tishtrya open game.vhd
tishtrya press KEY3 --for 200ms
tishtrya pause
tishtrya run 3 pictures
tishtrya picture game.png
tishtrya read left
```

| Command | What it does |
| --- | --- |
| `open`, `entities`, `new`, `build`, `close`, `projects` | Projects. `entities FOLDER` lists what could be the `--top` of `open` |
| `boards`, `board add`, `board new`, `board use`, `board remove`, `board fix` | [Boards](#4-boards) |
| `tools`, `settings --ghdl FOLDER` | Which GHDL, Yosys and Zig are used, and how to choose others |
| `state` | What the board shows, has and does |
| `go`, `pause`, `next`, `reset` | Real speed, stand still, one picture, reset button |
| `press`, `release`, `set` | Buttons, switches and inputs |
| `run 20ms`, `run 5000`, `run 3 pictures` | Exactly so long, then stand still |
| `until lives=0 --within 5s` | Until a signal has a value |
| `back`, `remember`, `go-back` | Go back in time |
| `signals`, `read`, `waves`, `watch` | Look inside the design |
| `picture`, `window` | The screen of the board, or the whole window, as a PNG |
| `advice`, `log`, `recording` | What could be better, what was done, and a file of it |

`tishtrya signals '^u_.*state$' --regex` finds signals with a regular expression.
`tishtrya watch u_ball.state --add --colour red` shows one in the window. The colours are
turquoise, blue, green, orange, red, pink, purple and grey. Without `--add`, only the signals
of this command are shown.

`tishtrya help` lists every option. Add `--json` for an answer that a program can read.
In the window, `Ctrl+4` opens a terminal for the same commands, without the word
`tishtrya`.

### Find signals with regular expressions

| Write | It finds |
| --- | --- |
| `state` | This text anywhere in a name. Large and small letters are the same |
| `^u_ball` | Names that begin with it |
| `state$` | Names that end with it |
| `.` and `.*` | Any character, and any text |
| `[xy]`, `[0-9]`, `[^a-z]` | One of these characters, or none of them |
| `(ram\|rom)` | One or the other |
| `a*`, `a+`, `a?`, `a{2,4}` | Any number of times, at least once, at most once, 2 to 4 times |
| `\d`, `\w`, `\s`, `\b` | A digit, a letter or digit or `_`, a space, the edge of a word |
| `\.` | A real point, as between a part and its signal |

## 4. Boards

```sh
tishtrya boards
tishtrya board add Butterfly_Escape.qsf --name "My board" --use
tishtrya board new Mine --buttons 4 --leds 8 --digits 4 --mhz 100
```

A board can come from the pin file of any project that runs on it, or from the maker of
the board:

| File | From |
| --- | --- |
| `.qsf` | Quartus |
| `.xdc` | Vivado |
| `.ucf` | ISE, for Spartan-6 and older |
| `.lpf` | Lattice tools, nextpnr-ecp5 |
| `.pcf` | iCE40 tools |

If you open a design together with its pin file, you do not even have to add the board:
Tishtrya makes one with exactly these pins. If there is no pin file at all, it makes a
board that has a part for every port of the design.

A pin file does not say everything, so Tishtrya looks for the rest:

| What | Where it comes from, the first that knows it |
| --- | --- |
| Whether a button or the reset gives 0 or 1 | A comment behind its pin (`# active-low`), the name (`rst_n`, `KEY`), then the VHDL (`if reset = '0'`) |
| Speed of the clock | The file, `--mhz`, a comment behind its pin (`# 24MHz`), the name (`CLOCK_50`), or 50 MHz as a guess |
| Place of a digit, light or button | The number in its name: `HEX0` is on the right |
| Side of the first digit, if digits share their wires | A guess: on the right. No file says it |

**If something is the wrong way round**, click *Digits*, *Buttons* or *Lights* on the board
and turn it around at the right. The project remembers it. In a terminal:

```sh
tishtrya board fix --first-digit left       # or right, or other
tishtrya board fix --low reset,btn          # these give 0 when pressed; --high for 1
```

## 5. AI agents

An agent can do everything that you can: write VHDL, build it, press buttons, see the
screen, and read every signal. You see all of it in the window, live.

First install Tishtrya itself: the agent starts the command `tishtrya`, so it must be on
`PATH`. The installer for Windows and the `.deb` do that.

**Claude Code** takes the MCP server and the skills from our repository. Type in it:

```
/plugin install tishtrya --marketplace Alireza-Sobhdoost/Tishtrya
```

An older one than 2.1.275 needs two steps: `/plugin marketplace add Alireza-Sobhdoost/Tishtrya`,
then `/plugin install tishtrya@tishtrya`.

**Other agents**, in a terminal:

```sh
tishtrya skills                                     # teach agents how, once
codex mcp add tishtrya -- tishtrya mcp              # Codex
opencode mcp add tishtrya -- tishtrya mcp           # opencode
claude mcp add tishtrya -- tishtrya mcp             # Claude Code without the plugin
```

Any other program with MCP: the command is `tishtrya`, its argument `mcp`.

Then ask for something: *"Make a game where I catch falling stars, and test it."* If no
window is open, the agent opens one.

| Tool | What the agent does with it |
| --- | --- |
| `new_project`, `open`, `build` | Starts, and builds again after a change. Mistakes come with file and line |
| `run`, `press` | Runs an exact time, or until something happens; uses buttons and switches |
| `picture`, `state` | Sees the screen, the window, lights and digits |
| `signals`, `waves` | Looks inside the design, also at the clocks before |
| `advice` | Finds waste and probable mistakes |
| `commands` | Everything else on the [command line](#3-the-command-line) |
| `update` | Looks for a [newer Tishtrya](#get-a-newer-version), and installs it if you agree |

- Agents without MCP can use the command line. The skills explain both.
- `tishtrya skills --here` copies the skills only into the project in this folder.
- An agent may press buttons. To let it only look, click `It can press: only let it look` at
  the bottom of the window, or type `tishtrya settings --agent look`.
- The page Terminal shows what the agent did. For an agent, the design stands still between
  its steps. Press `Space` to go on playing.

## Working with files

The commands below do not need an open board. They take files, run them exactly, and end.
That is right for scripts and tests. `tishtrya help files` lists all options.

The examples use
[Butterfly-Escape](https://github.com/Ohtears/Butterfly-Escape-VHDL), the game
that serves as Tishtrya's guinea pig.

```
 your VHDL ──► tishtrya netlist ► NETLIST.json ┐
                                              ├─► tishtrya run      pictures, outputs
 boards/de0-cv.zon ───────────────────────────┤
 your .qsf, only if your names differ ────────┴─► tishtrya serve    programs
```

### Make a netlist

```sh
tishtrya netlist TOP OUT.json FILE.vhd...
```

`TOP` is your top-level entity. The files can be in any order. For Butterfly-Escape:

```sh
git clone https://github.com/Ohtears/Butterfly-Escape-VHDL.git
tishtrya netlist butterfly_escape \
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

`x**2` with a signal `x` needs a GHDL that was built after 2026-12-27.
Older versions of GHDL lose the start value of registers with an asynchronous reset or
load. They then start with 0. Use one that is built from its current source.

### Connect it to a board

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

#### If your names are different

Give Tishtrya the [pin file](#4-boards) that your project already has. You do not have to
write anything:

```sh
tishtrya board game.json boards/de0-cv.zon Butterfly_Escape.qsf
```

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

### Run it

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

`tishtrya help files` lists all options. Time is counted in clocks: at
50 MHz, 50,000 clocks are one millisecond, and one VGA picture is 840,000. The
first complete picture can take two of those, because it starts with a vsync.
The screen shows 640 x 480 only, for now.

### Let a program play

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
| `run` | `clocks`, `ms`, `pictures`, or two of them | Runs until that many clocks or new pictures |
| | `until`: `signal`, `is` | Also stops when the signal has that value, or changes if `is` is left out. Needs `clocks` as a limit |
| `press`, `release` | `name` | Holds or releases a button; switches a switch on or off |
| `set` | `name`, `value` | Gives an input a value, also without a board |
| `look` | | Lights, digits and pressed buttons |
| `picture` | `file` | The last complete picture; without `file`, as base64 in `png` |
| `waves` | `signals`, `before`, `after` | Their values around this clock: a list of `[clock, value]` for every change |
| `memories` | | Inferred arrays, in index order: name, width, size, offset, and whether writable |
| `memory` | `index`, `address`, `count` | Reads hex words at the current clock. Zero-based array index (default 0); absolute numeric word address (default array offset); 1–128 words (default 64) |
| `back` | `clocks` | Some clocks back, while the last states are still in memory |
| `signals` | `match`, `regex` | Names of signals inside the design that contain this text. With `"regex":true` it is a [regular expression](#find-signals-with-regular-expressions) |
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
commands always give the same answers. `Save recording` in the window writes such a file, so a
program can go on exactly where you stopped:

```sh
tishtrya serve game.json --board boards/de0-cv.zon --mode compiled < play.jsonl
```

### Make a board file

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

#### Options for pin files

Parts are recognised by their names, such as `KEY`, `btnC`, `SW`, `LEDR`, `HEX0`
and `VGA_R`. **Check the active levels**, because a pin file does not always
contain them. If something is wrong, delete the file and run it again with these options. They
work for `tishtrya board add` too:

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

This works with a GPU of any maker. You only need its normal graphics driver, with Vulkan
1.2, and the Zig compiler. `tishtrya gpus` shows what is there. The first run of a design
builds it, which can take half a minute for a large game. The result is always the same as
without a GPU.

| Butterfly-Escape on | Clocks per second |
| --- | --- |
| RTX 4060 Laptop, as usual (Vulkan) | 74 million |
| RTX 4060 Laptop, with `--gpu cuda` | 60 million |
| All cores of a Core i9-13900H (`--mode compiled`) | 17 million |
| The Intel GPU inside that processor | 5 million |
| One core of it | 2 million |

So a graphics card is worth it. A GPU inside the processor usually is not, if the
processor has many cores: without `--mode`, a project then runs on the processor.

**Tested** on NVIDIA and Intel. For AMD, the driver accepts and builds the programs, from
Polaris (RX 400) to the newest, but we have no AMD hardware to run them on. If you do,
please tell us how it goes.

| Option | Meaning |
| --- | --- |
| `--gpu NAME` | Which GPU, if there are several: `nvidia`, `amd`, `intel`, or a part of the name. `cuda` is NVIDIA through CUDA, and needs `nvcc` on PATH or in `NVCC` |
| `--threads N` | The most pieces in a batch, as many as your GPU runs well if you leave it out, at most 16384. Fewer if it has too little memory |
| `--piece N` | Clocks in one piece, 400 if you leave it out |

The GPU pays for long runs of a large design that can be predicted. For a short run, or a
small design, `--mode compiled` is faster.

For an open project, choose the GPU in the settings, or with `tishtrya settings --gpu intel`.
In scripts, `TISHTRYA_GPU=intel` does the same.

`serve` and the window take the same options. The GPU then runs ahead while nobody touches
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
| `no project is open` or `no board is open` | Start the window or `tishtrya host`, then `tishtrya open` |
| `This GHDL is too old`, `ghdl is not on PATH` | Choose the folder of the right one in the settings, or with `tishtrya settings --ghdl FOLDER`. `tishtrya tools` shows which GHDL, Yosys and Zig are used. Without a choice it is the first one on `PATH`, and a program that the desktop starts may have another `PATH` than your terminal |
| `the design uses no clock of this board` | Add the pin file of your project |
| `the design has no input called ...` | A name in the pins file is wrong; the message lists the right ones |
| `the board has no pin called ...` | Look at the names in the board file |
| `the pin file is for chip ...` | The project was made for another board |
| `they must be neighbouring bits` | The colours or segments are spread over your ports, which is not possible yet |
| `no complete picture yet` | Run more clocks; the message says how many |
| `the design uses no screen of this board` | Connect the VGA pins, for example with your `.qsf` file |
| `two parts of the board drive the same input` | One port is connected twice |
| `no signal called ...` | Synthesis removes signals that nothing uses. Search with `signals` |
| `cannot reach GitHub` | `tishtrya update` needs the internet. Behind a proxy, set `https_proxy` |
| `the design never settles` | A register triggers itself through its own clock or reset |
