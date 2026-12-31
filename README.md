<p align="center"><img src="assets/logo.svg" width="140" alt="Tishtrya logo"></p>

<h1 align="center">Tishtrya</h1>

<p align="center">
  <b>A virtual FPGA board.</b> Write VHDL and play with it at once, without hardware.<br>
  For you in a window, for scripts on the command line, and for AI agents over MCP.
</p>

<p align="center">
  <a href="#status"><img src="https://img.shields.io/badge/status-beta-FFC24A" alt="Status: beta"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-35D6CF" alt="License: Apache 2.0"></a>
  <a href="#download"><img src="https://img.shields.io/badge/runs%20on-Linux%20%7C%20Windows%20%7C%20macOS-1F3BDB" alt="Runs on Linux, Windows and macOS"></a>
  <a href="#ai-agents-mcp"><img src="https://img.shields.io/badge/AI%20agents-MCP-8A63D2" alt="AI agents: MCP"></a>
</p>

<p align="center">
  <a href="https://github.com/ghdl/ghdl"><img src="https://img.shields.io/badge/VHDL-GHDL-101B66" alt="VHDL"></a>
  <a href="https://github.com/YosysHQ/yosys"><img src="https://img.shields.io/badge/Yosys-synthesis-3F6FB5?logo=data:image%2Fpng;base64,iVBORw0KGgoAAAANSUhEUgAAABwAAAAcCAMAAABF0y%2BmAAAAJFBMVEUAAADaMo%2FZM5B5aa5JcLZOfLpsy9aLZ6pblMPPQpdincWXkLt%2B%2B3iLAAAAAXRSTlMAQObYZgAAAI1JREFUKM%2Bl0ksSAyEIBFA%2BiqO5%2F30TxyEKEjfpjYtXTWkJQA%2FCIRQo60m7ctLiJ%2BwwrUjeDKIdqog3jsHMWrRIWURKKSJXmvhYFcWh%2FyKeEBaU1kKkl2jS%2FpRaa%2Fc2XmIvpOXHkrcd8YTHsf2vf%2BMyOMCpEX41RNUFzWJYzH55F%2FS7eJcHZojCfYFm6w3ZTwevTZXdbQAAAABJRU5ErkJggg%3D%3D" alt="Yosys"></a>
  <a href="https://www.vulkan.org"><img src="https://img.shields.io/badge/Vulkan-GPU%20engine-A41E22?logo=vulkan&amp;logoColor=white" alt="Vulkan"></a>
  <a href="https://developer.nvidia.com/cuda-zone"><img src="https://img.shields.io/badge/CUDA-GPU%20engine-76B900?logo=nvidia&amp;logoColor=white" alt="CUDA"></a>
  <a href="https://ziglang.org"><img src="https://img.shields.io/badge/Zig-F7A41D?logo=zig&amp;logoColor=white" alt="Zig"></a>
</p>

<p align="center">
  <a href="#download">Download</a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="#ai-agents-mcp">AI agents</a> ·
  <a href="doc/usage.md">User guide</a> ·
  <a href="#roadmap">Roadmap</a>
</p>

![Butterfly-Escape, a game in VHDL, in the window of Tishtrya: the screen, digits, lights and buttons of the board, and below them signals from inside the design as coloured waves](assets/window.png)

## What it does

- **A whole board on your screen**: VGA picture, buttons, switches, lights and seven-segment
  digits. It comes with the Terasic DE0-CV, and makes other boards from the pin file of your
  project (Quartus, Vivado, ISE, Lattice, iCE40).
- **Exact**: your design runs after real synthesis. The tests compare it with GHDL on every
  clock.
