#!/usr/bin/env bash
# Phase 0 baseline: checks every design in designs/ in GHDL against Verilator,
# clock by clock, then measures how many clocks per second each one simulates.
#
#   bench/run.sh              all designs
#   bench/run.sh vga mac      only these
#
# Needs ghdl, verilator, g++ and zig 0.16 on PATH (see "Installing the
# synthesis tools" in the README), or set ZIG=/path/to/zig.
#   CHECK_CYCLES=200000   clocks compared one by one
#   SECONDS_PER_RUN=2     length of each speed measurement
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
build="${BUILD_DIR:-$here/build}"
check_cycles="${CHECK_CYCLES:-200000}"
seconds_per_run="${SECONDS_PER_RUN:-2}"
zig="${ZIG:-zig}"
std=--std=08

for tool in ghdl verilator g++ "$zig"; do
    command -v "$tool" >/dev/null || { echo "$tool not found on PATH" >&2; exit 1; }
done

designs=("$@")
if [ ${#designs[@]} -eq 0 ]; then
    for f in "$here"/designs/*.vhd; do designs+=("$(basename "$f" .vhd)"); done
fi

run_ghdl()      { ( cd "$build/$1" && ghdl -r $std tb -gCYCLES="$2" ${3:+-gTRACE="$3"} ); }
run_verilator() { ( cd "$build/$1" && ./obj_dir/sim "$2" ${3:+"$3"} ); }

# Builds one design for both simulators and compares their outputs.
check() {
    local d=$1 dir="$build/$1"
    rm -rf "$dir" && mkdir -p "$dir" && cd "$dir"
    ghdl -a $std "$here/designs/$d.vhd" "$here/tb.vhd"
    ghdl -e $std tb
    ghdl --synth $std --out=verilog dut > ghdl.v
    # Needed for GHDL versions without our fix: they write memories with "="
    # instead of "<=", so a read of the same address in the same clock may see
    # the new value.
    sed -E 's/^( *[a-z][A-Za-z0-9_]*\[[a-z][A-Za-z0-9_]*\]) = /\1 <= /' ghdl.v > dut.v
    verilator --cc --exe --build -O3 -Wno-fatal -Wno-lint --top-module dut -CFLAGS "-O3 -march=native" \
        -o sim dut.v "$here/verilator_glue.cpp" "$build/sim.o" > verilator.log
    run_ghdl "$d" "$check_cycles" ghdl.trace > ghdl.hash
    run_verilator "$d" "$check_cycles" verilator.trace > verilator.hash
    [ "$(wc -l < ghdl.trace)" -eq $((check_cycles - 4)) ] || { echo "ghdl stopped early"; return 1; }
    if ! cmp -s ghdl.trace verilator.trace; then
        echo "first difference (line = clock - 3):"
        diff ghdl.trace verilator.trace | head -4
        return 1
    fi
    cmp ghdl.hash verilator.hash
}

# Prints clocks per second: a short run sets the length of the real one, and
# the time of an empty run is subtracted.
speed() {
    local run=$1 d=$2 n=20000 t t0
    t0=$(seconds "$run" "$d" 4)
    while t=$(seconds "$run" "$d" "$n"); awk "BEGIN{exit !($t - $t0 < 0.2)}"; do n=$((n * 8)); done
    n=$(awk "BEGIN{printf \"%d\", $n * $seconds_per_run / ($t - $t0)}")
    # the hash is 32 bits and the tb counter a 31-bit natural
    [ "$n" -gt 2000000000 ] && n=2000000000
    t=$(seconds "$run" "$d" "$n")
    awk "BEGIN{printf \"%.0f\", $n / ($t - $t0)}"
}
seconds() {
    local a=$EPOCHREALTIME
    "$@" > /dev/null
    awk "BEGIN{print $EPOCHREALTIME - $a}"
}

echo "Checking ${#designs[@]} designs, $check_cycles clocks each ..."
mkdir -p "$build"
"$zig" build-obj "$here/sim.zig" -OReleaseFast -lc "-femit-bin=$build/sim.o" --cache-dir "$build/cache"
pids=()
for d in "${designs[@]}"; do
    ( set -e; check "$d" ) > "$build/$d.log" 2>&1 &
    pids+=($!)
done
failed=0
for i in "${!designs[@]}"; do
    if wait "${pids[$i]}"; then
        printf '  %-10s same on every clock\n' "${designs[$i]}"
    else
        printf '  %-10s FAILED, see %s\n' "${designs[$i]}" "$build/${designs[$i]}.log"
        tail -5 "$build/${designs[$i]}.log" | sed 's/^/      /'
        failed=1
    fi
done
[ $failed -eq 0 ] || exit 1

echo
echo "Speed, one run at a time on one core (clocks per second):"
printf '  %-10s %14s %14s %10s\n' design GHDL Verilator ratio
for d in "${designs[@]}"; do
    g=$(speed run_ghdl "$d")
    v=$(speed run_verilator "$d")
    printf "  %-10s %14d %14d %9.0fx\n" "$d" "$g" "$v" "$(awk "BEGIN{print $v / $g}")"
done
