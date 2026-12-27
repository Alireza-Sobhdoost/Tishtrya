# Licences

Tishtrya is under the [Apache License 2.0](../LICENSE). This page lists everything of
others that it touches, and why that fits. It was checked on 2026-12-27. It is not legal
advice.

## Inside our downloads

All of these allow use in an Apache-2.0 program. They ask us to keep their notices, which
are in [release/licenses.txt](../release/licenses.txt) and come with every download.

| Part | Licence | Where |
|---|---|---|
| Zig standard library | MIT | both programs |
| SDL 3 | zlib | window |
| hidapi and yuv2rgb, in SDL | BSD, 3 clauses | window |
| Descriptions of Wayland protocols, in SDL | MIT | window |
| DVUI | MIT | window |
| FreeType | FreeType License. It lets us choose between this one and GPL-2 | window |
| stb | MIT | window |
| Bitstream Vera (font) | its own, free to pass on | window |
| Fira Sans, Fira Mono (fonts) | SIL Open Font License 1.1 | window |
| [Beginning of an AppImage](https://github.com/AppImage/type2-runtime) | MIT, and it contains libfuse, LGPL-2.1 | AppImage only. A program of its own in front of ours, unchanged; its source is at the link |

## Started as separate programs, never inside

You install these yourself, or our installer for Windows does. Tishtrya starts them and reads the files they write, so their
licences do not reach our code, and what they write is made from your design.

| Program | Licence | For |
|---|---|---|
| [GHDL](https://github.com/ghdl/ghdl) | GPL-2 or later | reads the VHDL |
| [Yosys](https://github.com/YosysHQ/yosys) | ISC | makes the netlist |
| [Zig](https://ziglang.org) | MIT | builds the fast version of a design |
| nvcc and the driver of NVIDIA | NVIDIA's own | only with `--gpu cuda`. We pass on nothing of it |
| Vulkan drivers | many | graphics cards. We write the SPIR-V ourselves |
| [Icarus Verilog](https://github.com/steveicarus/iverilog) | GPL-2 | only our tests |

The large installer for Windows brings GHDL, Yosys (with ABC) and Zig, unchanged and as
separate programs, each with its licence. For GHDL the GPL asks for more: exactly the source we
built goes next to the installer on the releases page. Yosys is built without readline, which
has the GPL too.

## New parts

| Licence of the part | May it go into Tishtrya? |
|---|---|
| MIT, BSD, ISC, zlib, Apache-2.0 | yes, with its notice in `release/licenses.txt` |
| SIL Open Font License | yes, for fonts |
| MPL-2.0, LGPL | only as a separate, unchanged file |
| GPL, AGPL, "not for commercial use", no licence at all | no |
