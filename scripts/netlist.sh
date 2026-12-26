#!/usr/bin/env bash
# Turns VHDL into the word-level netlist that Tishtrya loads.
#
#   scripts/netlist.sh TOP OUT.json FILE.vhd...
#
# Files may be given in any order.  Extra GHDL options go in GHDL_FLAGS, for
# example GHDL_FLAGS="-fsynopsys -fexplicit".
# Needs ghdl and yosys on PATH.
set -euo pipefail

[ $# -ge 3 ] || { sed -n '2,8s/^# \{0,1\}//p' "$0" >&2; exit 2; }
top=$1 out=$(realpath -m "$2")
shift 2
files=()
for f in "$@"; do files+=("$(realpath -e "$f")"); done
read -ra flags <<< "--std=08 ${GHDL_FLAGS:-}"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
ghdl -i "${flags[@]}" "${files[@]}"
ghdl -m "${flags[@]}" "$top" > ghdl.log 2>&1 || { cat ghdl.log >&2; exit 1; }
ghdl --synth "${flags[@]}" --out=verilog "$top" > top.v 2> ghdl.log || {
    if grep -q INTEGER_ABSOLUTE ghdl.log; then
        echo "This GHDL is too old: it cannot synthesize abs()." >&2
        echo "  used: $(command -v ghdl), $(ghdl --version | head -n 1)" >&2
        echo "Put a GHDL from 2026-12-25 or later first on PATH." >&2
    else
        # Every error once, without the notes
        grep -A 2 ':error:' ghdl.log | awk '!seen[$0]++' >&2 || cat ghdl.log >&2
    fi
    exit 1
}

# Whole adders, multipliers and memories are kept.  memory_collect leaves read
# registers outside the memory, so the memory itself only has unclocked reads.
yosys -q -p "
    read_verilog top.v
    hierarchy -check -top $top
    proc -noopt
    flatten -noscopeinfo
    opt
    wreduce
    opt
    memory_collect
    opt_clean
    check -assert
    write_json out.json
" > yosys.log 2>&1 || { cat yosys.log >&2; exit 1; }
mkdir -p "$(dirname "$out")"
mv out.json "$out"
