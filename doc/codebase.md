# Codebase

What every code file does and how the files work together. Keep this up to
date: when a code file is added, removed or changes its job, change this too.

So far there is the benchmark (Phase 0), the netlist loader with its report
(Phase 1), the CPU engine (Phase 2), the board with its interface for programs
(Phase 3), many pieces of time at once on the CPU and the GPU (Phase 4), and the app:
projects, boards, a window and a command line for the same open board (Phase 6).

```
Tishtrya/
├── README.md             what Tishtrya is, setup, agents, roadmap
├── CLAUDE.md             rules for working in this repository
├── TODO.md               small ideas and open problems
├── assets/               logos, the picture in the README, the two figures and the fonts of the window
├── build.zig             builds and tests src/
├── build.zig.zon         the Zig packages we use (none yet) and the Zig version
├── src/                  the tishtrya program, and all of the window that is not drawing
│   ├── main.zig          command line and report
│   ├── netlist.zig       loads and checks a netlist
│   ├── loads.zig         registers that feed themselves without a clock
│   ├── unread.zig        finds signals that are assigned but never read
│   ├── fleeting.zig      proves which registers need not be predicted
│   ├── analysis.zig      splits a design for CPU and GPU
│   ├── engine.zig        runs a design on the CPU
│   ├── compile.zig       turns a design into machine code
│   ├── cuts.zig          decides where that code is cut into groups
│   ├── gates.zig         lets logic sleep while a simple condition is false
│   ├── predict.zig       predicts the state many clocks ahead
│   ├── learned.zig       keeps for the next start which registers to predict
│   ├── formulas.zig      jumps over clocks, so that predicting is quick
│   ├── pieces.zig        runs many pieces of time at once
│   ├── gpu.zig           runs many pieces of time at once on the GPU
│   ├── layout.zig        where a piece keeps its values in GPU memory
│   ├── vulkan.zig        uses any GPU, through its Vulkan driver
│   ├── shader.zig        turns a design into SPIR-V, the language of those drivers
│   ├── shader_cells.zig  what every kind of cell calculates, in SPIR-V
│   ├── spirv.zig         writes SPIR-V
│   ├── cuda_driver.zig   uses an NVIDIA GPU through CUDA
│   ├── cuda.zig          turns a design into CUDA code
│   ├── ahead.zig         lets the GPU run ahead of run, serve and the window
│   ├── gpu/
│   │   ├── operations.cu what every kind of cell calculates, for CUDA
│   │   └── pieces.cu     the program of every GPU thread, for CUDA
│   ├── operations.zig    what every kind of cell calculates, for that code
│   ├── board.zig         connects a board to a design
│   ├── digits.zig        reads seven-segment digits, also those that share their wires
│   ├── pinfile.zig       reads .qsf, .xdc, .ucf, .lpf and .pcf files
│   ├── import.zig        the import command: pin file to board file
│   ├── screen.zig        virtual VGA monitor: signals to pictures
│   ├── png.zig           writes PNG files
│   ├── run.zig           the run command: inputs, trace, pictures, speed
│   ├── serve.zig         the serve command: a program or agent plays
│   ├── doubt.zig         finds the values of those registers when somebody asks
│   ├── player.zig        runs a design on its own thread, at a steady speed
│   ├── memory.zig        pages of stored words for the memory debugger
│   ├── history.zig       looks back: waves, and one clock back
│   ├── regex.zig         regular expressions, to find signals
│   ├── host.zig          the open project, for the window, the command line and agents
│   ├── client.zig        the command line's connection to it
│   ├── words.zig         typed commands to JSON, and answers to text
│   ├── mcp.zig           the same commands for AI agents, as an MCP server
│   ├── skills.zig        copies skills/ to where agents look for them
│   ├── project.zig       projects, added boards, settings
│   ├── vhdl.zig          which VHDL files and which entity belong together
│   ├── tools.zig         where GHDL, Yosys and Zig are
│   ├── update.zig        looks for a newer version and installs it
│   ├── system.zig        what differs between operating systems
│   ├── template.zig      the first design of a new project
│   ├── advice.zig        what could be better in a design
│   └── library.zig       the parts of src/ that the window uses
├── app/                  the window; a package of its own
│   ├── build.zig         builds and tests it
│   ├── build.zig.zon     its packages: SDL3 and DVUI
│   ├── src/
│   │   ├── window.zig    the frame: menus, title, row of pages, keyboard
│   │   ├── start.zig     the page without an open project
│   │   ├── parts.zig     the page of the board
│   │   ├── dock.zig      waves, memory, advice and terminal
│   │   ├── memory.zig    hex grid, bank selection and word-address navigation
│   │   ├── signals.zig   the parts and signals beside the waves
│   │   ├── dialogs.zig   new project, boards, settings, shortcuts
│   │   ├── newer.zig     looks for a newer version, beside the window
│   │   ├── look.zig      colours, fonts, shapes
│   │   ├── files.zig     file window, dropped files, clipboard, editor
│   │   ├── trouble.zig   the message when the window cannot go on
│   │   └── check.zig     test program that clicks and takes pictures
│   └── tests/
│       ├── run.sh        all tests of the window
│       └── *.txt         what check.zig clicks and types
├── skills/               guides for AI agents: the board, finding mistakes, writing VHDL
├── boards/               board files, one per board, for every design
├── tests/
│   ├── run.sh            all tests
│   ├── download.sh       tries a finished program, on the system it is made for
│   ├── update.sh         lets an old program replace itself, with the files of a release
│   ├── netlist_tb.v      drives a netlist in Icarus Verilog
│   ├── cells.sh          writes a design with every kind of cell
│   ├── cells_tb.sh       writes its test bench
│   ├── compare.awk       compares two traces
│   ├── play.jsonl        a recording for the serve command
│   ├── formulas.vhd      a design with a register for every kind of formula
│   ├── chaos.vhd         a design with a register that has no formula
│   ├── digits.vhd, .ucf  four digits that share their wires, and their pin file
│   ├── older.vhd, .ucf   older VHDL that FPGA tools accept, and its pin file
│   ├── loop.vhd          logic that never settles, which must be refused
│   ├── spin.vhd          a register that feeds itself without a clock
│   ├── wide.vhd          a counter, a flag and a wide register that depend on each other
│   ├── fleeting.vhd      a register whose old value never matters, and three that matter
│   ├── buttons.jsonl     another one: buttons and jumps while many pieces run
│   ├── memory-debug/    documented fixture for the Memory tab test
│   │   └── rtl/memory_debug.vhd   two initialized RAMs with a shared write button
│   └── expected/         the report expected for each design
├── doc/
│   ├── usage.md          how to use Tishtrya
│   ├── codebase.md       this file
│   ├── roadmap.md        phases and key decisions
│   ├── licenses.md       licences of everything that Tishtrya uses
│   ├── hybrid-mapping.md ideas for dividing work between CPU and GPU
│   └── previous-work/    related papers and projects
├── release/              what goes into the files that people download
│   ├── package.zig       makes all of them
│   ├── tools.zig         builds GHDL and Yosys for Windows, for the installer
│   ├── windows.cmake     how CMake builds Yosys for Windows on Linux
│   ├── setup.nsi         the installer for Windows, with these tools and without
│   ├── path.zig          puts Tishtrya on PATH in Windows, and takes it away again
│   ├── licenses.txt      notices of the parts of others inside them
│   ├── tishtrya.desktop  the window in the menus of Linux
│   └── Info.plist        the same for a Mac
├── .claude-plugin/       the MCP server and skills/ as a plugin for Claude Code
├── .github/              what GitHub runs: tests for every push, files for a release
├── LICENSE, NOTICE       Apache License 2.0
├── TRADEMARK.md          what others may do with the name and the logo
├── CITATION.cff          how to cite Tishtrya
└── bench/                Phase 0: the speed to beat
    ├── README.md         results
    ├── run.sh            GHDL against Verilator
    ├── run_gpu.sh        CPU against GPU
    ├── tb.vhd            drives a design in GHDL
    ├── sim.zig           drives a design in Verilator
    ├── verilator_glue.cpp
    ├── designs/          seven small VHDL designs
    ├── gpu/              CPU and GPU models of two of them
    └── build/            generated, not in git
```

