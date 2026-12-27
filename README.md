<p align="center"><img src="assets/logo.svg" width="160" alt="Tishtrya logo"></p>

# Tishtrya

<p align="center">
  <a href="#roadmap"><img src="https://img.shields.io/badge/status-under%20development-FFC24A" alt="Status: under development"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-35D6CF" alt="License: Apache 2.0"></a>
  <a href="#goals"><img src="https://img.shields.io/badge/topic-FPGA%20simulation-1F3BDB" alt="Topic: FPGA simulation"></a>
</p>

<p align="center">
  <a href="https://github.com/ghdl/ghdl"><img src="https://img.shields.io/badge/VHDL-GHDL-101B66" alt="VHDL"></a>
  <a href="https://github.com/YosysHQ/yosys"><img src="https://img.shields.io/badge/Yosys-synthesis-3F6FB5?logo=data:image%2Fpng;base64,iVBORw0KGgoAAAANSUhEUgAAABwAAAAcCAMAAABF0y%2BmAAAAJFBMVEUAAADaMo%2FZM5B5aa5JcLZOfLpsy9aLZ6pblMPPQpdincWXkLt%2B%2B3iLAAAAAXRSTlMAQObYZgAAAI1JREFUKM%2Bl0ksSAyEIBFA%2BiqO5%2F30TxyEKEjfpjYtXTWkJQA%2FCIRQo60m7ctLiJ%2BwwrUjeDKIdqog3jsHMWrRIWURKKSJXmvhYFcWh%2FyKeEBaU1kKkl2jS%2FpRaa%2Fc2XmIvpOXHkrcd8YTHsf2vf%2BMyOMCpEX41RNUFzWJYzH55F%2FS7eJcHZojCfYFm6w3ZTwevTZXdbQAAAABJRU5ErkJggg%3D%3D" alt="Yosys"></a>
  <a href="https://www.vulkan.org"><img src="https://img.shields.io/badge/Vulkan-GPU%20engine-A41E22?logo=vulkan&amp;logoColor=white" alt="Vulkan"></a>
  <a href="https://developer.nvidia.com/cuda-zone"><img src="https://img.shields.io/badge/CUDA-GPU%20engine-76B900?logo=nvidia&amp;logoColor=white" alt="CUDA"></a>
  <a href="https://isocpp.org"><img src="https://img.shields.io/badge/C%2B%2B-00599C?logo=cplusplus&amp;logoColor=white" alt="C++"></a>
  <a href="https://ziglang.org"><img src="https://img.shields.io/badge/Zig-F7A41D?logo=zig&amp;logoColor=white" alt="Zig"></a>
</p>

A GPU-accelerated virtual FPGA board: write VHDL, watch it run on virtual
hardware (VGA, audio, buttons), then check it against a real board.

**Status: under development.** Open your VHDL files and play with them on a virtual
board, in a window or from the command line, or let an AI agent do it. Every clock is the same as in GHDL. Large
games run at the speed of the real board on a graphics card. The check against a real board
is not there yet.

[**How to use it**](doc/usage.md): make a project, or open your own VHDL.

## Why Tishtrya exists

