#!/usr/bin/env bash
# Measures one run and many runs on this CPU and GPU, using mac and vga written
# by hand in Zig (CPU, gpu/models.zig) and CUDA (GPU, gpu/kernels.cu).  Their
# results are checked against GHDL first, so run bench/run.sh before this.
#
# Needs zig 0.16 (or set ZIG=/path/to/zig), nvcc, and an NVIDIA GPU.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
build="${BUILD_DIR:-$here/build}"
zig="${ZIG:-zig}"
gpu="${GPU_ARCH:-sm_89}" # sm_89 = RTX 40 series
out="$build/gpu"
mkdir -p "$out"

for d in mac vga; do
    [ -f "$build/$d/ghdl.hash" ] || { echo "run bench/run.sh first" >&2; exit 1; }
done

nvcc -ptx -O3 -std=c++17 -allow-unsupported-compiler "-arch=$gpu" -o "$out/kernels.ptx" "$here/gpu/kernels.cu"
"$zig" build-exe "$here/gpu/main.zig" -OReleaseFast -lc -L/usr/lib/x86_64-linux-gnu -lcuda \
    "-femit-bin=$out/gpu_bench" --cache-dir "$build/cache"

clocks=$(($(wc -l < "$build/mac/ghdl.trace") + 4))
hash_of() { sed 's/^hash //' "$build/$1/ghdl.hash"; }
"$out/gpu_bench" "$out/kernels.ptx" "$clocks" "$(hash_of mac)" "$(hash_of vga)"
