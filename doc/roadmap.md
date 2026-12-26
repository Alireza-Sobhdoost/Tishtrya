# Roadmap and key decisions

Decisions marked *proposed* are not final. Measurements are from
[Butterfly-Escape](https://github.com/Ohtears/Butterfly-Escape-VHDL) on a Core i9-13900H and an RTX 4060 Laptop.

| Phase | Result | State |
| --- | --- | --- |
| 0 | Benchmark: the speeds to beat | done |
| 1 | Netlist loader and CPU/GPU split report | done |
| 2 | CPU engine that matches GHDL on every clock | done |
| 3 | First live view: screen, buttons, interface for agents | done, sound follows |
| 4 | CUDA engine: whole pictures, and many runs | next |
| 5 | Comparison with a real board | |
| 6 | Full app | |
| 7 | AMD and integrated GPUs | |
| 8 | Faster synthesis | |

## What the papers and our measurements say

**1. Do not run one clock at a time on the GPU** (*proposed*). In the papers,
the fastest single run on a GPU reaches about 65,000 clocks per second
([GEM](previous-work/list.md#gem)). [Toucan](previous-work/list.md#toucan)
reaches 2,000 to 12,000. They win on huge designs, where Verilator is even
slower. Our CPU engine runs Butterfly-Escape at 1.5 million. The designs differ, so
this is no direct comparison, but our own test agrees: 400 logic levels with a
meeting after each one gave 70,000.

**2. Give the GPU many independent copies of the same work** (*proposed*).
[RTLflow](previous-work/list.md#rtlflow) does this with many tests. It breaks
even with Verilator at 256 to 1,024 tests and is up to 40 times faster at
65,536. One VGA picture has 307,200 pixels. If the game state is fixed while a
picture is drawn, every pixel is one such copy.

**3. Keep multiplications whole.** GEM splits them into gates and its program
for one processor grows to 46 MB. Toucan keeps them and needs 7 MB. We already
keep them.

**4. Do less before doing it in parallel** (*proposed*).
[GSIM](previous-work/list.md#gsim) gets its speed from skipping work. Our
measurement below shows how much is left to skip.

## Measured: what changes during a picture

Four pictures, 3.4 million clocks, one button press:

| Signals from the game to the picture | Changes |
| --- | ---: |
| Scan position (which pixel is drawn now) | up to 1,680,874 |
| Everything else in the game | at most 33 each |

So a picture can be drawn as one batch, because the scan position is easy to
predict. This was a quiet part of the game. A busy one must be checked too, and
the engine must notice a change in the middle of a picture.

At first, moving only the pixels would not have helped. A random number
generator changes on every clock and wakes about 3,200 steps, but in 220,000
clocks no register used the result. Step 3.1 skips such work:

| Clocks per second | Before 3.1 | After 3.1 |
| --- | ---: | ---: |
| Game and pixels | 535,000 | 1.5 million |
| Game without the pixels | 590,000 | 3.3 million |

Now the pixels are more than half of the work, so giving them to the GPU can
help. The game alone is still about 15 times slower than the real 50 MHz.

## Phase 3: first live view

| Step | What | Done when |
| --- | --- | --- |
| 3.1 | Calculate a register's input only when the register will take it | Done: same outputs as GHDL, 3 times faster |
| 3.2 | [Board file](usage.md#3-connect-it-to-a-board): which pin is the clock, the screen, a button | Done: `vga` and Butterfly-Escape run on the same board file, which is made from a Quartus file. The window will offer the same import |
| 3.3 | Screen probe that turns VGA signals into pictures, without a window | Done: every pixel equals that of `vga_probe.vhd`, a monitor in VHDL, for `vga` and Butterfly-Escape |
| 3.4 | [Agent interface](usage.md#5-let-a-program-or-an-agent-play): run, press, read signals, get a picture, save, go back | Done: a recording gives the same answers twice, and in all three modes. All 299 signals inside Butterfly-Escape were equal |
| 3.5 | [Window](usage.md#play-in-the-window) with screen, buttons and speed | Done: `vga` runs live at 28 million clocks per second, Butterfly-Escape in slow motion at 1.5 million. A recording from the window gives the same picture through `serve`. Importing a board in the window is still to come |

The window uses the same interface as the agents, so neither can see something
that the other cannot. Sound follows after the window.

| Decision | Proposed | Why |
| --- | --- | --- |
| First step | 3.1, before the window | Everything after it gets faster, also the GPU phase |
| Window library | [SDL3](https://github.com/libsdl-org/SDL) with [DVUI](https://github.com/david-vanderson/dvui) 0.5.0 (decided) | SDL3 (C) gives the window, keyboard, sound and game controllers. DVUI (Zig) draws buttons and panels on it, and 0.5.0 works with Zig 0.16 |
| Agent interface | JSON, one message per line | Works from every language; MCP can be a thin layer on top |
| Time | Counted in clocks, never in seconds | The same input gives the same result at any speed |
| Slow designs | Slow motion, with the real speed shown | Never skip clocks silently |

## Phase 4, as it looks now

```
 CPU:  game, picture 2 ─────► game, picture 3 ─────►
          │ state               │ state
          ▼                     ▼
 GPU:     all pixels of 2       all pixels of 3
```

It needs three things: proof that the pixels never reach the game (done, from
the netlist), a check that the state stays fixed during a picture, and the
CPU engine as a fallback for pictures where it does not.

After Phase 4 comes a **test of shooting** in Butterfly-Escape: hits, explosions and
special balls, compared with GHDL. A shot at an empty field is already equal, in all
72 pictures. Until then, no test hits a ball.
