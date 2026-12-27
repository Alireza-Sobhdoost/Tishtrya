# To do

Small ideas and open problems. The big steps and their order are in
[doc/roadmap.md](doc/roadmap.md#next-steps). Write down new ideas here in one line, and
move them to **Done** with the date.

## Speed

- [ ] **Work for nothing.** A maze game makes its maze once, but its random number changes
      in every clock, and all the logic of the generator follows it: 2400 steps per clock,
      0.3 to 0.5 M clocks/s instead of 50 M
- [ ] The very first press after the first start can make a short standstill. In the ball
      game of the 24 MHz board, the speed falls for a moment in the first seconds of play
- [ ] A press shows after 3 pictures; the goal is 2
- [ ] Divide the pieces between CPU and GPU by measured speed

## Warnings and advice

- [ ] A `rising_edge` inside another one: GHDL makes it a constant 0 without a word
- [ ] One report after each change: warnings, size, depth, wasted work
- [ ] An estimate of the power, from how often signals change

## Window

- [ ] Play a recording. Today only `serve` can, and it shows nothing
- [ ] Import a pin file
- [ ] Waveforms of chosen signals
- [ ] Digits that share their wires show late in large designs: `look` runs up to 1/50
      second of the board ahead

## Agents

- [ ] MCP on top of the commands of `serve`

## Tests

- [ ] An automatic test that hits a ball in Butterfly-Escape
- [ ] Compare with a real board (waits for hardware)

## Done

- [x] 2026-12-27: Old values that do not matter are not predicted any more
- [x] 2026-12-27: Warn about signals that nothing reads