- **Fast**: it runs on all processor cores or on a graphics card (NVIDIA, AMD, Intel).
  Butterfly-Escape, the game in the picture, runs at the 50 MHz of its board on an RTX 4060
  Laptop. [Not every design does](#limits).
- **Nothing is hidden**: stop at any clock, go back in time, and see any signal of any entity
  as a wave. Find signals with regular expressions.
- **Memory**: inspect synthesized RAM and ROM as a grid of hex words, jump to an address,
  or rewind to check a write. Try the [memory debugger sample](tests/memory-debug/README.md).
- **Advice**: latches, logic that feeds itself, signals that nobody reads and parts that
  never run, with file and line.
- **One board for everybody**: the window, the command line and an AI agent use the same
  board at the same time. You see live what the agent does.

## Status

**Beta.** Everything above works, and is tested automatically on Linux, Windows and macOS.
Commands and files may still change before version 1.0. Not there yet: sound, and the
comparison with a real board. AMD graphics cards are supported, but not tested on real ones.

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

**Updates**: the window looks once a day for a newer version and says so at the top; it installs
nothing until you click **Update**. In a terminal it is `tishtrya update`. Both replace the
window and the command line. [More about it](doc/usage.md#get-a-newer-version). Versions before
0.1.3 cannot do this yet: download the new one once.

## Quick start

1. Install Tishtrya and, if your download does not bring them, the
   [synthesis tools](#installing-the-synthesis-tools).
2. Start the window, and choose **New project**. It has a small design that already works.
   Or open the folder with your own VHDL:

   ```sh
   tishtrya-window my-game/
   ```

3. Press the buttons with the mouse or the number keys. `Space` stops the board, and
   `Ctrl+2` shows the waves.

The same board from a terminal:

```sh
tishtrya press KEY1 --for 200ms          # press a button
tishtrya until lives=0 --within 5s       # run until something happens
tishtrya waves lives --before 40         # what happened before that?
tishtrya picture screen.png              # save the screen
```

Everything else is in the [user guide](doc/usage.md).

## AI agents (MCP)

With Tishtrya, an AI agent can write VHDL, build it, press the buttons, look at the screen and
read every signal. So it can test its own hardware instead of guessing.

**1. Install Tishtrya** as [above](#download). The agent starts the command `tishtrya`, so it
must be on your `PATH`. The `.deb` and the installer for Windows do that. To check it:

```sh
tishtrya tools
```

**2. Connect your agent.**

*Claude Code*: type this in it. It brings the MCP server and the skills.

```
/plugin install tishtrya --marketplace Alireza-Sobhdoost/Tishtrya
```

*Codex* and *opencode*, in a terminal:

```sh
codex mcp add tishtrya -- tishtrya mcp
opencode mcp add tishtrya -- tishtrya mcp
tishtrya skills                              # teaches agents how to use it, once
```

*Any other program with MCP* needs the command `tishtrya` with the argument `mcp`. Many of
them take it in this form:

```json
{
  "mcpServers": {
    "tishtrya": { "command": "tishtrya", "args": ["mcp"] }
  }
}
```

**3. Ask for something**, and watch it in the window:

> Make a game where I catch falling stars, and test it.

| Tool | What the agent does with it |
|---|---|
| `new_project`, `open`, `build` | Starts, and builds again. Mistakes come with file and line |
| `run`, `press` | Runs an exact time or until something happens, and uses the buttons |
| `picture`, `state` | Sees the screen, the window, lights and digits |
| `signals`, `waves` | Finds and reads signals, also at the clocks before |
| `advice` | Finds waste and probable mistakes |
| `commands` | Everything else on the command line |
| `update` | Looks for a newer Tishtrya, and installs it if you agree |

To let agents only look and not press: `tishtrya settings --agent look`. More is in the
[guide for agents](doc/usage.md#5-ai-agents).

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

## Limits

- The engine simulates digital behaviour clock by clock. It does not model metastability,
  analog effects or timing closure. Those need a real board and timing tools.
- A design that calculates something new in every clock, like some processors and Pac-Man,
  runs slower than its real board. The window then shows slow motion and the real speed; it
  never leaves out a clock.
- Only VHDL can be opened today. Verilog is planned.

## Roadmap

| Phase | Result | State |
|---|---|---|
| 0–2 | Benchmark, netlist loader, and an engine that matches GHDL on every clock | done |
| 3 | Live view: screen, buttons, interface for agents | done |
| 4 | GPU engine | nearly done: runs live at the speed of the board |
| 5 | Comparison with a real FPGA board | waits for a board |
| 6 | Full app: projects, boards, waves, command line, MCP, downloads for every system | done |
| 7 | AMD and integrated GPUs | done; tested on NVIDIA and Intel, not yet on AMD hardware |
| 8 | Faster synthesis: all processor cores first, then the GPU | planned |

- [Plan, measurements and the first real board](doc/roadmap.md)
- [How the code works](doc/codebase.md)
- [Related papers](doc/previous-work/list.md)
- [Small ideas and open problems](TODO.md)

## Contributing

Mistakes, ideas and questions are welcome as
[issues](https://github.com/Alireza-Sobhdoost/Tishtrya/issues). A small VHDL file that shows
the problem helps most. To change the code, begin with [how it works](doc/codebase.md) and
[how to build it](doc/usage.md#1-get-tishtrya). `tests/run.sh` and `app/tests/run.sh` run all
tests.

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

## The name

Tishtrya (تیشتر) is the yazata of the star Sirius in the Avesta. He loses his
first battle against the drought demon for lack of worship, then wins once he
is honoured, and the rains return.

## Citing

Use the button "Cite this repository" on GitHub, or [CITATION.cff](CITATION.cff).

## License

[Apache License 2.0](LICENSE) © 2026 Alireza Sobhdoost

- Pass on the [NOTICE](NOTICE) file with every copy, also of a changed version.
- The name Tishtrya and the logo are not part of the licence:
  [what you may do with them](TRADEMARK.md).
- What you send to this repository comes under the same licence, as its section 5 says.
- [Licences of everything that Tishtrya uses](doc/licenses.md)