## The `tishtrya` program

```
   FILE.vhd ...
       │
       │   src/synthesis.zig   (ghdl --synth, then yosys)
       ▼
  NETLIST.json      adders, multipliers, registers and memories, kept whole
       │
       │   src/netlist.zig     load, check, name the nets
       ▼
    Netlist         ports, cells, nets, start values
       │
       │   src/analysis.zig    order the steps, find the loops, count
       ▼
    Analysis        feedback part and feed-forward part
       │
       ├── src/main.zig ──────────────────► report
       │
       │   src/engine.zig      turn cells into steps, then run them
       ▼
    Engine ◄── src/compile.zig      optional: the steps as machine code
       │
       │ ◄──── src/board.zig        optional: a board and its pins
       │
       ├── src/run.zig ───────────────────► trace of the outputs, pictures, speed
       │
       └── src/serve.zig ◄────────────────► JSON commands and answers
```

| File | Language | What it does |
| --- | --- | --- |
| `src/synthesis.zig` | Zig | `tishtrya netlist`, and the same step for projects. Without a shell, so it works on every system. Runs GHDL and Yosys. Tries VHDL-2008, then VHDL-93, and explains latches, loops and registers that feed themselves. Keeps every DSP multiply and memory as one cell |
| `src/netlist.zig` | Zig | Loads the netlist, with the names of all signals. Refuses unknown cells, wrong widths, and nets with no driver or two |
| `src/data.zig` | Zig | Finds the files that a design reads while it is built, as the program of a processor: next to the VHDL or up to 3 folders above. Used by `synthesis.zig`, which gives them to GHDL, and by `project.zig`, which notices when they change |
| `src/unread.zig` | Zig | `tishtrya unread`, also used by `synthesis.zig`: finds signals that are assigned but never read. Reads the VHDL text, because GHDL drops them without a word |
| `src/fleeting.zig` | Zig | `tishtrya prove`, also used by `synthesis.zig`: lets Yosys prove which registers have an old value that never matters, and writes their names into the netlist. See [below](#registers-that-nobody-needs-to-predict) |
| `src/loads.zig` | Zig | Called by `netlist.zig`. A register that feeds itself without a clock becomes two ordinary ones, which make one step per clock of the board. A latch becomes a register whose clock never moves. Registers that load anything else stay: the engine, `compile.zig` and `cuda.zig` treat the load as a reset with a changing value |
| `src/analysis.zig` | Zig | Puts the steps in order, divides them in two parts and measures each part |
| `src/engine.zig` | Zig | Runs the design clock edge by clock edge; saves and restores its state |
| `src/compile.zig` | Zig | Writes the design as Zig code, builds it with the Zig compiler and hands it to the engine |
| `src/cuts.zig` | Zig | Records at which moments each step runs, and finds the cheapest places to cut the steps into groups. Used by `compile.zig` |
| `src/gates.zig` | Zig | Finds simple conditions that many registers share. While one is false, nothing behind it is calculated. Used by `compile.zig`, `shader.zig` and `cuda.zig` |
| `src/predict.zig` | Zig | Predicts the state of a design many clocks ahead, checks it, and learns which registers to predict. |
| `src/learned.zig` | Zig | Writes the runners of `predict.zig` to a file in the cache folder, and reads them at the next start. Used by `pieces.zig` and `gpu.zig` |
| `src/formulas.zig` | Zig | Finds a formula for each register that `predict.zig` runs: counters, periods, random generators. Then a prediction jumps instead of running every clock |
| `src/pieces.zig` | Zig | Runs many pieces of time at once on all processor cores, from predicted starts, and keeps only what is right. Used by `run`, `serve` and the window |
| `src/gpu.zig` | Zig | Runs batches of pieces from predicted starts on a GPU, the same way for Vulkan and CUDA. Used by `ahead.zig` |
| `src/layout.zig` | Zig | Gives every value its place in GPU memory. Used by `shader.zig` and `cuda.zig` |
| `src/vulkan.zig` | Zig | Finds the GPUs, chooses one, and gives it memory and work through Vulkan. Also for `tishtrya gpus` and the settings |
| `src/shader.zig` | Zig | Writes the design and the three kernels as SPIR-V, with the steps, order and groups of `compile.zig` |
| `src/shader_cells.zig` | Zig | The same operations as `operations.zig`, in SPIR-V. Numbers are lists of 32-bit words |
| `src/spirv.zig` | Zig | Puts a SPIR-V module together: types, constants, memory, conditions and loops |
| `src/cuda_driver.zig` | Zig | Loads the CUDA driver and builds the code of `cuda.zig` with nvcc |
| `src/cuda.zig` | Zig | Writes the design as CUDA code, with the steps, order and groups of `compile.zig` |
| `src/ahead.zig` | Zig | A thread that keeps the GPU busy, batch after batch. `run`, `serve` and the window take the results in order. After a pressed button it starts again |
| `src/gpu/operations.cu` | CUDA | The same operations as `operations.zig`, and reading and writing values |
| `src/gpu/pieces.cu` | CUDA | The kernels: run a piece and record it, compare each start with the end before it, fetch the states of some pieces |
| `src/operations.zig` | Zig | The cell operations that the written code calls; copied next to it |
| `src/board.zig` | Zig | Reads a board file and an optional pins file, finds the ports of the design and explains mistakes |
| `src/digits.zig` | Zig | What a person reads on the digits. If they share their wires, a copy of the design runs ahead until every digit had its turn. Used by `serve.zig` and `player.zig` |
| `src/pinfile.zig` | Zig | Reads which port is at which pin of the chip, from the files of Quartus, Vivado, ISE, Lattice and iCE40 tools, what a comment behind it says, and pull-up resistors |
| `src/import.zig` | Zig | `tishtrya import`: makes a board file, by recognising parts from their names. Says where each guess comes from, and corrects a board that has something the wrong way round |
| `src/screen.zig` | Zig | Virtual VGA monitor: finds the syncs, reads every pixel in its middle, adjusts the position |
| `src/png.zig` | Zig | Writes a picture as PNG |
| `src/run.zig` | Zig | `tishtrya run`: sets inputs, writes the outputs to a trace, measures speed |
| `src/serve.zig` | Zig | `tishtrya serve`: carries out commands from a program, one JSON line each. Uses `run.zig` for the clock |
| `src/doubt.zig` | Zig | Used by `serve.zig`: finds the right value of such a register when somebody reads it, or says that it is not known |
| `src/player.zig` | Zig | Runs a design for the window and `tishtrya host`: own thread, a queue of pictures, one constant speed, a fixed delay for every press, pause, recording, and memory snapshots. Uses `serve.zig` |
| `src/memory.zig` | Zig | Lists inferred arrays and formats a bounded page of the engine’s stored words as hex, shared by the window player and JSON `serve` |
| `src/history.zig` | Zig | Keeps some complete states and every change of an input. Shows waves by running that part again in a copy. Used by `serve.zig` and `player.zig` |
| `src/regex.zig` | Zig | Regular expressions, because Zig has none. Follows all ways to read a name at once, so no expression takes forever. Used by `serve.zig` and the window |
| `src/host.zig` | Zig | Opens and builds projects, runs the player, and answers commands from the window and from a socket. See [below](#one-board-for-everybody) |
| `src/client.zig` | Zig | Sends commands to that socket, and runs a host without a window (`tishtrya host`) |
| `src/words.zig` | Zig | The language of the command line: `press KEY1 --for 200ms` to JSON, and answers to sentences. Also for the terminal in the window |
| `src/mcp.zig` | Zig | `tishtrya mcp`: tools for AI agents. Each one becomes commands of the command line. See [below](#how-mcpzig-serves-agents) |
| `src/skills.zig` | Zig | `tishtrya skills`: carries the files of `skills/` inside the program and copies them to `~/.claude/skills` and `~/.agents/skills` |
| `src/project.zig` | Zig | Projects, what a folder contains, which files changed since the last build, boards that the user added, settings, and the list of the last projects |
| `src/vhdl.zig` | Zig | Reads the names in VHDL files: which entity is the whole design, which files it needs, whether it asks for 0 or 1 at a port, the ports of an entity, and edges that never happen |
| `src/tools.zig` | Zig | Finds GHDL, Yosys and Zig: where the person chose them in the settings, in `tools/` next to the program (our installer), or on `PATH` |
| `src/update.zig` | Zig | `tishtrya update`, for the window and agents too: asks GitHub, checks and tries what it downloads, and replaces what is old. See [below](#how-updatezig-replaces-a-program-that-runs) |
| `src/system.zig` | Zig | Loading a library, renaming a program that runs, the number of the process and the person's folder, on Linux, macOS and Windows |
| `src/template.zig` | Zig | Writes the first VHDL of a new project, for any board, and a board without a pin file |
| `src/advice.zig` | Zig | Turns what GHDL and Yosys said, and the netlist, into advice |
| `src/library.zig` | Zig | Names the files above that `app/` may use |
| `src/main.zig` | Zig | Chooses between the commands for files and those for the open board; prints the report |
| `boards/*.zon` | Zig data | One board each: its clocks, reset, buttons, lights and screen |
| `bench/designs/*.pins.zon` | Zig data | Connects a design with other names to a board |
| `build.zig` | Zig | Build instructions |
| `build.zig.zon` | Zig data | Project name, Zig version, and the exact version and checksum of every package |

### The two parts

```
              ┌────────────────────┐
              ▼                    │
 inputs ──► logic ──► registers ───┘          feedback
                          │                   clock 10 needs clock 9
                          ▼
                        logic ──► registers ──► outputs    feed-forward
                                              nothing waits for it
```

`analysis.zig` finds them by removing every step that no other step uses, again
and again. What is left is on a loop, or needed by one.

### How the engine runs one change

```
 an input changes
       │
       ▼
 ┌► 1. calculate the logic, in order
 │     │
 │     ▼
 │  2. which clocks moved?  ── none ──► done
 │     │
 │     ▼
 │  3. their registers and memories READ their inputs
 │     │
 │     ▼
 └─ 4. then all of them WRITE their new values
```

Reading everything before writing anything is what makes `n2 <= n1; n3 <= n2`
right. A clock made by a register moves in the next round.

All values are in one array, so saving the whole design is one copy:

```
 values:  │ inputs │ cell outputs, registers │ memories │ last clock levels │
```

| Mode | What step 1 calculates |
| --- | --- |
| `everything` | All logic. Simple, so it is the reference |
| `changed` | Only steps with a changed input. A changed result wakes the steps that use it |
| `compiled` | The same, in groups of up to 100 steps, as machine code, and without results that nobody takes. Needs the Zig compiler |

### How `board.zig` connects a board

```
 boards/NAME.zon     KEY[0] is a button, active low, at pin U7
        │
        │   by name           KEY[0] of the design
        │   or a .qsf ...     "fire" is at pin U7        (pinfile.zig)
        │   or our own .zon   KEY[0] is "fire"
        ▼
 ports of the design
```

`import.zig` makes the board file from a `.qsf` or similar file.

The board file knows nothing about a design, so every project can use it. Parts
that a design does not use are left out. The formats are described in
[usage.md](usage.md#connect-it-to-a-board).

### How `screen.zig` makes a picture

```
 once per clock:  hsync, vsync, colours
        │
        │  hsync begins: new line. Clocks since the last one / 800 = one pixel
        │  vsync begins: new frame
        ▼
 raster, 800 x 525   every pixel read in its middle, also the invisible ones
        │
        │  frame complete: where is something visible?
        │  outside the standard window: move the window there
        ▼
 picture, 640 x 480 ──► png.zig
```

It sees only the pins, so it works for every design and does not need to know
how the design makes its pixel clock.

### How `digits.zig` reads digits that share their wires

```
 select     │ digit 0 │ digit 1 │ digit 2 │ digit 3 │ digit 0 │
 segments   │   "8"   │   "0"   │   "1"   │   "2"   │   "8"   │
                ▲                                 │
                the state we have     a copy runs ┘ until the same digit comes again
```

- **It runs ahead, not back**, so the answer depends only on the state, and is the same in
  every mode. The design itself does not move.
- **A segment counts** if it was on for at least one eighth of its digit's turns. Wrong
  segments for one clock, when the digit changes, are not seen on a real board either.
- **It stops** after one round, or after 1/50 of a second of the board's time.
- **The window does not wait for it.** A thread looks at the digits, and until it is done
  the last ones are shown. After a pause or a jump the player waits, so that they are right.

### How `serve.zig` works

```
 program or agent                          serve.zig
        │  {"do":"press","name":"KEY2"}        │
        ├─────────────────────────────────────►│  level of the input
        │  {"do":"run","clocks":50000}         │
        ├─────────────────────────────────────►│  50,000 clocks, in pieces
        │  {"ok":true, ... "clock":50000}      │
        ◄──────────────────────────────────────┤
```

`save` copies the values, the inputs, the clock number and the monitor. That is
everything the design can depend on, so `load` really goes back.

Reading a signal inside a compiled design needs care. Its code does not store every
value, and leaves results old that nobody takes. A *probe* (`engine.zig`) knows the
steps between the nearest registers and the signal:

```
 registers ──► step ──► step ──► signal
               └──────────┴── calculate these again, read, put the old values back
```

The old values must come back, because compiled code compares with them to see what
changed.

### One board for everybody

The window, the command line and agents all use the same open board. What one of them
does, the others see at once.

```
 window ─────────────────┐
 tishtrya press KEY1 ────┤ commands      Host                    Player, own thread
 program or agent ───────┴────────────►  opens, builds   ──────► carries out the actions
                          JSON lines     boards, settings        runs the design
                    ◄─────────────────── answers         ◄────── picture, lights, waves
```

- With a window, the host is a part of the window's program. Without one, `tishtrya host`
  runs it.
- Others reach it through a socket: a file in `$XDG_RUNTIME_DIR` that only this user can
  open. A second window is refused while it is there.
- The host has a thread for slow work, such as building a design. Meanwhile the old
  design goes on. If the new one has a mistake, the old one stays.
- Each connection has a thread of its own, so a command that waits (`run`, `until`) holds
  up nobody else.

**A project** is a small file `tishtrya.zon`. For VHDL that was only opened, it is kept in
Tishtrya's own folder, and nothing is written next to the VHDL:

```
 files or a folder ──► vhdl.zig: which entity is on top, which files it needs
                         │
 a pin file nearby? ─────┼──► import.zig: a board with exactly these pins
                         ├──► or a board that you chose
                         └──► or a board made for the ports of the design
```

- **One file is enough.** If a name is in no file beside it, the folders below are read, and
  then the one above, but never the whole home folder.
- **`survey()` looks without opening.** The window asks with it which entity is the design,
  and `tishtrya entities` prints it.
- **`compare()` finds what changed.** `.tishtrya/seen.zon` in the project has a number for
  the text of every VHDL file at the last build. Opening and reloading compare with it, and
  find the files of the design again, because it may use others by now. While a design runs,
  `host.zig` does the same when a file is saved.

| Folder | What is in it |
| --- | --- |
| `~/Tishtrya` | New projects, one folder each |
| `~/.local/share/tishtrya` | Added boards, settings, the last projects, projects of opened files |
| `~/.cache/tishtrya` | Machine code and learned registers. Can be deleted at any time |

`TISHTRYA_PROJECTS`, `TISHTRYA_HOME` and `TISHTRYA_SOCKET` move the first two and the
socket. The tests use them.

### How `mcp.zig` serves agents

```
 agent ──► tool `press` {"name":"KEY1"} ──► mcp.zig ──► press KEY1 --for 100ms ──► words.zig
                                               ▲                                      │
       ◄── text and pictures ──────────────────┴──────────── answer ◄── Host ◄── JSON ┘
```

It has no knowledge of its own: 12 tools. All but `update` become words of the command line. So an
agent can do what a person can, and the person sees it in the window and in its log.

| Question | Answer |
| --- | --- |
| Which version of the protocol? | 2026-07-28, where every message says its version, and the four before it, which begin with `initialize` |
| No board is open? | `open` and `new_project` start a window, or a host without one if there is no display |
| Same steps, same result? | Yes. Designs that an agent opens or builds stand still at clock 0 until it runs them |
| A run takes very long? | After 25 s a second connection sends `pause`, and the answer says how far it got. The same when the agent takes a call back |
| May it press buttons? | Yes, until the person clicks "only let it look" in the window |

### How `update.zig` replaces a program that runs

```
 GitHub ──newest release──► look() ──► what is older here? ──► person says yes ──► install()
                                                                                      │
    download ──► right SHA-256? ──► does it start, and is it that version? ──► take the place
        └───────────────── any mistake: the old one was not touched ──────────────────┘
```

| It came as | It is replaced by |
| --- | --- |
| A file from `.tar.gz` or `.zip`, or an AppImage | The new file, renamed to the old name. Windows does not replace a program that runs, so that one first gets the name `*.old-NUMBER`, and is deleted at the next start |
| `Tishtrya.app` | The new folder |
| A Debian package | `apt-get install`, with `sudo` in a terminal and `pkexec` elsewhere |
| Built from source (it is in `zig-out`) | Nothing |

New files wait in a folder next to the old ones, so that the last step is only a rename.
`daily()` is the look of the window by itself. `newest.zon` has the time and the answer; the
time is written before GitHub is asked, so a computer without internet tries once a day too.
`TISHTRYA_UPDATES` names another place that answers like GitHub, also a file. The tests use it.

### How `history.zig` looks back

```
 moments:    ●─────────●─────────●─────────●────┤ now
 inputs:          ↓         ↓↑
 waves:                  ├──runs again──▶ ▁▂▁▂ ┊ ▂▁
```

Recording every signal in every clock would be far too slow. So only the complete state is
kept now and then, and every change of an input. Waves, and going one clock back, come from
running that part again in a copy. The design itself never notices.

One look can run a million clocks again, so nobody should have to wait for it twice:

- The state where the last waves began is kept too. The next look near them starts there.
- A signal is kept as a list of its changes. That is small, also for 250,000 clocks.
- The window gets 20,000 clocks, much more than it shows. Closer, Wider and the wheel of the
  mouse (`Place` in `app/src/dock.zig`) then only draw another part of them, and go from pixel
  to pixel where many changes are in one. Only outside of these clocks the window asks for more.

### How the Memory tab works

```
VHDL array → GHDL/Yosys $mem_v2 → Engine.memories + Engine.values
                                                │
                                    src/memory.zig (address range → hex)
                                        ┌───────┴─────────┐
                                   player.View        serve JSON
                                        │
                               app/src/memory.zig
```

The player samples only the selected range while the tab is visible. The snapshot
uses the simulator's actual clock, which can run ahead of the displayed board. The
app copies the page under the player lock and draws it after releasing that lock.
The hex grid does not touch the design's read ports. Pausing, stepping, and restoring
or rewinding state show the stored words at the new clock.

### How the window works

`app/` is a package of its own, so that the `tishtrya` program can be built without
SDL3 and DVUI. It only draws and sends commands. Everything it knows comes from `src/`.

```
 app/src                    src/host.zig               src/player.zig
 ───────                    ────────────               ──────────────
 mouse, keyboard ─command─► opens, builds, ─action──► 1. carry out the actions
                            settings                  2. run for 4 ms, or until
                                                         there is a new picture
 screen, lights  ◄─view──────────────────────────────  3. copy what there is to see
```

Both sides hold the lock only to copy, so the window never waits for the design, and
the design never waits for the drawing.

- **Speed**: a design that is faster than the board waits. One that is slower just
  goes on; it does not try to catch up.
- **Short clicks**: a click can be over before a slow design has done one step. So
  every press and release lasts at least one millisecond of the board's time.
- **Recording**: each action is also written down as a command for `serve`, after the
  number of clocks that ran before it. That is all that can influence a design.

| File in `app/` | Language | What it does |
| --- | --- | --- |
| `src/window.zig` | Zig | The frame around the pages: menus, title, row of pages, status line, trouble, and the keyboard. One table names every menu item with its key |
| `src/start.zig` | Zig | Without an open project: three doors, of which the one under the mouse or the keyboard grows, and the last projects |
| `src/parts.zig` | Zig | The page of the board: screen, digits, lights, switches, buttons, and what the chosen one is connected to |
| `src/dock.zig` | Zig | Below the board: waves with their colours, Memory, advice, terminal |
| `src/memory.zig` | Zig | The Memory tab: bank picker, address jumps, paged hex grid and single-clock controls for the snapshot |
| `src/signals.zig` | Zig | Beside the waves: makes a tree of parts from the names of the signals (`u_cpu.u_alu.sum`), and searches in it. The chosen signals and their colours are kept by `player.zig`, so that the command line changes the same ones |
| `src/newer.zig` | Zig | Looks for a newer version and installs it in its own thread, with `src/update.zig` of Tishtrya, so that the window goes on. Also the look once a day |
| `src/dialogs.zig` | Zig | New project, the page before a design opens (its top entity, and its board as a table), list of boards, a board from a pin file or from scratch, settings, shortcuts, a newer version, about |
| `src/look.zig` | Zig | Colours of both themes, fonts, line drawings. Gold is what is chosen, turquoise is a live signal |
| `src/trouble.zig` | Zig | Says why the window cannot go on, in a message box, and keeps `window.log` on Windows, where no terminal shows it |
| `src/files.zig` | Zig | File window, dropped files, clipboard, the editor of the user, pictures of the window, the entry with the icon on Linux |
| `src/check.zig` | Zig | Sends real SDL clicks and keys to that window without showing it, and saves pictures of it. Can also run the command line beside it, and check the longest gap between two pictures and how constant the speed is |
| `tests/run.sh` | Bash | Runs all tests below, each with its own folders and socket |
| `build.zig`, `build.zig.zon` | Zig | Build instructions, and the exact versions of the packages |

| Test in `app/tests/` | What it checks |
| --- | --- |
| `play.txt` | Plays `vga` and gives the recording to `serve`: same picture? With and without a GPU |
| `projects.txt` | New project, a mistake in the VHDL and its repair; the command line changes what the window shows |
| `boards.txt` | Boards from pin files and from scratch, older VHDL, digits that share their wires |
| `folders.txt` | A folder with parts in other folders: choosing the entity, one file alone, and the message about changed files. Its VHDL is in `tests/folder/` |
| `tools.txt` | Menus, waves from close to wide, advice, terminal and themes, in a large and in a small window |
| in `run.sh` | The real speed on a slower board, no board, and a broken file |
| `waves.txt` | Walks through the waves while the engine makes new ones |
| `memory.txt` | Pages and jumps to an address, then checks the memory snapshot before a write, after it, and after stepping or rewinding |
| `signals.txt` | The parts and their signals, the search, colours, the same from the command line, and that all of it stays after building again. Uses `tests/folder/` |
| `update.txt` | The note about a newer version, looking for one, an installation that fails, and the setting |
| `quit.txt` | `tishtrya quit` ends the window |

To look for mistakes with memory, give `app/tests/run.sh` other flags. Do it after a change
of anything that two threads use:

```sh
CHECK_FLAGS="-Doptimize=ReleaseSafe" app/tests/run.sh                    # writes over memory that was given back
CHECK_FLAGS="-Doptimize=ReleaseSafe -Dcheck-threads" app/tests/run.sh    # finds data races; no GPU, and too slow for the test "slow"
```

### How a release is made

```
 git push ─────► test.yml      engine · window · memory and threads       (Linux)

 git tag v0.1.0
 git push the tag ► release.yml
                     ├─ the same tests
                     ├─ release/package.zig: Linux and Windows, .deb .AppImage .tar.gz .zip
                     ├─ release/tools.zig builds GHDL and Yosys, fetches Zig, and setup.nsi packs them
                     │  with both programs into the installer for Windows; also a light one
                     ├─ two Macs: Tishtrya.app, because SDL needs files of Apple
                     ├─ tests/download.sh with the finished files on Linux, Linux on ARM,
                     │  Windows and both Macs, and tests/update.sh: an old one replaces itself
                     └─ a draft of the release, which a person reads and publishes
```

The files for Linux and Windows can also be made on the own computer, with the same two
programs, and wait in a draft of the release. That saves GitHub more than an hour. It takes
them only if `made-from.txt` has the commit of the tag, and tries them as if they were its own.

The version is in `build.zig.zon` and `.claude-plugin/plugin.json`; the tag must agree with
both. The files are built with
`ReleaseSafe`, so that a mistake ends with a message. `.github/actions/tools/` installs Zig,
GHDL and Yosys there, always the same versions. `.github/actions/packages/` gets
libdecor, a part of SDL, because its server packs it in a way that Zig cannot read.

| Variable for `app/tests/run.sh` | Meaning |
| --- | --- |
| `CHECK_FLAGS` | Other build options, see above |
| `SKIP_SPEED=1` | No test of the real speed, for slow computers such as those of GitHub |

### How `compile.zig` works

This is not a VHDL compiler. GHDL and Yosys still read the VHDL; this step
starts from the netlist that they made.

```
 Engine's steps
     │  put steps that feed the same result next to each other
     ▼
 one long row     s1 s2 s3 s4 s5 s6 s7 s8 s9 ...
     │  cut it into groups; a step only needs earlier ones, so any cut is safe
     ▼
 groups           [ s1 s2 s3 ] [ s4 s5 s6 ] [ s7 s8 s9 ]
     │  one function per group, and functions for registers and memories
     ▼
 design.zig + operations.zig ──► Zig compiler ──► design.so ──► Engine
                                 ~/.cache/tishtrya/<hash>/
```

A group runs only when something it reads has changed. The hash covers the
code and the processor, so an unchanged design is built only once.

**Where to cut** is decided by `cuts.zig`:

```
 run.zig: the first 4,096 clocks,   ──►  at which clocks did each step run?
 one step at a time                                 │
                                                    ▼
 one long row   s1 s2 s3 │ s4 s5 s6 s7 s8 │ s9 ...
                         └── few values cross here, and the steps on both sides
                             run at different moments
```

- What a group costs = how often it runs x (its steps + the values that it loads and
  stores). `cuts.zig` tries all possible groups and keeps the cheapest row of them.
- The steps keep their order, because it follows the chains of logic. Sorting them by
  when they change was slower.
- `--group N` is the most steps that a group can have.
- The small copies of `predict.zig` are recorded too, for 4096 clocks from the start.

Wide numbers made of many bits are put together word by word (`op.join`). At their
full width, the Zig compiler needed 28 seconds and sometimes more than 11 GB for
Butterfly-Escape. Now it needs 5 seconds and less than 1.2 GB.

Some groups can wait even longer. A register that is not enabled ignores its
input, so steps that only feed such inputs are *lazy*:

```
 always calculated    outputs, clocks, enables, resets, and what they need
 lazy                 steps that only feed register inputs, or the address
                      and data of a memory write

 something changes ──► mark the lazy group, do not run it
 clock edge        ──► will the register take its input?
                         no   leave the mark
                         yes  run the marked groups it needs, then read
```

**Gates** (`gates.zig`) let even the conditions of registers sleep:

```
 if state = MAKE_MAZE and wall(x + random) = '0' then maze(...) <= '1'
    └── simple, often false     └── busy: changes in every clock

 clock edge ──► is the gate open (state = MAKE_MAZE)?
                  no   none of these registers changes: skip their conditions and logic
                  yes  calculate the conditions, then the inputs of the registers
```

- A condition "a and b and c" is taken apart. Parts with at most 8 steps behind them,
  shared by at least 8 registers, can be a gate.
- The recording of the first 4096 clocks says how often each part held. Each register
  follows the part that held least often. A part that held two thirds of the time or more
  is no gate, because asking it would only cost time.
- So a design that is busy with something for its first 4096 clocks can miss a gate. That
  costs speed, never a wrong result.
- Pac-Man, one core: 2476 → 338 of 7886 steps per clock, 0.34 → 3.8 million clocks per
  second. Butterfly-Escape has nothing to gain here and stays as it was.

Limits: values are 0 or 1, and undefined becomes 0. Latches, registers with
both set and reset, and divisions wider than 64 bits are refused.

### How `predict.zig` works

```
 real state now
     │  copy
     ▼
 small copy      only counters and similar registers change ("runners"),
     │           everything else is frozen
     │  200,000 clocks later, minus 64
     ▼
 whole design    64 clocks to warm up: registers that only feed
     │           outputs fill themselves
     ▼
 predicted state ──► equal to the real one, in every register and memory?
```

- **The small copy** is the same design without the other registers and without
  outputs. `compile.zig` leaves out every step that nobody needs, so little code is
  left.
- **Which registers run?** First those that others wait for and that change more than
  once in 4,096 clocks. Later also every register that was wrong three times. With it
  come the single bits it listens to, often pulses of one clock.
- **Counters that stand still run too** (`addCounters`): registers of 4 bits or more that
  only become themselves plus or minus a constant. Many begin to count at the first press,
  and so nobody has to be wrong first. If a design has more than 64, none is added.
- A wrong choice changes the speed, never the result, because every prediction is
  checked.
- **At the end, `learned.zig` writes the runners down**, up to 256 of them, in
  `~/.cache/tishtrya/learned`. The next start reads them, so it need not learn them again.
  The CPU and the GPU share the list. The file is named after the logic, so a changed
  design begins afresh. Formulas are not kept: they are found again in the first moments.

### Registers that nobody needs to predict

```vhdl
for i in balls'range loop
    if balls(i).present then
        dx := x - balls(i).x;      -- always a new value before it is used
```

`dx` keeps its value between clocks, so it is a register, and it differs in every line of
the picture. A predicted start would nearly always be wrong because of it. But its old
value never changes anything else. We call such a register *fleeting*.

```
 synthesis.zig ──► fleeting.zig                    predict.zig, layout.zig
                registers read only by             do not compare it
                multiplexers, one by one                  │
                    │                                     ▼
                    ▼                              serve.zig: "read dx"
                Yosys: two copies of the                  │
                logic behind it, with              doubt.zig: run the last million clocks
                different old values               again, once from 0 and once from 1
                    │                                ├─ both end the same ──► the value
                    ▼                                └─ they differ ────────► null
                always the same? ──► netlist
```

- **It is proven, not guessed.** Numbers that come from elsewhere may have any value in
  the proof, so it needs only a small part of the design. What cannot be proven in 10
  seconds is predicted like every other register.
- The proof also says that the register gets the same new value in both copies, or keeps
  its old one in both. That is why two runs with the same end are enough for `doubt.zig`.
- In the small copy these registers are 0. Otherwise every start would look new to
  `formulas.zig`, and it would learn everything again.

### How `formulas.zig` works

The small copy would have to run every clock, which is too slow for a GPU. So this file
watches it run, finds formulas, and then jumps.

| Kind | Example | After n clocks |
| --- | --- | --- |
| Periodic | Position on the screen, clock divided by two | Look it up in one recorded period |
| Counter | A timer that waits for 833,333 clocks | `x + n * d` |
| Shuffle | A random generator (LFSR) | Every bit is an xor of bits, so one clock is a matrix. Its powers for 1, 2, 4, 8, ... clocks are kept, so any n needs only a few of them |
| Rare | A ball that moves once per picture | Jump to the clock where it may change, run 16 clocks, jump again |
| Still | Waits for a counter | No change until that counter gets there |

```
 registers that depend on each other ──► one group
 groups, those that need nothing first
     │  watch every clock
     ▼
 back in the same state?  ──yes──► periodic
     │ no, after 65,536 changes or 4 million clocks
     ▼
 few changes, always at the same time of the period?  ──► rare
 always the same difference?                          ──► counter
 one matrix explains the last 160 states?             ──► shuffle
 none of these ──► held: a jump leaves it as it is, and the others can still jump
                   wrong three times on the CPU: the small copy runs every clock
                   (on the GPU: see `ahead.zig`)
```

- **Watching ends.** It costs more than running the small copy. After 8 million clocks
  that no jump has paid back, the small copy just runs. A design such as Pac-Man, where
  everything depends on everything, never gets formulas for all its registers.

- **A counter must stop in time.** `timer >= 833333` does something new at 833,333. The
  logic is searched for all numbers that a counter is compared with. A jump ends just
  before them; then a few clocks run one by one.
- **Synthesis splits counters.** Yosys can put the bits of one counter in several
  registers, in any order. The adder shows the right order.
- **A register that waits for another one can still move by itself**, like a random
  generator that stops when the game is over. So it is first watched alone for 1024
  clocks. If a short period, a counter or a matrix explains all of them, that is its
  formula, until the other register changes. Before every jump this is checked.
- **Registers that depend on each other** need one formula together, and more than 64 bits
  cannot have one. Then each of them is watched alone. In a game this happens as soon as
  the array of balls is predicted: the clock of the game must not get lost in it.
- **When fixed values change**, for example after a button press, only the groups that
  read them are learned again.
- **Random inputs** (`--random`) switch formulas off.
- A formula is never proved. It need not be, because every prediction is checked.

### How `pieces.zig` works

```
 predictor thread          worker threads               caller (run, serve, window)
 ────────────────          ──────────────               ───────────────────────────
 start of piece 1 ───────► run piece 1 ───────────────► take piece 1
 start of piece 2 ───────► run piece 2 ─┐               does piece 1 end exactly where
 start of piece 3 ───────► run piece 3 ─┤               piece 2 began?
 ...                       ...          └─ waits ─────►   yes: take piece 2
                                                          no:  throw all others away,
                                                               start again from here
```

- **A piece** is 20,000 clocks. Its worker first runs the 64 warm-up clocks, then
  keeps the start state, then runs. Outputs go to a text of its own, and the pins of
  the screen to a list. The caller writes the texts in order and shows the pins to the
  monitor, so a trace or picture is the same as without pieces.
- **The first piece** starts from the real state, so there is always some progress.
- **A pressed button** makes all pieces after it wrong, because they ran without it.
  The caller sees the changed input and starts again. Presses with a known clock
  (`--press KEY2@A-B`) are no problem: every piece knows them.
- **When it does not pay**: the first clocks run one after the other, and that speed is
  measured. If pieces are slower, they rest for one second, then two, then four, up to a
  minute. With `--threads N` they never rest, so tests always use them.
- Until the small copy is built, everything runs one after the other.
- `serve` runs one clock after the other for `"until"`, because it must look at the
  signal on every clock.
- The window uses pieces only for a design that is slower than its board.

### How the GPU code works

`gpu.zig` predicts, starts batches and takes the results. Under it are two ways to use a
GPU, with the same functions:

```
                               gpu.zig  (batches)
                                  │
              ┌───────────────────┴───────────────────┐
         vulkan.zig                             cuda_driver.zig
   any GPU, the usual way                   NVIDIA, with --gpu cuda
              ▲                                       ▲
              │ design.spv                            │ design.cubin
   the driver makes machine code                nvcc makes machine code
              ▲                                       ▲
         shader.zig                                cuda.zig
   shader_cells.zig, spirv.zig          gpu/operations.cu, gpu/pieces.cu
              ▲                                       ▲
              └────────── compile.zig, layout.zig ────┘

 one batch:
   CPU   predict the starts of up to 16,384 pieces of 400 clocks (full waves only)
   GPU   one thread per piece: 16 warm-up clocks, keep the start, run, record
   GPU   does every piece begin exactly where the one before ended?
   CPU   take all pieces up to the first wrong one, and go on from there
```

**Why Vulkan.** Every design is a new GPU program, made on the computer of the user. So
whatever turns it into machine code must be there too. A graphics driver with Vulkan
already is, on AMD, Intel and NVIDIA. CUDA, HIP and oneAPI need a toolkit of some GB.
Tishtrya writes SPIR-V itself, so not even a shader compiler is needed. One program works
on all GPUs. The search behind this is in [roadmap.md](roadmap.md#decision-vulkan-for-all-gpus).

**Two things differ from the CUDA code**, because many drivers copy a function to every
place that calls it, which makes huge programs:

- Both halves of a clock and the warm-up go through one loop, so the design is there once.
- A clock edge first collects which lazy groups any register needs, and calculates each
  once: `plan` → `demand` → `take` → `give`.

**What depends on the maker of the GPU** (`Reach` in `shader.zig`): most reach the values as
memory with a number. For Butterfly-Escape on Intel that halved the program, and it ran 2.5
times as fast. NVIDIA is a tenth faster with plain addresses.

**Memory of the computer.** Where the computer can reach the memory of the GPU, as with a
GPU inside the processor, nothing is copied. Otherwise copies go through a queue of their
own while the pieces run. It must be a queue for copies: those for video or optical flow can
copy as well, but on NVIDIA they waited 30 ms behind the pieces.

- **The state of a design** is about 5 KB for each piece of Butterfly-Escape. A value of
  8 bits takes one byte, and values that are used together lie together.
- **32 pieces run side by side** on the GPU. The same value of all 32 is stored together,
  so one memory access gets all of them.
- **Groups** have up to 400 steps, on the CPU 100: the GPU has more registers.
- **What a piece records**: the outputs, only for `--trace`, and what the screen gets, only
  with a screen. A batch is smaller if the recording would take more than 128 MB.
- **Pieces run in waves.** Only so many threads fit on a GPU at once, and a wave that is
  not full takes as long as a full one, so batches are full waves. CUDA tells how many
  registers a thread needs. `vulkan.zig` counts the cores if the driver tells them, or else
  takes a usual number. On an RTX 4060 Laptop a wave is 6,144 pieces, and a batch has two.
- **The driver is loaded at run time**, so Tishtrya builds and runs without a GPU.
- **Indices have 32 bits** in SPIR-V, so the values of all pieces take less than 4 GB, or
  what the driver allows. With more, there are fewer pieces.
- The first 4,096 clocks, and what is left at the end, run on the CPU.
- **The warm-up** starts with 16 clocks. If twice in a row no prediction was right, it
  doubles, up to 64. Later a shorter one gets another chance.
- **A new small copy** is made in the background, with its formulas already learned,
  while the old one is still used.

**The GPU does not wait for the CPU.** While one batch runs, the next one is prepared:

```
 GPU   │ batch 1            │ batch 2                       │ batch 3 ...
 CPU   │ predict batch 2    │ fetch batch 1, predict batch 3 │ fetch batch 2 ...
                            ▲
                            every start of batch 1 right?  yes: batch 2 starts at once
                                                           no:  what was prepared is thrown
                                                                away, predict again
```

- Batch 2 is predicted as if it were more pieces of batch 1. Only its first piece needs
  something from the GPU: the real state where batch 1 ended.
- Kernels and copies have a stream (CUDA) or a queue (Vulkan) each, so data moves while the pieces run. After each
  copy the CPU waits for its stream. Otherwise a kernel could start before its data is there.
- What two batches cannot share exists twice: predicted starts, inputs, random values and
  recorded outputs.

### How `ahead.zig` works

```
 GPU thread                          caller (run, serve, window)
 ──────────                          ───────────────────────────
 batch 1 ─► buffer 1 ──────────────► takes them in order, as fast as it wants
 batch 2 ─► buffer 2                 (the window: at the speed of the board)
 batch 3 ─► buffer 3
 batch 4 ─► buffer 4
 all full: waits
            ◄─────────────────────── an input changed, or a jump: start again from here
 gives up its batch in 1 to 2 ms
 window: one wave per batch, with 64, 128, 256 or 400 clocks per piece
```

- **Up to 128 states of each batch are kept.** The caller can stop at each of them. In
  between, for example at the end of a picture, it runs the last clocks on the CPU.
- **In the window, a batch must be done long before it is shown.** So its length follows
  the measured speed of the GPU and the time that is left, with enough for a second batch
  if a prediction was wrong. It is at least 10 times the warm-up, if the longest allows it.
- **After a press or a wrong prediction the first batch is short**, 64 clocks per piece.
  Its predictions are wrong most often, and this way that is known after about 9 ms
  instead of 25.
- **A stopped batch hears it at once.** The word that says "stop" lies in the memory of the
  GPU itself (`flag()` in `vulkan.zig`), where each piece reads it quickly. Before, stopping
  took up to 38 ms.
- **Nobody waits for a formula that takes long to learn.** That register is held: a jump
  leaves it as it is. If this is wrong three times, the next small copy learns it in the
  background.
- **When it does not pay**: after every 6 batches their speed is compared with the CPU,
  or after 3 if they took more than half a second. If the GPU was slower, it rests for a
  quarter of a second, then for half a second, up to a minute, and the CPU goes on. With
  `--threads N` it never rests, so tests always use it.
- **A window that got nothing for 300 ms goes on with the CPU** until a batch is ready. The
  batch stays right, because the design does the same on both.

### How `player.zig` keeps the time steady

```
      shown now           the design is here
 ─────────●════════════════════●┄┄┄┄►  time of the design
          │   100 ms: ready    │
 press ───┘   pictures wait    └── the design sees the press here
```

- **Every press takes effect equally late**, 100 ms after it, to within 2 ms. The button
  on the screen reacts at once. The queue hides work that takes less than that.
- **What is shown moves at one constant speed**, the speed of the board if possible.

| When | What `Pace` does |
| --- | --- |
| The queue is empty | The picture stands still. The speed stays the same |
| It stood still for half of a second, or for 10% of 5 seconds, or a little with no time left at all | Goes on at 85% of what was really possible |
| No trouble for some time, and at least a quarter of the time was left | Faster: up to twice, near the last limit only 10% |
| That was too fast | Waits twice as long before it tries again, up to 5 minutes |

Only the first rule counts in the first 5 seconds, because there is much to learn then.

### `tests/run.sh`

For every design in `bench/designs`:

```
 VHDL ──► netlist.json ──► Verilog ──► Icarus ──┐
   │            │                               ├─► equal on every clock?
   ├────────────┼──────────► GHDL ──────────────┘
                ├──► tishtrya report ──► equal to tests/expected/?
                └──► tishtrya run ─────► equal to GHDL on every clock?
                     then 32 predictions, all right?
                     then many pieces at once, still equal?
                     then on every GPU here, still equal?

 formulas.vhd ──► one formula of every kind found? every prediction right?
 chaos.vhd ─────► no formula: still equal? few wrong predictions?
 digits.vhd ────► digits.ucf to a board file: right digits in every mode?
 older.vhd ─────► accepted, with a warning? right digits?
 loop.vhd ──────► refused, with the right line?
 spin.vhd ──────► accepted, with a warning? one step per clock, in every mode?
 wide.vhd ──────► few wrong pieces on the GPU, although the group is too wide?
 fleeting.vhd ──► only `dx` proven? same outputs? value of `dx` right, or null?
                     (`vga` once more on the DE0-CV,
                      with a picture of its screen)

 command line ──► tishtrya host without a window: new project, press, waves, boards,
                     a mistake and its repair, commands that must be refused

 an agent ──────► tishtrya mcp, as an old and as a new client: every tool, wrong input,
                     a call that is taken back, the end of the client

 play.jsonl, twice ──► tishtrya serve, in all three modes and with pieces
                         ├─► the second time equal to the first?
                         └─► all modes equal?
```

Then every kind of cell, in odd widths up to 130 bits:

```
 cells.sh ──► cells.v ──► Icarus with Yosys's own cell models ──┐
                 │                                              ├─► compare.awk
                 └──► Yosys ──► tishtrya run ───────────────────┘
```

| File in `tests/` | What it does |
| --- | --- |
| `run.sh` | Runs all tests |
| `netlist_tb.v` | Test bench for a netlist written back as Verilog |
| `play.jsonl` | Commands for `tishtrya serve`: a recording that is played twice |
| `vga.qsf` | Pins of `vga`, as Quartus writes them |
| `cells.sh` | Writes about 650 random cells and memories; the same ones for the same seed |
| `cells_tb.sh` | Writes the test bench for them |
| `expected/` | Reports, and a picture that was compared with a monitor written in VHDL |
| `compare.awk` | Compares two traces; an undefined digit matches anything |

## `bench/run.sh`: GHDL against Verilator

The same VHDL file goes down two paths. Both get the same inputs, and their
outputs must be equal on every clock before any speed is measured.

```
                    designs/NAME.vhd
                           │
            ┌──────────────┴──────────────┐
            │                             │
            │                      ghdl --synth
            │                             │
            │                      Verilog netlist
            │                             │
            │                         verilator
            │                             │
            │                        C++ class
            │                             │
            │                    verilator_glue.cpp
            │                             │
         tb.vhd                        sim.zig
            │                             │
     GHDL simulation               compiled program
            │                             │
            └──────────►  equal?  ◄───────┘
                           │
                    clocks per second
```

| File | Language | What it does |
| --- | --- | --- |
| `run.sh` | Bash | Builds every design both ways, compares the outputs, measures speed |
| `tb.vhd` | VHDL | Test bench: makes the clock, reset and pseudo-random inputs, and hashes the outputs |
| `sim.zig` | Zig | Does exactly what `tb.vhd` does, for the Verilator version |
| `verilator_glue.cpp` | C++ | Two small functions that let Zig use Verilator's C++ class |

### Designs

All six have the same ports, so one test bench fits all:

```
            ┌───────────┐
   clk ────►│           │
   rst ────►│    dut    ├────► q (32 bits)
  stim ────►│           │
 (32 bits)  └───────────┘
```

| File in `designs/` | What it is | What it catches |
| --- | --- | --- |
| `counter.vhd` | Counter with enable and load | Basic registers |
| `shift.vhd` | One chain as wires, one as registers | Registers updated in the wrong order |
| `mac.vhd` | Eight 18x18 multiply-accumulate units | Signed and wide arithmetic (DSP blocks) |
| `memory.vhd` | 1024 x 32 RAM | Reading an address while it is written |
| `divclk.vhd` | Second clock made by a register | Clock order, asynchronous reset |
| `load.vhd` | Registers that load without a clock, also from each other, and a latch | A load that sees values from after the clock edge, lost start values |
| `vga.vhd` | 640x480 picture with a moving ball | A realistic design with a picture |

## `bench/run_gpu.sh`: CPU against GPU

`mac` and `vga` are written again by hand, once for the CPU and once for the
GPU. This measures the hardware; it is not the engine.

```
   gpu/models.zig         gpu/kernels.cu       hashes from run.sh
     (CPU code)             (GPU code)              (GHDL)
         │                      │                      │
         │                    nvcc                     │
         │                      │                      │
         └───────────►    gpu/main.zig    ◄────────────┘
                                │
              all equal?  then measure 1 to 131,072 runs
```

| File | Language | What it does |
| --- | --- | --- |
| `run_gpu.sh` | Bash | Builds the two sides and starts the program |
| `gpu/main.zig` | Zig | Loads the kernels, checks all results against GHDL, measures speed |
| `gpu/models.zig` | Zig | `mac` and `vga` for the CPU |
| `gpu/kernels.cu` | CUDA | `mac` and `vga` for the GPU, and one run split over many threads |
