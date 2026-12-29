# Roadmap and key decisions

Decisions marked *proposed* are not final. Measurements are from
[Butterfly-Escape](https://github.com/Ohtears/Butterfly-Escape-VHDL) on a Core i9-13900H and an RTX 4060 Laptop.

| Phase | Result | State |
| --- | --- | --- |
| 0 | Benchmark: the speeds to beat | done |
| 1 | Netlist loader and CPU/GPU split report | done |
| 2 | CPU engine that matches GHDL on every clock | done |
| 3 | First live view: screen, buttons, interface for agents | done, sound follows |
| 4 | CUDA engine: whole pictures, and many runs | nearly done, see [next steps](#next-steps) |
| 5 | Comparison with a real board | waits for hardware |
| 6 | Full app: one program with a window and a command line | done |
| 7 | AMD and integrated GPUs | done, see [below](#decision-vulkan-for-all-gpus); nobody ran it on AMD hardware yet |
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
| 3.2 | [Board file](usage.md#connect-it-to-a-board): which pin is the clock, the screen, a button | Done: `vga` and Butterfly-Escape run on the same board file, which is made from a Quartus file. The window will offer the same import |
| 3.3 | Screen probe that turns VGA signals into pictures, without a window | Done: every pixel equals that of `vga_probe.vhd`, a monitor in VHDL, for `vga` and Butterfly-Escape |
| 3.4 | [Agent interface](usage.md#let-a-program-play): run, press, read signals, get a picture, save, go back | Done: a recording gives the same answers twice, and in all three modes. All 299 signals inside Butterfly-Escape were equal |
| 3.5 | [Window](usage.md#2-the-window) with screen, buttons and speed | Done: `vga` runs live at 28 million clocks per second, Butterfly-Escape in slow motion at 1.5 million. A recording from the window gives the same picture through `serve`. Importing a board in the window is still to come |

The window uses the same interface as the agents, so neither can see something
that the other cannot. Sound follows after the window.

| Decision | Proposed | Why |
| --- | --- | --- |
| First step | 3.1, before the window | Everything after it gets faster, also the GPU phase |
| Window library | [SDL3](https://github.com/libsdl-org/SDL) with [DVUI](https://github.com/david-vanderson/dvui) 0.5.0 (decided) | SDL3 (C) gives the window, keyboard, sound and game controllers. DVUI (Zig) draws buttons and panels on it, and 0.5.0 works with Zig 0.16 |
| Agent interface | JSON, one message per line | Works from every language; MCP can be a thin layer on top |
| Time | Counted in clocks, never in seconds | The same input gives the same result at any speed |
| Slow designs | Slow motion, with the real speed shown | Never skip clocks silently |

## Phase 4: many pieces of time at once

### Measured: the game almost never does anything

Butterfly-Escape, 230 million clocks (4.6 seconds of play, with the first ball):

| In how many clocks does this change? | Clocks |
| --- | ---: |
| Counters, random generator, 25 MHz clock | every clock, or every second one |
| Line and picture position, and what follows from them | 145,000 |
| **Everything else in the game** | **128** |

The first two rows can be predicted: a counter goes up by one, and the random
generator always follows the same formula. So the state of the game a million clocks
from now is nearly always known without calculating the clocks in between. The test
had few button presses and no ball was hit; a busy moment has more such clocks.

### The idea (*proposed*)

```
 one after the other:   piece 1 ──► piece 2 ──► piece 3 ──► piece 4

 at once:               predict the start of every piece, then
                        piece 1 ──►┐
                        piece 2 ──►┤ does each one end exactly where
                        piece 3 ──►┤ the next one started?
                        piece 4 ──►┘
                          yes: all are right
                          no:  keep those before the wrong start, go on from there
```

A wrong guess costs time, but never gives a wrong result. This is "guess and check"
from [hybrid-mapping.md](hybrid-mapping.md#idea-3-guess-and-check). It moves the game
**and** the pixels, not only the pixels, and it gives a GPU what it is good at: many
independent copies of the same work.

### Measured: how much it can give on the CPU

20 million clocks in pieces of 200,000. The starts were **not predicted yet**, but
taken from a normal run, so this is the best case:

| Pieces at once | Clocks per second | Faster |
| ---: | ---: | ---: |
| 1 | 1.6 million | |
| 4 | 5.9 million | 3.8 times |
| 6 | 8.6 million | 5.4 times |
| 12 | 12.1 million | 7.7 times |
| 20 | 13.5 million | 8.5 times |

All 500 pieces ended in the right state. The real board runs at 50 million.

### Steps

| Step | What | Done when |
| --- | --- | --- |
| 4.1 | [Predict the state](codebase.md#how-predictzig-works) some clocks ahead, for every design | Done, see below |
| 4.2 | Pieces at once on all CPU cores, in `run`, `serve` and the window | Done, see below: same outputs and pictures as one after the other, also with button presses |
| 4.3 | Formulas for counters and random generators, which jump over any number of clocks | Done, see below: 200,000 clocks ahead in 12 microseconds |
| 4.4 | The same steps as a CUDA kernel, one piece per GPU thread | In parts, see [the plan](#plan-the-gpu) |
| 4.4a | Record which gates change together, and cut the groups where it costs least | Done, see [below](#measured-cutting-where-it-costs-least) |
| 4.4b | Write the design as CUDA, for `run` | Done, see [below](#measured-the-gpu): same as GHDL on every clock |
| 4.4c | Formulas on the GPU: every thread finds its own start | Postponed: predicting takes only 3% of the time now. Again if short batches in 4.4d, or other designs, need it |
| 4.4d | The window: run ahead, show at the speed of the board | Real speed: done. A button press shows within 2 pictures: nearly, usually 3, see [below](#measured-the-gpu-in-the-window) |
| 4.5 | **Steady time.** The speed of the board if possible, otherwise a constant slower one | In parts: |
| 4.5a | A press takes effect a fixed time later, and the design is shown at one constant speed | Ten random games: no standstill over 33 ms, speed within 2%. Built, but not reached yet, see [below](#measured-steady-time) |
| 4.5b | Keep what was learned for the next start | The first shots are as smooth as later ones. Done, except for the very first press, see [below](#measured-remembering-what-was-learned) |
| 4.5c | More reserve: the GPU never waits for the CPU. Done, see [below](#measured-the-gpu-never-waits) | All ten games stay at 50 million |
| Later | Divide the pieces between CPU and GPU by measured speed, if we need still more. Here learning may help: how long a piece should be, and who runs it | More reserve than with either one alone, or we keep the fastest one |

### Plan: the GPU

Measured with a throwaway experiment, RTX 4060 Laptop, Butterfly-Escape while playing.
Best case: the starts came from the CPU, and the screen was not recorded. All end
states were compared with the CPU, and all were right.

| 16,384 pieces of 1,600 clocks | Clocks per second |
| --- | ---: |
| Groups of 100 steps, memory laid out as on the CPU | 52 million |
| and values that are used together stored together | 72 million |
| and groups cut where it costs least | 86 million |

- **Chains stay whole.** The order of the gates follows the chains. Only the places of
  the cuts are chosen: the fewest values that cross, and gates that run at the same
  moments together. Sorting the gates by how often they change broke the chains, and
  was slower (71 to 74 million).
- Making the pieces short costs almost nothing:

| Clocks per piece | 4,096 pieces | 16,384 pieces | Time for 16,384 | That is this much board time |
| ---: | ---: | ---: | ---: | ---: |
| 1,600 | 54 million | 86 million | 303 ms | 524 ms |
| 400 | 53 million | 85 million | 77 ms | 131 ms |
| 100 | 52 million | 82 million | 20 ms | 33 ms |

- Short pieces need many predictions. We expected 12 microseconds for each, as for
  200,000 clocks ahead. Later we measured 0.4: a jump of only 800 clocks is quick.

### Plan: running at the speed of the board

The board file says how fast the clock is. Being faster than that is used for running
ahead, not only for waiting:

```text
          shown now                      calculated until here
              │                                   │
   ───────────●═══════════════════════════════════●┄┄┄┄┄┄┄►  time of the design
              │   ready: pictures and sound       │
              │
   button ────┘   throw away what is ready, go back to the state at ●,
                  calculate again with the button pressed
```

- **The clock of the board leads.** What is shown always follows real time. The window
  does this already, but it calculates only 8 milliseconds ahead.
- **Run ahead** as if nobody touches the board, like
  [run-ahead](https://docs.libretro.com/guides/runahead/) in emulators and rollback in
  online games. A press costs one small batch, not a wrong picture.
- **Batches grow and shrink:** short right after a press, longer while nothing happens.
- **Sound** later: the sound card has its own clock, which is never exactly equal to
  ours. Change the playback rate by less than 0.5%, so that nobody hears it
  ([dynamic rate control](https://docs.libretro.com/development/cores/dynamic-rate-control/)).
- **Too slow** for the board: do not try to catch up, show the real speed. This works
  already.
- `run` and tests do not wait: there, faster is better.

### Measured: predictions

| Design | Ahead | Right | Small copy, clocks per second |
| --- | ---: | ---: | ---: |
| Butterfly-Escape, title, start, three buttons | 200,000 | 196 of 200 | 22 million |
| Butterfly-Escape, the same | 20,000 | 1,495 of 1,500 | 24 million |
| `vga` on the board | 200,000 | 297 of 300 | 48 million |
| `counter`, `divclk`, `mac`, `shift`, `vga`, random inputs | 500 | all | |
| `memory`, random writes | 500 | none, all noticed | |

- Most wrong ones happened while the copy was still learning a new counter.
- A small copy is only useful if it is much smaller than the design. For `mac` it is
  the whole design, so pieces cannot make that one faster.
- Without formulas, the small copy must run every clock, so nothing gets faster than it. It is enough
  for the CPU, but not for the GPU. That is why the formulas come before the GPU.

### Measured: pieces at once on the CPU

Intel i9-13900H, 20 threads. Butterfly-Escape with its screen, 60 million clocks
(15 million with one thread), with predicted starts:

| Pieces at once | Clocks per second | Faster |
| ---: | ---: | ---: |
| 1 | 1.2 million | |
| 6 | 7.9 million | 6.6 times |
| 10 | 10.1 million | 8.4 times |
| 14 | 10.3 million | 8.5 times |
| 18 | 9.9 to 10.7 million | 8 to 9 times |

- In the window it runs at 11 million, instead of 1.5 million. The real board is still
  about 5 times faster.
- 6 or 7 of 3,000 predictions were wrong. Each one costs only a moment.
- Pieces of 5,000 to 20,000 clocks are best. Longer ones are slower (200,000: 8.9
  million).
- More than 10 threads hardly help, because the processor has only 6 fast cores.
- The outputs were compared on all 9 million clocks of a game with four button presses,
  and on a million clocks of each design in `bench/designs`: all equal. `memory`, where
  nearly every prediction is wrong, is also right, but gains nothing.

### Measured: cutting where it costs least

Butterfly-Escape, 6 million clocks with the start button pressed, one thread:

| Groups | Clocks per second | Steps per clock |
| --- | ---: | ---: |
| 100 steps each | 1.34 million | 1,514 |
| Best cuts, 100 steps at most | 1.9 to 2.0 million | 1,258 |
| Best cuts, 200 steps at most | 1.9 million | 1,280 |

With 18 threads and predicted starts, 100 million clocks: from 12.1 to 18.4 million. The
recording takes about 0.2 seconds at every start. A longer one was not better.

On the GPU, in the experiment: 72 million with equal groups, 81 million with a
recording of the first clocks, 86 million with a recording of the game being played.

### Measured: the GPU

Butterfly-Escape while playing, RTX 4060 Laptop, with `tishtrya run`. This is the complete
program, with predictions, warm-up and wrong pieces thrown away:

| | Clocks per second | Against the board (50 MHz) |
| --- | ---: | ---: |
| CPU, 18 threads, 400 million clocks | 19 million | 0.4 times |
| GPU, 1 billion clocks | 55 million | 1.1 times |

| Clocks per piece (200 million clocks) | 400 | 800 | 1,600 | 3,200 |
| --- | ---: | ---: | ---: | ---: |
| Clocks per second | 50 million | 48 million | 43 million | 23 million |

- The outputs of 3 million clocks and 46 pictures are the same as on the CPU. The six small
  designs are the same as in GHDL, and all kinds of cells the same as the Yosys models.
- Of the 18 seconds for 1 billion clocks, 0.6 are predictions.
- A wrong prediction, about every 19 million clocks, throws away the rest of its batch.
  Together that is 17% of all pieces. The warm-up takes about 7%.
- Building the CUDA code takes 21 seconds, once.

### Measured: the GPU in the window

Butterfly-Escape, RTX 4060 Laptop, plugged in. A test presses the start button, waits,
then turns and shoots eight times, one press every 0.4 seconds:

| | Before | Now |
| --- | ---: | ---: |
| Speed while playing | 50 million | 50 million, the speed of the board |
| Longest time between two pictures, nobody presses | 22 to 155 ms | 22 ms |
| The same after a press, usually | 150 to 250 ms | 39 to 56 ms |
| The same, when the predictor meets something new | up to 290 ms | 73 to 125 ms |
| The longest one in ten random games of 30 seconds, all buttons | seconds, and one crash | 280 to 360 ms, mostly just after the start |
| `run`, 1 billion clocks | 55 million | 62 million |
| `run`, 450 million clocks with 15 presses | not measured | 45 million |

"Before" is the first version that worked in the window, partly measured on battery.

What helped:

- **The warm-up was too long.** It had grown from 16 to 64 clocks because of events in the
  game, and stayed there. For short pieces that was a quarter of the work.
- **Learning a formula made everything wait**, up to 0.6 seconds. Now it happens in the
  background.
- **Giving up a batch** worked only in its first third.
- **A press waited for a whole batch**, only to last its millisecond of board time. With
  many quick presses the game was 600 times too slow. Now later presses wait in a queue.
- **After a reset, the line counter of the screen was never learned again**, because
  practising stopped at the first register without a formula.
- **Runners were missing the pulses** that they listen to, so they stood still.

What is left:

- The GPU is only 1.1 to 1.3 times faster than this board, so after many presses in a row
  it needs a second or more to be ahead again. In 2 of 6 tests the speed was more than 3% away
  from 50 million just after the last press. On battery the GPU is slower still.
- Random games were recorded, with the picture at the end. Eight were played again on the
  CPU, and one on the GPU with `serve`: every picture was the same.
- The first shots cost more than later ones, because their registers are not known yet.
  Keeping what was learned for the next start would help. That belongs to 4.5.

### Measured: steady time

Step 4.5a. The same ten random games of 30 to 60 seconds, RTX 4060 Laptop, plugged in.
Every press now takes effect 100 ms later, and pictures wait in a queue meanwhile.

| | Before | Now | Goal |
| --- | ---: | ---: | ---: |
| Speed at the end of a game | 37 to 53 million | 50.0 million in 7 games, 45 to 47 million in 3 | 50 million |
| Longest gap between two pictures after a press, median | 52 to 73 ms | 22 ms | 33 ms |
| Presses with a longer gap than 33 ms | not counted | 104 of 658 | 0 |
| The longest gap, just after the start | 277 to 357 ms | 259 to 340 ms | 33 ms |
| The longest gap later | not measured alone | 48 to 124 ms | 33 ms |

What helped, besides the queue:

- **Full waves.** 6,144 pieces fit on this GPU at once. Batches of 16,384 needed three
  waves, the last one not full. The window now runs one wave of longer pieces: a batch of
  6,144 x 256 clocks takes 25 ms and holds 31 ms of the board. Before, 16,384 x 64
  clocks took 26 ms and held 21 ms.
- **One hiccup no longer changes the speed.**

| A computer that is too slow | What the window does |
| --- | --- |
| The same game on a board of 100 MHz | Finds about 40 million, then rises in steps of 10% to 52 million |
| Without the GPU | 15 to 19 million, but a new picture only every 100 ms |

What is left:

- The first shots still stop the picture, because their registers are not known yet.
  4.5b, below, solves most of that.
- With many quick presses the GPU has almost no time left. In 3 games the speed fell to
  about 42 million for some seconds. That needs more reserve: 4.5b, then 4.5c.
- While another program uses the GPU, a batch takes 55 ms instead of 25, and the speed falls.
- Still to look at: smoother pictures without a GPU.

### Measured: remembering what was learned

Step 4.5b. The same ten games, with a list learned from other games before:

| | 4.5a | With the list |
| --- | ---: | ---: |
| The longest gap at the first press | 259 to 340 ms | 56 to 108 ms |
| The longest gap later | 48 to 124 ms | 39 to 142 ms |
| Presses with a longer gap than 33 ms | 104 of 658 | 98 of 658 |
| Games that stay at 50 million | 7 of 10 | 7 of 10 |

- **The first press is three times better**, and later ones are about the same: by then
  everything was known before, too.
- **The title screen is what is left of the first gap.** There a batch takes 37 ms and
  holds only 31 ms of the board, so nothing is in reserve when somebody presses start.
  During the game it takes 25 ms.
- **A long list made the CPU 4 times slower at first**: one register without a formula
  stopped all jumps. Now it is held, as on the GPU. A design with 64 multipliers in a
  row even became 9 times faster, from 13 to 116 million clocks per second.
- A design whose state never repeats (`tests/chaos.vhd`) is as fast as before: after three
  wrong predictions the jumps stop.

What is left needs more reserve, so 4.5c.

### Measured: the GPU never waits

Step 4.5c. The plan was to share the pieces between CPU and GPU. We measured first, with
both running at the same time, in millions of clocks per second:

| CPU threads | GPU | CPU | Together | Gain |
| ---: | ---: | ---: | ---: | ---: |
| 0 | 56.8 | | 56.8 | |
| 4 | 55.2 | 6.8 | 62.1 | 9% |
| 8 | 52.1 | 11.1 | 63.2 | 11% |
| 12 | 52.1 | 13.3 | 65.4 | 15% |
| 17 | 44.4 | 14.2 | 58.6 | 3% |

But of the 25.9 ms of a batch, the GPU itself worked only 21.9. The rest was predicting
and copying. So now the CPU prepares the next batch meanwhile. That gives as much, with one
thread instead of twelve:

| | 4.5b | 4.5c | Goal |
| --- | ---: | ---: | ---: |
| `run`, pieces of 256 clocks | 53.0 million | 61.9 million | |
| `run`, pieces of 400 clocks | 56.1 million | 63.3 million | |
| Games that stay at 50 million | 7 of 10 | **10 of 10** | 10 |
| The longest gap at the first press | 56 to 108 ms | 61 to 90 ms | 33 ms |
| The longest gap later | 39 to 142 ms | 30 to 87 ms | 33 ms |
| Presses with a longer gap than 33 ms | 98 of 658 | 96 of 658 | 0 |

- **The speed is now constant** in all ten games.
- **A short first batch after a press** helps too: a wrong prediction is known after 9 ms
  instead of 25.
- **Short gaps remain** at about every seventh press: mostly something new happens
  there, so the first prediction is wrong. On the title screen a batch still takes 34 ms
  for 31 ms of the board, so there is no reserve at the first press.

### Measured: formulas

| One prediction | Running every clock | With formulas |
| --- | ---: | ---: |
| Butterfly-Escape, 200,000 clocks ahead | about 9 milliseconds | 12 microseconds |
| `tests/formulas.vhd`, 1 million clocks ahead | 45 milliseconds | 29 microseconds |

- All nine predicted registers of Butterfly-Escape have a formula. The number of right
  predictions is the same as when running every clock.
- Learning takes 65,536 clocks for most registers, and 840,000 for the line on the screen.
  Until then the small copy runs every clock.
- On the CPU, Butterfly-Escape now runs at 12.5 million clocks per second with pieces.
- Registers that multiply, like the one in `mac`, have no formula.

Not known yet: how well other designs can be predicted. A processor that computes all
the time has few quiet clocks.

**Shooting** in Butterfly-Escape was tested by hand in the window, and works. A shot at an
empty field was also compared with GHDL: equal, in all 72 pictures. No automatic test
hits a ball yet.

### Measured: old values that do not matter

A second game, for a 24 MHz board, draws its balls in a loop. Its variables `dx` and `dy`
always get a new value before they are used, but they are registers, and predicting them
failed in every line of the picture. Now Yosys proves that their old value never matters,
and they are not compared any more
([how](codebase.md#registers-that-nobody-needs-to-predict)).

| | Before | Now |
| --- | ---: | ---: |
| Window on the GPU, clocks per second, nobody plays | 4.2 million | 24.0 million, the speed of the board |
| The same with 45 button presses in 25 seconds | 3.8 million, with the proof only | 24.0 million, after a dip in the first seconds |
| Time for the proof, once per netlist | | 2.9 seconds |

Of 59 registers, exactly these two are proven. In a maze game and in a digital lock there
is none, and looking for them takes 1.4 seconds or less.

The proof alone was not enough. As soon as somebody played, the array of balls was
predicted too. It depends on the counter that times the game, and the other way round, so
both became one group that is too wide for a formula, and every piece was wrong. Worse,
this was remembered for the next start. Now each register of such a group is
[watched alone](codebase.md#how-formulaszig-works).

## Decision: Vulkan for all GPUs

Tishtrya makes a new GPU program for every design, on the computer of the user. So the
question is not only what runs on a GPU of AMD or Intel, but what the user must install.

| Way | GPUs | What the user must install | |
| --- | --- | --- | --- |
| CUDA | NVIDIA | CUDA toolkit | what we had |
| HIP | AMD, only some of them on some systems | ROCm, several GB | |
| oneAPI | Intel, others with plugins | a toolkit of several GB | |
| [SCALE](https://www.tomshardware.com/tech-industry/new-scale-tool-enables-cuda-applications-to-run-on-amd-gpus), [chipStar](https://www.khronos.org/blog/chipstar-brings-cuda-and-hip-applications-to-more-hardware-with-opencl-and-spir-v) | run CUDA code elsewhere | another compiler, and not all of CUDA works | |
| OpenCL | nearly all | a driver that is often not there: on our Linux laptop only the one of NVIDIA. [Mesa works on it](https://phoronix.com/news/Rusticl-2026) | |
| **Vulkan** | all | **nothing: it is in the graphics driver** | chosen |

Vulkan takes programs as SPIR-V. The Zig compiler can write that too, but its author still
[lists many gaps](https://alichraghi.github.io/blog/zig-gpu). Tishtrya needs few kinds of
instructions, so it writes them itself. That also means no separate downloads for AMD,
Intel and NVIDIA: one program finds the GPU when it starts. The papers on simulating
hardware on a GPU, such as [RTLflow](https://tsung-wei-huang.github.io/papers/icpp22-rtlflow.pdf)
and [GEM](https://research.nvidia.com/publication/2025-06_gem-gpu-accelerated-emulator-inspired-rtl-simulation.md),
all use CUDA.

Measured with Butterfly-Escape, 600 million clocks with button presses:

| GPU | Way | Clocks per second |
| --- | --- | --- |
| RTX 4060 Laptop | CUDA | 60 million |
| RTX 4060 Laptop | Vulkan | 74 million |
| Intel inside a Core i9-13900H | Vulkan | 5 million |

- **Vulkan became the usual way for NVIDIA too.** We expected it to be slower. The likely
  reason: the design is in the program only once, and the CUDA code repeats it for the
  warm-up and for both halves of a clock.
- **The first try on Intel** ran at 2 million, and its driver needed 3 GB of memory to
  build the program, and more than 9 GB with smaller groups. Half of the instructions only calculated 64-bit addresses. Now it needs
  less than 2 GB.
- **An integrated GPU is slower than a large processor.** So a project uses it only if you
  choose it.
- **AMD**: the driver builds the programs for a Radeon RX 480, RX 7600 and two integrated
  GPUs, without moving registers to memory. Nobody has run them on real hardware yet.

## Measured: the first presses

The longest gap between two pictures in the window, with presses from the start, on an RTX
4060 Laptop. "Next start" already has what was learned before.

| Game | First start, before | now | Next start, before | now |
| --- | --- | --- | --- | --- |
| Butterfly-Escape | 226 to 459 ms | 65 to 91 ms | 85 to 146 ms | 54 to 90 ms |
| Ball game | 106 ms | 27 to 44 ms | 26 ms | 27 to 28 ms |

Three changes did it: copies no longer wait behind the running pieces (30 ms to 0.6 ms), a
stopped batch hears it at once (up to 38 ms to 1.3 ms), and counters that stand still are
predicted from the start. The total speed is the same as before.

- **Tried and dropped:** pressing every button on a hidden copy to learn ahead. It took 3
  seconds for each button, and the first start stood still for 550 ms.
- **A press still shows 100 ms late.** 70 ms made the gaps no longer on this computer, but
  slower ones need the reserve, and always the same time matters more than a short one.

## Next steps

| Order | What | State |
| --- | --- | --- |
| 1 | [Old values that do not matter](#measured-old-values-that-do-not-matter) | Done |
| 2 | Phase 6: one app for everything, as a window and as a command line, with a better screen and waveforms | Done |
| 3 | MCP and skills, so that AI agents can write hardware with Tishtrya: a thin layer on the same commands | Done |
| 4 | [Phase 7](#decision-vulkan-for-all-gpus): GPUs of AMD and integrated GPUs | Done |
| 5 | Work for nothing: logic that is calculated in every clock although nobody needs the result | Done for one core. Threads and GPUs do not help such a game yet: see [TODO.md](../TODO.md) |
| 6 | The last short standstills: the first presses of a game. This ends Phase 4 | Done: see [below](#measured-the-first-presses) |
| 7 | Sound | |
| – | Phase 5: comparison with a real board | Waits for hardware |

Smaller ideas and open problems are in [TODO.md](../TODO.md).

## The first real board

The first real board is the
[iCESugar-Pro](https://github.com/wuxx/icesugar-pro), which open tools fully
support. It will be used to check the engine against hardware and as the
benchmark target.

| Resource | iCESugar-Pro, 25F version |
|---|---|
| FPGA | Lattice ECP5 LFE5U-25F-6BG256C |
| LUTs | 24K |
| 18x18 multipliers (DSP) | 28 |
| Block RAM | 56 x 18 Kb |
| SDRAM | 32 MB |
| Clock | 25 MHz, pin P6 |

The carrier board adds USB and HDMI. Buttons, audio and other modules are wired
to its pins. There is also a 45F version, with 44K LUTs and 72 multipliers.

### From VHDL to the board

`top` is the top-level entity and `board.lpf` holds the pin assignments.

```sh
ghdl -a --std=08 design.vhd
ghdl --synth --std=08 --out=verilog top > top.v
yosys -p "read_verilog top.v; synth_ecp5 -top top -json top.json; stat"
nextpnr-ecp5 --25k --package CABGA256 --speed 6 \
    --json top.json --lpf board.lpf --textcfg top.config
ecppack top.config top.bit
```

`stat` lists the resources used: `MULT18X18D` cells are DSP multipliers and
`DP16KD` cells are block RAMs. To program the board, copy `top.bit` to the
`iCELink` USB drive.
