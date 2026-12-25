<p align="center"><img src="assets/logo.svg" width="160" alt="Tishtrya logo"></p>

# Tishtrya

<p align="center">
  <a href="#roadmap"><img src="https://img.shields.io/badge/status-under%20development-FFC24A" alt="Status: under development"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-35D6CF" alt="License: MIT"></a>
  <a href="#goals"><img src="https://img.shields.io/badge/topic-FPGA%20simulation-1F3BDB" alt="Topic: FPGA simulation"></a>
</p>

<p align="center">
  <a href="https://github.com/ghdl/ghdl"><img src="https://img.shields.io/badge/VHDL-GHDL-101B66" alt="VHDL"></a>
  <a href="https://github.com/YosysHQ/yosys"><img src="https://img.shields.io/badge/Yosys-synthesis-3F6FB5?logo=data:image%2Fpng;base64,iVBORw0KGgoAAAANSUhEUgAAABwAAAAcCAMAAABF0y%2BmAAAAJFBMVEUAAADaMo%2FZM5B5aa5JcLZOfLpsy9aLZ6pblMPPQpdincWXkLt%2B%2B3iLAAAAAXRSTlMAQObYZgAAAI1JREFUKM%2Bl0ksSAyEIBFA%2BiqO5%2F30TxyEKEjfpjYtXTWkJQA%2FCIRQo60m7ctLiJ%2BwwrUjeDKIdqog3jsHMWrRIWURKKSJXmvhYFcWh%2FyKeEBaU1kKkl2jS%2FpRaa%2Fc2XmIvpOXHkrcd8YTHsf2vf%2BMyOMCpEX41RNUFzWJYzH55F%2FS7eJcHZojCfYFm6w3ZTwevTZXdbQAAAABJRU5ErkJggg%3D%3D" alt="Yosys"></a>
  <a href="https://developer.nvidia.com/cuda-zone"><img src="https://img.shields.io/badge/CUDA-GPU%20engine-76B900?logo=nvidia&amp;logoColor=white" alt="CUDA"></a>
  <a href="https://isocpp.org"><img src="https://img.shields.io/badge/C%2B%2B-00599C?logo=cplusplus&amp;logoColor=white" alt="C++"></a>
  <a href="https://ziglang.org"><img src="https://img.shields.io/badge/Zig-F7A41D?logo=zig&amp;logoColor=white" alt="Zig"></a>
  <a href="https://www.python.org"><img src="https://img.shields.io/badge/Python-3776AB?logo=python&amp;logoColor=white" alt="Python"></a>
</p>

A GPU-accelerated virtual FPGA board: write VHDL, watch it run on virtual
hardware (VGA, audio, buttons), then check it against a real board.

**Status: under development.** The CPU engine runs VHDL designs and matches GHDL
clock by clock. The GPU engine, the virtual board window and the real board
check are not there yet.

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
| Synthesis: DSP and block RAM mapping, Verilog later | Yosys |
| Place and route for the real board | nextpnr, Project Trellis |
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
6. Faster synthesis in Yosys: use all CPU cores first, then the GPU

Related papers and their code are listed in
[doc/previous-work/list.md](doc/previous-work/list.md).

## Target board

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

## Installing the synthesis tools

GHDL reads the VHDL. [Yosys](https://github.com/YosysHQ/yosys) optimises the
netlist and finds multipliers and block RAMs. nextpnr and ecppack turn it into
a bitstream. Everything except your own GHDL build comes in one archive, the
[OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build).

1. Download and unpack it in a folder of your choice (Linux x64, about 680 MB):

   ```sh
   curl -L -C - -O https://github.com/YosysHQ/oss-cad-suite-build/releases/download/2026-12-24/oss-cad-suite-linux-x64-20261224.tgz
   tar xzf oss-cad-suite-linux-x64-20261224.tgz
   ```

2. Add it to the **end** of `PATH`, from the same folder, so that its GHDL does
   not replace yours:

   ```sh
   export PATH="$PATH:$PWD/oss-cad-suite/bin"      # bash, zsh
   set -gx PATH $PATH $PWD/oss-cad-suite/bin       # fish
   ```

3. Check it:

   ```sh
   yosys -V
   nextpnr-ecp5 --version
   which ghdl        # should be your own GHDL, if you built one
   ```

`ghdl --synth` stops on `abs()` of a run-time integer. The fix is not in
upstream GHDL yet, so designs that use it need a patched GHDL.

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

## Limits

The engine simulates digital behaviour cycle by cycle. It does not model
metastability, analog effects or timing closure; those need a real board and
timing tools.

## License

[MIT](LICENSE) © 2026 Alireza Sobhdoost
