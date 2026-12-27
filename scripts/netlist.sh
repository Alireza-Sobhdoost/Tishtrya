#!/usr/bin/env bash
# Turns VHDL into the word-level netlist that Tishtrya loads.
#
#   scripts/netlist.sh TOP OUT.json FILE.vhd...
#
# Files may be given in any order.  Extra GHDL options go in GHDL_FLAGS.  Without a
# --std there, the files are read as VHDL-2008, and as VHDL-93 if that fails.
# Needs ghdl and yosys on PATH, or their paths in GHDL and YOSYS.  TISHTRYA is the
# tishtrya program, if it is not in zig-out/bin; "none" leaves out what it does.
set -euo pipefail

[ $# -ge 3 ] || { sed -n '2,9s/^# \{0,1\}//p' "$0" >&2; exit 2; }
root=$(cd "$(dirname "${BASH_SOURCE[0]:-.}")/.." && pwd)
ghdl=${GHDL:-ghdl} yosys=${YOSYS:-yosys}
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
    "$ghdl" --remove "${flags[@]}" > /dev/null 2>&1 || true
    "$ghdl" -i "${flags[@]}" "${files[@]}" && "$ghdl" -m "${flags[@]}" "$top"
}
for standard in "${standards[@]}"; do
    flags=($standard "${extra[@]}")
    read_files > "ghdl$standard.log" 2>&1 && break
    # What is wrong in both is explained with the first one.
    [ "$standard" != "${standards[-1]}" ] || { errors "ghdl${standards[0]}.log"; exit 1; }
done

synthesize() { "$ghdl" --synth "$@" "${flags[@]}" --out=verilog "$top" > top.v 2> ghdl.log; }
synthesize || {
    if grep -q INTEGER_ABSOLUTE ghdl.log; then
        echo "This GHDL is too old: it cannot synthesize abs()." >&2
        echo "  used: $(command -v "$ghdl"), $("$ghdl" --version | head -n 1)" >&2
        echo "It needs one from 2026-12-25 or later. Choose its folder in the settings, or with" >&2
        echo "tishtrya settings --ghdl FOLDER, or put it first on PATH." >&2
        exit 1
    fi
    # The tools of the FPGA makers accept these, so designs that work contain them.
    latches=$(sed -n 's/^.*\/\([^/]*:[0-9]*\):[0-9]*:error: latch infered for net \("[^"]*"\).*/  \1: \2/p' ghdl.log)
    synthesize --latches || { errors ghdl.log; exit 1; }
    printf 'Warning: these keep their old value in some cases (latches). Usually that is a mistake:\n%s\n' "$latches" >&2
}

# Whole adders, multipliers and memories are kept.  memory_collect leaves read
# registers outside the memory, so the memory itself only has unclocked reads.
# A register that loads without a clock may feed itself, see src/loads.zig.  The second
# check finds those, the first one all others.
cat > cut.v << 'END'
module \$aldff (CLK, ALOAD, D, AD, Q);
    parameter WIDTH = 1, CLK_POLARITY = 1, ALOAD_POLARITY = 1;
    input CLK, ALOAD;
    input [WIDTH-1:0] D, AD;
    output [WIDTH-1:0] Q;
    \$dff #(.WIDTH(WIDTH), .CLK_POLARITY(CLK_POLARITY)) r (.CLK(CLK), .D(D), .Q(Q));
endmodule
module \$aldffe (CLK, EN, ALOAD, D, AD, Q);
    parameter WIDTH = 1, CLK_POLARITY = 1, EN_POLARITY = 1, ALOAD_POLARITY = 1;
    input CLK, EN, ALOAD;
    input [WIDTH-1:0] D, AD;
    output [WIDTH-1:0] Q;
    \$dff #(.WIDTH(WIDTH), .CLK_POLARITY(CLK_POLARITY)) r (.CLK(CLK), .D(D), .Q(Q));
endmodule
END
# Only the names of the files: the full paths make it hard to read.
loop_lines() {
    sed -n '/found logic loop/,$p' yosys.log | grep -o '[^/|: ]*\.vhdl\?:[0-9]*' | sort | uniq -c | sort -nr |
        awk 'NR <= 8 { print "  " $2 }' >&2
}

"$yosys" -q -p "
    read_verilog top.v
    hierarchy -check -top $top
    proc -noopt
    flatten -noscopeinfo
    opt
    wreduce
    opt
    memory_collect
    opt_clean
    design -push-copy
    techmap -map cut.v
    check -assert
    design -pop
    check
    write_json out.json
" > yosys.log 2>&1 || {
    if grep -q 'found logic loop' yosys.log; then
        echo "This logic feeds itself without waiting for a clock, so it never settles." >&2
        echo "On a real board nobody can say what it does. It is in one of these lines:" >&2
        loop_lines
    else
        cat yosys.log >&2
    fi
    exit 1
}
if grep -q 'found logic loop' yosys.log; then
    echo "Warning: a register feeds itself without waiting for a clock. On a real board it runs" >&2
    echo "freely, like a random number. Here it makes one step per clock of the board:" >&2
    loop_lines
fi
# Without the program, a warning is missing, and some designs run slower.
program=${TISHTRYA:-$root/zig-out/bin/tishtrya}
if [ -x "$program" ]; then
    unread=$("$program" unread "${files[@]}" | sed 's/^/  /')
    [ -z "$unread" ] || printf 'Warning: these get a value, but nothing reads them:\n%s\n' "$unread" >&2
    "$program" prove out.json
fi
mkdir -p "$(dirname "$out")"
mv out.json "$out"
