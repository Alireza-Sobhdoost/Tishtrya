<p align="center"><img src="assets/logo.svg" width="160" alt="Tishtrya logo"></p>

# Tishtrya

<p align="center">
  <a href="#roadmap"><img src="https://img.shields.io/badge/status-planning-FFC24A" alt="Status: planning"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-35D6CF" alt="License: MIT"></a>
  <a href="#goals"><img src="https://img.shields.io/badge/topic-FPGA%20simulation-1F3BDB" alt="Topic: FPGA simulation"></a>
</p>

<p align="center">
  <a href="https://github.com/ghdl/ghdl"><img src="https://img.shields.io/badge/VHDL-GHDL-101B66" alt="VHDL"></a>
  <a href="https://developer.nvidia.com/cuda-zone"><img src="https://img.shields.io/badge/CUDA-GPU%20engine-76B900?logo=nvidia&amp;logoColor=white" alt="CUDA"></a>
  <a href="https://isocpp.org"><img src="https://img.shields.io/badge/C%2B%2B-00599C?logo=cplusplus&amp;logoColor=white" alt="C++"></a>
  <a href="https://ziglang.org"><img src="https://img.shields.io/badge/Zig-F7A41D?logo=zig&amp;logoColor=white" alt="Zig"></a>
  <a href="https://www.python.org"><img src="https://img.shields.io/badge/Python-3776AB?logo=python&amp;logoColor=white" alt="Python"></a>
</p>

A GPU-accelerated virtual FPGA board: write VHDL, watch it run on virtual
hardware (VGA, audio, buttons), then check it against a real board.

**Status: planning. There is no working code here yet.**

## Name

Tishtrya (تیشتر) is the yazata of the star Sirius in the Avesta. He loses his
first battle against the drought demon for lack of worship, then wins once he
is honoured, and the rains return.

## Goals

- Make writing and debugging VHDL a better experience.
- Grow an open community in a field dominated by closed tools.
- Let AI agents observe everything a person can: signals, frames, audio, UI.

## Planned stack

| Part | Technology |
|---|---|
| VHDL frontend and CPU reference | GHDL |
| Verilog frontend (later) | Yosys |
| GPU engine | CUDA / C++, behind a backend interface |
| Core, CLI, peripheral models | Zig |
| GUI | Zig, with C++ as the fallback |
| Golden models and test scripts | Python |

The GUI and agents are meant to use the same structured event interface.

## Roadmap

1. Peripheral protocol and board file (one description for virtual and real pins)
2. Audio source, audio probe and button player, alongside the VGA probe
3. CPU cycle engine on the `ghdl --synth` netlist, checked against GHDL
4. GPU port of that engine
5. Bit-exact comparison with a real FPGA board

## Limits

The engine simulates digital behaviour cycle by cycle. It does not model
metastability, analog effects or timing closure; those need a real board and
timing tools.

## License

[MIT](LICENSE) © 2026 Alireza Sobhdoost
