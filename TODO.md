# To do

Small ideas and open problems. The big steps and their order are in
[doc/roadmap.md](doc/roadmap.md#next-steps). Write down new ideas here in one line, and
move them to **Done** with the date.

## Speed

- [ ] **Pac-Man on many threads and on a GPU.** One core runs 3.8 million clocks/s, 16 threads
      2.9 and an RTX 4060 with CUDA 2.8: predicting costs more than running. Its registers
      depend on each other in one large ring, so no formulas are found for all of them
- [ ] The first presses of a game can make a short standstill (goal: 33 ms). Longest of 24
      presses at the very first start: 277 ms in Butterfly-Escape, 106 ms in the ball game.
      At the next start: 67 ms (its first four presses) and 26 ms
- [ ] A press shows after 3 pictures; the goal is 2
- [ ] Divide the pieces between CPU and GPU by measured speed

## Warnings and advice

- [ ] A `rising_edge` inside another one: GHDL makes it a constant 0 without a word
- [ ] An estimate of the power, from how often signals change

## Window

- [ ] Play a recording. Today only `serve` can, and it shows nothing
- [ ] Draw the board as it really looks
- [ ] Digits that share their wires show late in large designs: `look` runs up to 1/50
      second of the board ahead

- [ ] The message about changed files: one of four sketches will be chosen

## Tests

- [ ] An automatic test that hits a ball in Butterfly-Escape
- [ ] Compare with a real board (waits for hardware)

## GPUs

- [ ] Run it on real AMD hardware: a card and one inside the processor
- [ ] The Intel driver takes about 30 seconds for a large game, the first time, and more than
      4 minutes for Pac-Man. Let the processor run the design meanwhile

## Done

- [x] 2026-12-27: Open a folder and choose the top entity, reload, and see which files changed
- [x] 2026-12-27: Work for nothing: logic sleeps while a simple condition is false. Pac-Man on
      one core: 0.34 to 3.8 million clocks/s
- [x] 2026-12-27: Every GPU through Vulkan: AMD, Intel and NVIDIA
- [x] 2026-12-27: MCP server and skills for AI agents
- [x] 2026-12-27: Projects, boards from pin files, waveforms and one report with advice, in the
      window and on the command line
- [x] 2026-12-27: Old values that do not matter are not predicted any more
- [x] 2026-12-27: Warn about signals that nothing reads
