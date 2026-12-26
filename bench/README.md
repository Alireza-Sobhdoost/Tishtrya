# Phase 0: speed to beat

Six small VHDL designs, run in GHDL and Verilator, plus a first look at what
the GPU can do. Every speed below is for a design whose outputs were first
compared with GHDL on every clock.

```sh
bench/run.sh        # GHDL and Verilator, about 90 seconds
bench/run_gpu.sh    # CPU and GPU, needs the results of run.sh
```

| Design | What it tests |
| --- | --- |
| `counter` | Enable, load, reset |
| `shift` | The same chain as wires (`w2 <= w1`) and as registers |
| `mac` | Eight 18x18 multiply-accumulate units (DSP blocks) |
| `memory` | 1024 x 32 RAM, read and write of one address in one clock |
| `divclk` | A clock made by logic, data crossing both ways |
| `vga` | 640x480 picture with a moving ball |

Measured on a Core i9-13900H and an RTX 4060 Laptop.

## One run, one core

Clocks per second:

| Design | GHDL | Verilator |
| --- | ---: | ---: |
| `counter` | 185,000 | 28.6 million |
| `divclk` | 134,000 | 25.4 million |
| `mac` | 5,800 | 18.2 million |
| `memory` | 168,000 | 26.1 million |
| `shift` | 117,000 | 23.2 million |
| `vga` | 69,000 | 25.5 million |
| Butterfly-Escape | 63,000 | 650,000 |

[Butterfly-Escape](https://github.com/Ohtears/Butterfly-Escape-VHDL) is a complete game and is not part of `run.sh`. One of its
frames takes 840,000 clocks, so Verilator draws about 0.8 frames per second.

On the small designs much of Verilator's time goes to the test harness, so
those numbers are a lower limit.

## One run and many runs

`mac` and `vga` written by hand, in Zig for the CPU and CUDA for the GPU.
Million clocks per second:

| | `mac`, each run | `mac`, all runs | `vga`, each run | `vga`, all runs |
| --- | ---: | ---: | ---: | ---: |
| CPU, 1 run | 233 | 233 | 819 | 819 |
| CPU, 20 runs | 109 | 2,175 | 340 | 6,797 |
| GPU, 1 run | 22 | 22 | 40 | 40 |
| GPU, 4,096 runs | 13 | 53,159 | 33 | 134,755 |
| GPU, 131,072 runs | 0.75 | 97,847 | 1.8 | 235,017 |

One run split over 256 GPU threads that all meet after every logic level:

| Logic levels | Million clocks per second |
| ---: | ---: |
| 1 | 28.5 |
| 5 | 5.7 |
| 20 | 1.4 |
| 100 | 0.29 |
| 400 | 0.07 |

These show what the hardware can do. They are not a design for the engine.

## The Tishtrya engine so far

One run, one core, clocks per second. The three modes are explained in
[codebase.md](../doc/codebase.md).

| Design | GHDL | Verilator | `everything` | `changed` | `compiled` |
| --- | ---: | ---: | ---: | ---: | ---: |
| `vga` | 69,000 | 25.5 million | 3.7 million | 7.5 million | 41 million |
| `mac` | 5,800 | 18.2 million | 2.4 million | 1.8 million | 27 million |
| Butterfly-Escape | 63,000 | 650,000 | 7,300 | 33,000 | 1.5 million |

On the small designs, Verilator also spends time in its test harness, so only
Butterfly-Escape is a fair comparison with it.

Building Butterfly-Escape takes about 5 seconds, once. Steps per group, for
1.5 million clocks, average of two runs, when all groups still had the same size:

| Steps per group | 40 | 100 | 200 | 300 | 600 | 1200 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Clocks per second | 1.34 million | 1.44 million | 1.38 million | 1.24 million | 1.08 million | 0.99 million |

Small groups skip more, but spend more time on waking each other.

## Found on the way

`ghdl --synth --out=verilog` writes memories with `=` instead of `<=`. A read
of the address being written can then return the new value instead of the old
one. It is fixed in our GHDL fork, on the branch `synth-disp-verilog-mem-write`.
For other versions, `run.sh` corrects the generated file.
