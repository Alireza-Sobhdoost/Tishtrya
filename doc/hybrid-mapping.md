# Hybrid CPU and GPU mapping

Ideas for deciding which part of a design runs on the CPU and which on the
GPU. Nothing here is built yet; the plan is in [roadmap.md](roadmap.md). The
measurements are in [`bench/README.md`](../bench/README.md).

## What we know

- **Many runs:** the GPU wins, by about 35 to 45 times in Phase 0.
- **One run of a small design:** the CPU wins, by about 11 to 20 times.
- **One run of a large design:** papers report GPU wins. We have not measured
  this ourselves.
- What suits a GPU is *parallel* logic, not just a lot of logic: 1,000
  multipliers side by side suit it, 1,000 in a chain do not.

## Idea 1: decide from the netlist

Count LUTs and DSP blocks, and use a heuristic to place each part. Counts
alone are not enough, so measure five things for each part:

| Measure | Question |
| --- | --- |
| Work | How many LUTs, DSP blocks and memories? |
| Width | How much can run at the same time? |
| Depth | How many levels must wait for each other? |
| Trips | How often does it exchange data with the rest? |
| Slack | How many clocks from inputs ready to result needed? |

```
Is the slack longer than the trip + GPU time?  ── no ──► CPU
                    │ yes
Is the batch wide, with a lot of work?         ── no ──► CPU
                    │ yes
                   GPU
```

Trips matter most. A trip to the GPU and back takes roughly 10 microseconds
(a typical value, to be measured), and a multiply on the CPU under a
nanosecond. A few DSP blocks alone are therefore never worth sending.

## Idea 2: hide the trip

The CPU knows how long a GPU trip takes, so it keeps working and uses the GPU
result when it arrives.

```
time ─────────────────────────────────────────►
CPU:  game logic, frame 2 │ game logic, frame 3
GPU:  pixels of frame 1   │ pixels of frame 2
```

A frame then takes as long as the slower side, not the sum of both.

- It only works for parts that do not need the clocks in between. Pixels
  qualify if the state they are drawn from is fixed for the frame, and if they
  never affect the game logic. Accumulators usually do not qualify.
- The GPU must return a big batch. Taking one step in ten saves 10% at most.
- The tool must prove the independence from the netlist. If it cannot, the
  part stays on the CPU.

## Idea 3: guess and check

For parts that do depend on earlier clocks, the GPU can start from a guess,
such as "no button changes in the next 1,000 clocks". The CPU checks the guess
later. A wrong guess is thrown away and calculated again, so results stay
correct. We first wanted to do this last, but measurements put it first: see
[Phase 4](roadmap.md#phase-4-many-pieces-of-time-at-once).

## Idea 4: learn the mapping

Let reinforcement learning (RL) choose the mapping for each user's machine and
each design, instead of using fixed rules.

**Why it fits here.** An operating system scheduler has microseconds to decide,
too little time for a learned policy. Tishtrya decides once, before the run,
and then simulates millions of clocks with that choice. Spending seconds on a
better mapping can pay off, and the result can be saved for the next run.

| Part of RL | Here |
| --- | --- |
| State | The five measures of every part, plus the speed of this CPU, GPU and the link between them |
| Action | Put a part on the CPU or GPU, choose the batch size, join or split parts |
| Reward | Measured clocks per second |

**Correctness is not learned.** RL only picks between mappings that are already
proven to give the same result. A bad choice may be slow, never wrong.

**Risks**

- Each trial costs a real measurement, and measurements are noisy.
- A policy trained on few designs may do badly on new ones.
- Simpler methods may be just as good. With few parts, trying every mapping is
  possible.

**Order of work.** Each step is the baseline the next one must beat:

1. Fixed rules (idea 1).
2. Rules with speeds measured on the user's machine.
3. Search: try the most promising mappings briefly, keep the fastest.
4. RL, trained on the measurements collected in steps 2 and 3.

## Ideas from emulators

A console emulator has the same goal as Tishtrya: run one machine's hardware on
another, fast enough to use live. The difference is that a console runs a
program, while an FPGA design is thousands of circuits working at once.

| Trick | Used by | Here |
| --- | --- | --- |
| Skip what did not change | [ESSENT](https://github.com/ucsc-vama/essent), [GSIM](https://arxiv.org/html/2508.02236v1) (RTL simulators) | Calculate only logic whose inputs changed |
| Translate once and keep it | [RPCS3](https://docs.libretro.com/library/rpcs3/) (PS3) | Turn the netlist into machine code and cache it |
| Slow version first, fast one later | [Dolphin](https://dolphin-emu.org/blog/2017/07/30/ubershaders/) (GameCube), RPCS3 | Start in an interpreter, switch when compiling is done |
| Run ahead, wait only when needed | [bsnes](https://archive.ares-emu.net/near.sh/articles/design/cooperative-threading.html) (SNES) | Idea 2: game and drawing meet only when they must |
| Separate programs for game and picture | [CuLE](https://arxiv.org/pdf/1907.08467) (Atari on the GPU) | One GPU kernel for the game part, one for the pixels |
| Save, go back, repeat | [RetroArch](https://docs.libretro.com/guides/runahead/) | Idea 3: guess and check |

- bsnes went from millions of synchronisations per second to a few thousand.
- CuLE runs 4,096 games about 3.6 times faster in total than the usual CPU
  version, but each single game is slower. Its threads lose up to 30% of their
  speed when they stop doing the same thing.
- Skipping suits the CPU more than the GPU, for that same reason.

In Butterfly-Escape, 4.7% of the signals change on an average clock and 14% on
the busiest one (four windows of 6,400 clocks). GSIM reports 4.6% on a large
processor. It was 3.7 times faster than Verilator on average in one standard
benchmark, because checking what changed costs time too.

## First test: Butterfly-Escape

It needs about 840,000 clocks per frame, and Verilator reaches 0.8 frames per
second. The question was whether any path leads from the pixel logic back into
the game. **None does**, according to `tishtrya report`:

| | Feedback (game) | Feed-forward (mostly pixels) |
| --- | ---: | ---: |
| Steps per clock | 7,986 | 4,067 |
| LUTs (high estimate) | 88,273 | 54,470 |
| DSP blocks (estimate) | 292 | 285 |
| Depth | 601 | 481 |
| Average width | 13.3 | 8.5 |

- The pixels can be drawn later, on the GPU, without changing the game.
- The game part is larger than the pixel part. Moving only the pixels cannot
  make the whole simulation many times faster.
- The logic is deep and narrow: about 600 levels with 13 steps each. Splitting
  one clock over many GPU threads would mostly be waiting. Drawing many pixels
  at the same time avoids that.
- 485 bits go from the game to the pixels. Drawing a whole frame in one trip
  only works if they are fixed, or easy to predict, during the frame. Over four
  frames they were: only the scan position changed all the time, see
  [roadmap.md](roadmap.md#measured-what-changes-during-a-picture).
