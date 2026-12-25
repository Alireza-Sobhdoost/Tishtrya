# Codebase

What every code file does and how the files work together. Keep this up to
date: when a code file is added, removed or changes its job, change this too.

So far there is the netlist loader with its report (Phase 1) and the benchmark
(Phase 0). The engine and the app do not exist yet.

```
Tishtrya/
├── README.md             what Tishtrya is, setup, roadmap
├── CLAUDE.md             rules for working in this repository
├── assets/               logos
├── build.zig             builds and tests src/
├── src/                  Phase 1: the tishtrya program
│   ├── main.zig          command line and report
│   ├── netlist.zig       loads and checks a netlist
│   └── analysis.zig      splits a design for CPU and GPU
├── scripts/
│   └── netlist.sh        VHDL to netlist
├── tests/
│   ├── run.sh            all tests
│   ├── netlist_tb.v      drives a netlist in Icarus Verilog
│   └── expected/         the report expected for each design
├── doc/
│   ├── codebase.md       this file
│   ├── hybrid-mapping.md ideas for dividing work between CPU and GPU
│   └── previous-work/    related papers and projects
└── bench/                Phase 0: the speed to beat
    ├── README.md         results
    ├── run.sh            GHDL against Verilator
    ├── run_gpu.sh        CPU against GPU
    ├── tb.vhd            drives a design in GHDL
    ├── sim.zig           drives a design in Verilator
    ├── verilator_glue.cpp
    ├── designs/          six small VHDL designs
    ├── gpu/              CPU and GPU models of two of them
    └── build/            generated, not in git
```

## The `tishtrya` program: from VHDL to a report

```
   FILE.vhd ...
       │
       │   scripts/netlist.sh  (ghdl --synth, then yosys)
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
       │   src/main.zig
       ▼
     report
```

| File | Language | What it does |
| --- | --- | --- |
| `scripts/netlist.sh` | Bash | Runs GHDL and Yosys. Keeps every DSP multiply and memory as one cell |
| `src/netlist.zig` | Zig | Loads the netlist. Refuses unknown cells, wrong widths, and nets with no driver or two |
| `src/analysis.zig` | Zig | Puts the steps in order, divides them in two parts and measures each part |
| `src/main.zig` | Zig | Command line; prints the report |
| `build.zig` | Zig | Build instructions |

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

### `tests/run.sh`

For every design in `bench/designs`:

```
 VHDL ──► netlist.json ──► Verilog ──► Icarus ──┐
   │            │                               ├─► equal on every clock?
   ├────────────┼──────────► GHDL ──────────────┘
                └──► tishtrya report ──► equal to tests/expected/?
```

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
