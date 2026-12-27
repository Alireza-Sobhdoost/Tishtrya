# To do

Small ideas and open problems. The big steps and their order are in
[doc/roadmap.md](doc/roadmap.md#next-steps). Write down new ideas here in one line, and
move them to **Done** with the date.

## Speed

- [ ] **Work for nothing.** A maze game makes its maze once, but a random direction of
      2 bits still changes in nearly every clock, and the logic of the generator follows it:
      2474 steps per clock. Three steps, for every design:
      1. Every register behind it also has conditions that do not depend on it. While they
         are false, let that logic sleep. Tried on a copy of the netlist: 329 steps, same
         outputs, 0.34 to 0.59 M clocks/s on one core
      2. Ask such a condition once for hundreds of registers. Now about 830 are asked one by
         one in every clock
      3. Find out why 18 threads give only 0.63 M, although nearly all predictions are right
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

## Tests

- [ ] An automatic test that hits a ball in Butterfly-Escape
- [ ] Compare with a real board (waits for hardware)

## GPUs

- [ ] Run it on real AMD hardware: a card and one inside the processor
- [ ] The Intel driver takes about 30 seconds for a large game, the first time. Let the
      processor run the design meanwhile

## Done

- [x] 2026-12-27: Every GPU through Vulkan: AMD, Intel and NVIDIA
- [x] 2026-12-27: MCP server and skills for AI agents
- [x] 2026-12-27: Projects, boards from pin files, waveforms and one report with advice, in the
      window and on the command line
- [x] 2026-12-27: Old values that do not matter are not predicted any more
- [x] 2026-12-27: Warn about signals that nothing reads
