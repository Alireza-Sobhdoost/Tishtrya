#!/usr/bin/env bash
# Runs the unit tests, then for every design in bench/designs:
#   1. makes the netlist from VHDL,
#   2. simulates that same netlist file and compares it with GHDL on every clock,
#   3. loads it with tishtrya and compares the report with tests/expected/.
#
#   tests/run.sh             check
#   tests/run.sh --update    accept the current reports as expected
#
# Needs zig (or ZIG=/path/to/zig), ghdl, yosys and iverilog on PATH.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
clocks=20000
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

cd "$root"
"${ZIG:-zig}" build test
"${ZIG:-zig}" build -Doptimize=ReleaseSafe
echo "unit tests: ok"
[ "${1:-}" != --update ] || update=1

check() {
    local d=$1 vhd="$root/bench/designs/$1.vhd"
    mkdir "$work/$d" && cd "$work/$d"
    "$root/scripts/netlist.sh" dut dut.json "$vhd"
    ghdl -a --std=08 "$vhd" "$root/bench/tb.vhd"
    ghdl -e --std=08 tb
    ghdl -r --std=08 tb -gCYCLES=$clocks -gTRACE=vhdl.trace > /dev/null
    yosys -q -p "read_json dut.json; write_verilog -noattr dut.v"
    iverilog -g2012 -P netlist_tb.CLOCKS=$clocks -o sim "$root/tests/netlist_tb.v" dut.v
    vvp -n sim > /dev/null
    [ "$(wc -l < vhdl.trace)" -eq $((clocks - 4)) ] || { echo "GHDL stopped early"; return 1; }
    # Icarus prints hex digits in lower case
    tr a-f A-F < netlist.trace | cmp vhdl.trace -
    "$root/zig-out/bin/tishtrya" report dut.json > report.txt
    if [ -n "${update:-}" ]; then
        mkdir -p "$root/tests/expected" && cp report.txt "$root/tests/expected/$d.txt"
    else
        diff "$root/tests/expected/$d.txt" report.txt
    fi
}

designs=() pids=() failed=0
for f in bench/designs/*.vhd; do
    d=$(basename "$f" .vhd)
    designs+=("$d")
    ( set -e; check "$d" ) > "$work/$d.log" 2>&1 &
    pids+=($!)
done
for i in "${!designs[@]}"; do
    if wait "${pids[$i]}"; then
        echo "${designs[$i]}: netlist same as VHDL on every clock, report ok"
    else
        echo "${designs[$i]}: FAILED"
        sed 's/^/    /' "$work/${designs[$i]}.log" | tail -20
        failed=1
    fi
done
exit $failed
