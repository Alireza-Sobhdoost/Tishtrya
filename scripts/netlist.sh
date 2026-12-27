#!/usr/bin/env bash
# Turns VHDL into the word-level netlist that Tishtrya loads.
#
#   scripts/netlist.sh TOP OUT.json FILE.vhd...
#
# Files may be given in any order.  Extra GHDL options go in GHDL_FLAGS.  Without a
# --std there, the files are read as VHDL-2008, and as VHDL-93 if that fails.
# Needs ghdl and yosys on PATH.
set -euo pipefail

[ $# -ge 3 ] || { sed -n '2,7s/^# \{0,1\}//p' "$0" >&2; exit 2; }
top=$1 out=$(realpath -m "$2")
shift 2
files=()
for f in "$@"; do files+=("$(realpath -e "$f")"); done
# Many projects use the old packages of Synopsys (std_logic_unsigned, ...).
read -ra extra <<< "-fsynopsys -fexplicit ${GHDL_FLAGS:-}"
standards=(--std=08 --std=93c)
[[ " ${extra[*]}" == *" --std="* ]] && standards=("")

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

# Every error once, without the notes
errors() { grep -A 2 ':error:' "$1" | awk '!seen[$0]++' >&2 || cat "$1" >&2; }

read_files() {
    ghdl --remove "${flags[@]}" > /dev/null 2>&1 || true
    ghdl -i "${flags[@]}" "${files[@]}" && ghdl -m "${flags[@]}" "$top"
}
for standard in "${standards[@]}"; do
    flags=($standard "${extra[@]}")
    read_files > "ghdl$standard.log" 2>&1 && break
    # What is wrong in both is explained with the first one.
    [ "$standard" != "${standards[-1]}" ] || { errors "ghdl${standards[0]}.log"; exit 1; }
done

synthesize() { ghdl --synth "$@" "${flags[@]}" --out=verilog "$top" > top.v 2> ghdl.log; }
synthesize || {
    if grep -q INTEGER_ABSOLUTE ghdl.log; then
        echo "This GHDL is too old: it cannot synthesize abs()." >&2
        echo "  used: $(command -v ghdl), $(ghdl --version | head -n 1)" >&2
        echo "Put a GHDL from 2026-12-25 or later first on PATH." >&2
        exit 1
    fi
    # The tools of the FPGA makers accept these, so designs that work contain them.
    latches=$(sed -n 's/^.*\/\([^/]*:[0-9]*\):[0-9]*:error: latch infered for net \("[^"]*"\).*/  \1: \2/p' ghdl.log)
    synthesize --latches || { errors ghdl.log; exit 1; }
    printf 'Warning: these keep their old value in some cases (latches). Usually that is a mistake:\n%s\n' "$latches" >&2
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
" > yosys.log 2>&1 || {
    if grep -q 'found logic loop' yosys.log; then
        echo "This logic feeds itself without waiting for a clock, so it never settles." >&2
        echo "On a real board nobody can say what it does. It is in one of these lines:" >&2
        # Only the names of the files: the full paths make it hard to read.
        sed -n '/found logic loop/,$p' yosys.log | grep -o '[^/|: ]*\.vhdl\?:[0-9]*' | sort | uniq -c | sort -nr |
            awk 'NR <= 8 { print "  " $2 }' >&2
    else
        cat yosys.log >&2
    fi
    exit 1
}
mkdir -p "$(dirname "$out")"
mv out.json "$out"
