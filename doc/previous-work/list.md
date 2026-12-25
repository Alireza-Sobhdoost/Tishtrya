# Previous work

Papers related to Tishtrya, checked on 2026-12-25. The PDFs are not in git; get
them from the links. Speeds are each paper's own claims, on different designs
and machines, so they cannot be compared with each other.

**None of these simulators documents VHDL as an input.** They take Verilog,
SystemVerilog or FIRRTL (the format Chisel compiles to). VHDL would have to go
through `ghdl --synth --out=verilog` first.

## Summary

| Work | Year | Runs on | Input | Multipliers | Code |
|---|---|---|---|---|---|
| [RTLflow](#rtlflow) | 2022 | GPU, many runs | Verilog | not checked | yes |
| [GATSPI](#gatspi) | 2022 | GPU | Verilog netlist | gates | not found |
| [GL0AM](#gl0am) | 2024 | GPU | Verilog netlist | gates | yes, partly |
| [GEM](#gem) | 2025 | GPU, one run | Verilog | split into gates | yes |
| [Toucan](#toucan) | 2026 | GPU, one run | FIRRTL, Verilog | **kept whole** | yes |
| [LUT netlist thesis](#lut-netlist-thesis) | 2026 | GPU, one run | Verilog | split into LUTs | link is dead |
| [GSIM](#gsim) | 2025 | CPU | FIRRTL | not checked | yes |
| [ARMOR](#armor) | 2026 | CPU | FIRRTL | not checked | yes |
| [RTeAAL Sim](#rteaal-sim) | 2026 | CPU | FIRRTL | not checked | yes |
| [Manticore](#manticore) | 2023 | Custom processor on FPGA | Verilog | not checked | yes |
| [Parendi](#parendi) | 2024 | Graphcore IPU | Verilog | not checked | yes |
| [CCSS](#ccss) | 2025 | Custom chip design | via Yosys | split into LUTs | not found |
| [WaferSim](#wafersim) | 2026 | Cerebras WSE-2 | SystemVerilog | not checked | not found |
| [FoldSim](#foldsim) | 2026 | FPGA | SystemVerilog | FPGA DSPs | yes |

## GPU simulators

### RTLflow

*From RTL to CUDA: A GPU Acceleration Flow for RTL Simulation with Batch
Stimulus*, ICPP 2022. [PDF](https://tsung-wei-huang.github.io/papers/icpp22-rtlflow.pdf)

- **Idea:** turn the design into CUDA code and run thousands of tests at once.
- **Result:** 40x on one A6000 against an 80-thread CPU, on NVDLA with 65,536
  tests.
- **Code:** <https://github.com/dian-lun-lin/RTLflow>, built on Verilator.
- **For us:** the model for the "many runs at once" mode.

### GATSPI

*GPU Accelerated Gate-Level Simulation for Power Improvement*, DAC 2022.
[PDF](https://arxiv.org/pdf/2203.06117)

- **Idea:** replay known register values through the gates, with delays, to
  estimate power.
- **Result:** up to 1668x on one GPU against one CPU core of a commercial tool.
- **Code:** no public repository found.
- **For us:** limited use. It needs the register values from an earlier run.

### GL0AM

*GPU Logic Simulation Using 0-Delay and Re-simulation Acceleration Method*,
ICCAD 2024. [Page](https://research.nvidia.com/publication/2024-06_gl0am-gpu-accelerated-gate-level-logic-simulator)
(no free PDF found, so this entry comes from its README)

- **Idea:** gate-level simulation with four logic values and real delays.
- **Code:** <https://github.com/NVlabs/GL0AM>. The authors used proprietary
  tools to prepare the netlists, so part of the flow is missing.

### GEM

*GPU-Accelerated Emulator-Inspired RTL Simulation*, DAC 2025.
[PDF](https://d1qx31qr3h6wln.cloudfront.net/publications/GEM.pdf)

- **Idea:** turn the design into AND/NOT gates and run them on a virtual
  processor made for GPUs.
- **Result:** on average 5.98x faster than Verilator with 8 threads.
- **Limits:** multipliers are split into gates; native arithmetic is listed as
  future work. No four-state values and one GPU only.
- **Code:** <https://github.com/NVlabs/GEM> (Rust and CUDA, Apache-2.0). An
  active successor, [Jacquard](https://github.com/gpu-eda/Jacquard), adds AMD
  and Apple GPUs, X values and SystemVerilog.

### Toucan

Chapter 5 of *High-Performance RTL Simulation*, Haoyuan Wang, PhD thesis,
UC Santa Cruz, March 2026. [Page](https://escholarship.org/uc/item/5gs863q7)

- **Idea:** keep wide add, subtract, multiply and compare whole and run them on
  the GPU's own integer units. Everything else becomes 4-bit lookups.
- **Result:** up to 4.73x faster than GEM on an 8-core processor, but slower
  than GEM on small designs. About 10,000 cycles per second for one run.
- **Limits:** keeps multiplies whole, but does not model FPGA DSP blocks.
- **Code:** <https://github.com/ucsc-vama/toucan> (C++, BSD-3-Clause), with a
  separate [GPU runtime](https://github.com/ucsc-vama/toucanGPURT).
- **For us:** the closest work to our engine. Read this one first.

### LUT netlist thesis

*GPU-Accelerated RTL Simulation via Synthesis-Driven Netlist Simplification*,
Krishna Dhulipala, thesis, UC Santa Barbara, March 2026.
[Page](https://escholarship.org/uc/item/8f35q20h)

- **Idea:** let Yosys merge the gates into LUTs of up to 8 inputs, then simulate
  those level by level. Registers keep an old and a new value.
- **Result:** 3.9x to 19.6x over its own gate-level version on designs heavy in
  combinational logic.
- **Limits:** no systematic check against a reference simulator, no whole
  multipliers or memories, little or no gain on designs with many registers.
- **Code:** the thesis names <https://github.com/kdhulipala-wq/rtl_sim>, which
  returned "not found" when checked.

## CPU simulators

### GSIM

*Accelerating RTL Simulation for Large-Scale Designs*, 2025.
[PDF](https://arxiv.org/pdf/2508.02236)

- **Idea:** skip every part of the design whose inputs did not change.
- **Result:** against Verilator, 7.34x booting Linux on XiangShan and 19.94x
  running CoreMark on Rocket.
- **Code:** <https://github.com/OpenXiangShan/gsim> (C++).
- **For us:** ideas for the CPU engine.

### ARMOR

*Accelerating RTL Simulation by Mitigating the Front-End Bottleneck Using Node
Compression*, 2026. [PDF](https://arxiv.org/pdf/2608.08462)

- **Idea:** pack many similar small operations into one CPU instruction
  sequence.
- **Result:** 1.6x on processors and 2.7x on AI accelerators over the best
  existing simulators.
- **Code:** <https://github.com/jptang99-star/ARMOR>, built on ESSENT.

### RTeAAL Sim

*Using Tensor Algebra to Represent and Accelerate RTL Simulation*, ASPLOS 2026.
[PDF](https://arxiv.org/pdf/2601.18140)

- **Idea:** store the design as data (sparse tensors) instead of compiling it
  into a huge program.
- **Result:** speed competitive with Verilator, with much less compile work.
- **Code:** <https://github.com/TAC-UCB/RTeAAL-Sim>.
- **For us:** fast start-up matters for an interactive tool.

## Special hardware

### Manticore

*Hardware-Accelerated RTL Simulation with Static Bulk-Synchronous Parallelism*,
ASPLOS 2024 (arXiv 2023). [PDF](https://arxiv.org/pdf/2301.09413)

- **Idea:** a 225-core processor built for simulation, scheduled entirely by the
  compiler.
- **Result:** beats a state-of-the-art CPU simulator in 8 of 9 benchmarks.
- **Code:** <https://github.com/ManticoreRTL>.

### Parendi

*Thousand-Way Parallel RTL Simulation*, 2024. [PDF](https://arxiv.org/pdf/2403.04714)

- **Idea:** spread the design over up to 5888 Graphcore IPU cores.
- **Result:** up to 4x faster than large x64 multicore systems.
- **Code:** <https://github.com/epfl-vlsc/parendi> (LGPL-3.0).

### CCSS

*Hardware-Accelerated RTL Simulation with Fast Combinational Logic Computing and
Sequential Logic Synchronization*, 2025. [PDF](https://arxiv.org/pdf/2507.08406v1)

- **Idea:** a many-core chip design that evaluates LUTs directly.
- **Result:** up to 12.9x over multi-core simulators.
- **Code:** none found.
- **For us:** it reports that GPU simulators can be up to 10x slower than CPU
  tools for one long run.

### WaferSim

*Exploiting Wafer-Scale Spatial Architectures for Massively Parallel RTL
Simulation*, DATE 2027. [PDF](https://arxiv.org/pdf/2612.14096)

- **Idea:** one core per register, on a chip with 850,000 cores.
- **Result:** up to 18.5x over Verilator.
- **Code:** none found.

### FoldSim

*Scaling Cycle-Exact RTL Simulation with Hierarchical Folding and Static
Scheduling*, 2026. [PDF](https://arxiv.org/pdf/2611.26472)

- **Idea:** build repeated blocks once on an FPGA and take turns using them.
- **Result:** a 4,096-core system on one FPGA, with about 200x fewer LUTs.
- **Code:** <https://github.com/orcaslab/foldsim>.

## Faster synthesis

These speed up the step before simulation. They work on gate-level logic, so
they do not depend on VHDL or Verilog.

### GPU logic optimisation

*Rethinking AIG Resynthesis in Parallel*, DAC 2023.
[PDF](https://tefantasy.github.io/docs/dac23_gpu_logic_resyn.pdf)

- **Result:** 45.9x on average over ABC (the optimiser Yosys uses) for the
  `resyn2` sequence on large circuits.
- **Code:** <https://github.com/cuhk-eda/CULS> (C++ and CUDA, BSD-3-Clause). It
  can be built as a patch for ABC.

### FineMap

*A Fine-grained GPU-parallel LUT Mapping Engine*, ASP-DAC 2024.
[PDF](https://tefantasy.github.io/docs/aspdac24_gpu_lutmap.pdf)

- **Result:** LUT mapping 128.7x faster than ABC on large circuits.
- **Code:** not public. The CULS team offers a binary by email on request.

### Yosys

- Runs ABC in parallel since 0.58 and `opt_merge` since 0.61, according to its
  [changelog](https://github.com/YosysHQ/yosys/blob/main/CHANGELOG). Many other
  steps still use one thread.
