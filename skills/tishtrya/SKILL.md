---
name: tishtrya
description: Write, run and test VHDL on Tishtrya, a virtual FPGA board with a VGA screen, buttons, switches, lights and digits. Use it when the user wants to make or change hardware in VHDL, a game or circuit for an FPGA board, when they mention Tishtrya, a .vhd file, or a .qsf, .xdc, .ucf, .lpf or .pcf pin file, or when a design must be tried without a real board.
license: Apache-2.0
compatibility: Needs the program tishtrya, as an MCP server (tishtrya mcp) or on PATH, with GHDL and Yosys.
---

# Working with Tishtrya

Tishtrya runs VHDL on a virtual board. Every clock is exact, so the same steps always give the
same result. The person sees the board in a window, and everything you do on it.

There are two ways in. Both do the same on the same open board:

| | MCP tool | Command line |
| --- | --- | --- |
| New design that already works | `new_project` | `tishtrya new "Ball game" --example screen` |
| Open existing VHDL | `open` | `tishtrya open src/ board.qsf` |
| After every change of the VHDL | `build` | `tishtrya build` |
| Names of buttons, lights, files | `state` | `tishtrya state` |
| Run exactly so long | `run` | `tishtrya run 3 pictures`, `run 20ms`, `run 5000` |
| Run until something happens | `run` with `until` | `tishtrya until lives=0 --within 5s` |
| Press a button | `press` | `tishtrya press KEY2 --for 100ms` |
| See the screen | `picture` | `tishtrya picture screen.png`, then look at the file |
| Values inside the design | `signals` | `tishtrya read score`, `tishtrya signals ball` |
| Why did it happen? | `waves` | `tishtrya waves score state --before 40` |
| Waste and probable mistakes | `advice` | `tishtrya advice` |
| Several steps, everything else | `commands` | any command; `tishtrya help` lists all |

Prefer the MCP tools if you have them: pictures come back directly.

## The loop

1. **Start from something that works.** For a new idea use `new_project`. Its VHDL has a port
   for every part of the board, with the right names and levels. For a screen take the example
   `screen`. For existing VHDL use `open` with its files or folder and, if there is one, its
   pin file. `entities FOLDER` lists what could be its `top`.
2. **Change the VHDL** with your own editing tools. `state` shows where the files are. Rules
   that avoid most trouble are in the skill `vhdl-for-boards`.
3. **`build`.** An error shows file, line and column. The design from before keeps running, so
   nothing is lost. Repair and build again.
4. **Try it like a person.** Run some pictures, look, press, run, look again:

   ```json
   {"lines": ["run 3 pictures", "picture", "press KEY3 --for 200ms", "run 1 pictures", "picture"]}
   ```
5. **Check it with numbers, not only by eye.** Read the signals that must have changed, or run
   `until` a condition holds.
6. **`advice`** after bigger changes. Then `commands` with `go`, so that the person can play,
   and tell them what to press.

## Time

- With the MCP tools, a design stands still at clock 0 after `open`, `new_project` and `build`.
  On the command line, add `--paused` for that. Without it, it runs at once.
- `run`, `press` with a time, and `until` leave the design standing still, so nothing is
  missed between your calls. `go` lets it run at real speed for the person.
- One picture is 1/60 second. The first complete one ends in the second frame, so begin with
  `run 3 pictures`.
- A design that reacts once per picture needs a press of at least 20 ms. 100 ms is a normal
  short press, and moves things by about 6 steps.
- Time is that of the board. A big design may be slower than the board; then use shorter
  times. A long run stops after 25 s (MCP) and says how far it got.
- To try two things from the same moment: `remember`, first try, `go-back`, second try.

## Boards

`boards` lists them. Without one, Tishtrya takes a pin file next to the VHDL, or makes a board
that fits the ports. To add one: `board add my.xdc --name "My board" --use`. A pin file does
not say whether a button gives 0 or 1 when it is pressed. Ask the person or check the board's
manual, and give `--low btn` or `--high btn`.

## Do not

- Do not say that a design works because it builds. Run it, press something, look.
- Do not change the pin file or the board only to make an error go away.
- Do not pass a design that you did not try with every button it uses.
- If the person is playing (`state` says "Runs"), your `run` or `press` takes the board from
  them. Say so, and use `go` when you are done.