**A project without a board.** My friend Ashkan and I were building
[Butterfly-Escape](https://github.com/Ohtears/Butterfly-Escape-VHDL), a game in VHDL. We
lived in different cities, and I had the only board. Then the internet in Iran was cut off.
We could not even hold a video call. We sent code and photos of the monitor to each other
over the messengers and sites that still worked, such as Bale and Quera. Every small change
meant waiting for a photo. Ashkan tried to write a program that draws the VGA picture of
the code. It ran into many problems and was too slow to use. That program is where the
idea of Tishtrya comes from: nobody should need the board, or the internet, to see what
their hardware does.

**A closed world.** FPGA boards are expensive, and most of the tools for them are closed.
What happens between your code and the chip is hard to see and hard to learn. I believe
this is one reason why hardware design does not have the open community that software has.
Open projects such as GHDL and Yosys are changing that, and Tishtrya wants to help.

**Code that is more than "it works on my board".** More and more code is written quickly,
with AI. It may work on one Spartan or Cyclone and still be messy. Tishtrya runs the design
after real synthesis and says what is wrong with it: latches, logic that feeds itself,
signals that nobody reads, parts that never run. A design that is clean here should be
easier to move to any board. That is the goal; the comparison with real boards is still to
come.

These are the first versions. There is enough here to use, and much left to do.

*Alireza Sobhdoost*

## Name

Tishtrya (تیشتر) is the yazata of the star Sirius in the Avesta. He loses his
first battle against the drought demon for lack of worship, then wins once he
is honoured, and the rains return.

## Download

Files for each version are on the
[releases page](https://github.com/Alireza-Sobhdoost/Tishtrya/releases). The window and the
command line are separate; each works without the other, and together they share one board.

| System | Window | Command line |
|---|---|---|
| Debian, Ubuntu (x86-64, ARM) | `tishtrya-window_*.deb` | `tishtrya_*.deb` |
| Other Linux, glibc 2.31 or later (x86-64, ARM) | `*.AppImage` | `*-linux-*.tar.gz` |
| **Windows 10 or later (x86-64)** | **`tishtrya-*-setup.exe`**: installs both, and all they need | |
| The same, if you have GHDL, Yosys and Zig | `tishtrya-*-setup-light.exe`: a few MB | |
| Windows without installing (x86-64, ARM) | `tishtrya-window-*.zip` | `tishtrya-*-windows-*.zip` |
| macOS 15 or later (Apple, Intel) | `tishtrya-window-*.zip` | `tishtrya-*-macos-*.tar.gz` |

The large installer for Windows brings GHDL, Yosys and Zig, needs no administrator and leaves
versions that you already have alone. All other files also need these programs:

| Program | For |
|---|---|
| GHDL and Yosys | reading VHDL, see [below](#installing-the-synthesis-tools) |
| [Zig 0.16](https://ziglang.org/download/) | full speed on the processor. Without it everything works, but slowly |

A graphics card is used through Vulkan, which comes with its normal driver. Nothing else is
needed: no CUDA, no C compiler, no tools of an FPGA maker.

The programs are not signed by Apple or Microsoft, so Windows and macOS warn at the first
start. Linux is what we use every day; Windows, macOS and ARM are only tested automatically.

**For AI agents**, after installing it, in Claude Code:

```
/plugin install tishtrya --marketplace Alireza-Sobhdoost/Tishtrya
```

That brings the MCP server and the skills. [Codex, opencode and others](doc/usage.md#5-ai-agents)
need one command each.

## Goals

- Make writing and debugging VHDL a better experience.
- Grow an open community in a field dominated by closed tools.
- Let AI agents observe everything a person can: signals, frames, audio, UI.

## The guinea pig

[Butterfly-Escape](https://github.com/Ohtears/Butterfly-Escape-VHDL) is the test
subject of this project: a complete game in VHDL with a VGA screen, made for the
Terasic DE0-CV board. New features are tried on it, and most speeds in the docs
are measured with it. Tishtrya itself is general and contains nothing made only
for this game.

## Planned stack

| Part | Technology |
|---|---|
| VHDL frontend and CPU reference | GHDL |
| Synthesis: DSP and block RAM mapping, Verilog later | Yosys |
| Place and route for the real board | nextpnr, Project Trellis |
| Core, CLI, CPU engine, peripheral models | Zig |
| GPU engine | Vulkan with SPIR-V for every GPU; CUDA for NVIDIA |
| GUI | Zig, with SDL3 and DVUI |
| Tests | Zig and shell scripts, checked against GHDL and Icarus Verilog |

C++ is used only where another tool forces it.

The GUI and agents use the same commands.

## Roadmap

| Phase | Result | State |
|---|---|---|
| 0 | Benchmark: the speeds to beat | done |
| 1 | Netlist loader and CPU/GPU split report | done |
| 2 | CPU engine that matches GHDL on every clock | done |
| 3 | First live view: screen, buttons, interface for agents | done |
| 4 | GPU engine | nearly done: runs live in the window at the speed of the board |
| 5 | Comparison with a real FPGA board | waits for a board |
| 6 | Full app: projects, boards, waveforms, a window and a command line for the same board; MCP and skills for AI agents | done |
| | Downloads for Linux, Windows and macOS, made and tested automatically | ready for the first release |
| 7 | AMD and integrated GPUs | done; tested on NVIDIA and Intel, not yet on AMD hardware |
| 8 | Faster synthesis: all CPU cores first, then the GPU | |

The plan and the reasons behind it are in [doc/roadmap.md](doc/roadmap.md).
Smaller ideas and open problems are in [TODO.md](TODO.md).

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

GHDL reads the VHDL. [Yosys](https://github.com/YosysHQ/yosys) turns it into the netlist
that Tishtrya runs. nextpnr and ecppack, for a real board, come with it.

**Linux (x86-64) and Macs with an Apple processor:** all of them are in one archive, the
[OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build/releases). Take the version of
2026-12-27 or later. Linux, about 650 MB:

```sh
curl -L -C - -O https://github.com/YosysHQ/oss-cad-suite-build/releases/download/2026-12-27/oss-cad-suite-linux-x64-20261227.tgz
tar xzf oss-cad-suite-linux-x64-20261227.tgz
```

**Windows:** the installer brings them. For the `.zip` files, GHDL is not in that archive, so
there are two:

1. `oss-cad-suite-windows-x64-....tgz` from the same page. Unpack it.
2. `ghdl-mcode-...-ucrt64.zip` from [GHDL's newest build](https://github.com/ghdl/ghdl/releases/tag/nightly).
   Unpack it in a folder of its own.

**Linux on ARM and Macs with an Intel processor:** GHDL has to be
[built](https://ghdl.github.io/ghdl/development/building/index.html); it is not in an archive.

Then tell Tishtrya where they are. In the window: Settings. Or on the command line, once:

```sh
tishtrya settings --ghdl FOLDER --yosys FOLDER --zig FOLDER
tishtrya tools          # shows what it found
```

Programs that are on `PATH` are found without this.

GHDL before 2026-12-25 stops on `abs()` of a signal
([our fix](https://github.com/ghdl/ghdl/pull/3571)), and before 2026-12-27 on `x**2`
([our fix](https://github.com/ghdl/ghdl/pull/3594)). Other designs work with older ones.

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

## Citing

Use the button "Cite this repository" on GitHub, or [CITATION.cff](CITATION.cff).

## License

[Apache License 2.0](LICENSE) © 2026 Alireza Sobhdoost

- Pass on the [NOTICE](NOTICE) file with every copy, also of a changed version.
- The name Tishtrya and the logo are not part of the licence:
  [what you may do with them](TRADEMARK.md).
- What you send to this repository comes under the same licence, as its section 5 says.
- [Licences of everything that Tishtrya uses](doc/licenses.md)
