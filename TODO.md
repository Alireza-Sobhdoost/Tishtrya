# To do

Small ideas and open problems. The big steps and their order are in
[doc/roadmap.md](doc/roadmap.md#next-steps). Write down new ideas here in one line, and
move them to **Done** with the date.

## Speed

- [ ] **Pac-Man on many threads and on a GPU.** One core runs 3.8 million clocks/s, 16 threads
      2.9 and an RTX 4060 with CUDA 2.8: predicting costs more than running. Its registers
      depend on each other in one large ring, so no formulas are found for all of them
- [ ] The first presses of Butterfly-Escape stand still for up to 90 ms (goal: 33 ms), those
      of the ball game for up to 44 ms
- [ ] A press shows after 100 ms. 70 ms works on a fast computer: choose it by measuring
- [ ] Divide the pieces between CPU and GPU by measured speed

## Warnings and advice

- [ ] A `rising_edge` inside another one: GHDL makes it a constant 0 without a word
- [ ] An estimate of the power, from how often signals change

## Window

- [ ] Play a recording. Today only `serve` can, and it shows nothing
- [ ] A board that was made before a better guess existed keeps its old levels and speed (the
      side of the first digit is repaired): make it again if nobody changed it by hand
- [ ] Draw the board as it really looks
- [ ] Digits that share their wires show late in large designs: `look` runs up to 1/50
      second of the board ahead

- [ ] The message about changed files: one of four sketches will be chosen

## Tests

- [ ] An automatic test that hits a ball in Butterfly-Escape
- [ ] Compare with a real board (waits for hardware)
- [ ] Once, on GitHub (2026-12-28), the test `load` crashed inside `libvulkan_lvp.so`, the graphics
      driver that calculates on the processor, after a right result. 697 runs with the same driver
      here were fine. If it comes again: get the core dump

## Releases

- [ ] One button that downloads GHDL, Yosys and Zig on Linux and macOS, as the installer for
      Windows does. Three separate programs are too many for a new user
- [ ] Windows: the ready GHDL there is from 2026-12-17 and cannot read `abs()` of a signal
- [ ] First release: push a tag `v0.1.0`, read the draft, publish it
- [ ] A DOI for papers: make the repository public, switch it on at
      [zenodo.org](https://zenodo.org/account/settings/github/), then publish a release
- [ ] Sign the programs for Windows and macOS (costs money every year)
- [ ] `.rpm`
- [ ] Take a newer OSS CAD Suite in `.github/actions/tools`, so that `x**2` is tested there

## GPUs

- [ ] A processor with a cache: predicting takes nearly all the time in gpu mode, so 18 threads
      of the processor are faster (4.3 against 2.5 million clocks/s, the board has 25)
- [ ] Run it on real AMD hardware: a card and one inside the processor
- [ ] The Intel driver takes about 30 seconds for a large game, the first time, and more than
      4 minutes for Pac-Man. Let the processor run the design meanwhile

## Done

- [x] 2026-12-29: Signals of every part for the waves, with colours, and a search with regular
      expressions
- [x] 2026-12-28: A 16-bit pipelined processor with a data cache runs the same as in GHDL, in
      every mode
- [x] 2026-12-28: Files that the VHDL reads may lie in a folder above it, and a change is noticed
- [x] 2026-12-28: The installer for Windows, tested on a real Windows 10
- [x] 2026-12-27: Downloads for every system, made and tested by GitHub Actions
- [x] 2026-12-27: Reading VHDL needs no Bash any more, so it can work on Windows
- [x] 2026-12-27: The first presses of a game: gaps of 65 to 91 ms instead of 226 to 459
- [x] 2026-12-27: Open a folder and choose the top entity, reload, and see which files changed
- [x] 2026-12-27: Work for nothing: logic sleeps while a simple condition is false. Pac-Man on
      one core: 0.34 to 3.8 million clocks/s
- [x] 2026-12-27: Every GPU through Vulkan: AMD, Intel and NVIDIA
- [x] 2026-12-27: MCP server and skills for AI agents
- [x] 2026-12-27: Projects, boards from pin files, waveforms and one report with advice, in the
      window and on the command line
- [x] 2026-12-27: Old values that do not matter are not predicted any more
- [x] 2026-12-27: Warn about signals that nothing reads
