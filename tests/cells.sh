#!/usr/bin/env bash
# Writes cells.v: one design with every kind of cell the engine knows, in many
# widths, narrow and wide, signed and unsigned.  tests/run.sh simulates it with
# Icarus, using the cell models that come with Yosys (simlib.v), and compares
# the engine with that.
#
#   tests/cells.sh > cells.v
set -euo pipefail
RANDOM=${SEED:-1} # always the same cells for the same seed

all_widths=(1 2 5 8 17 32 33 63 64 65 100 128 130)
widths=("${all_widths[@]}")
pick() { echo "${widths[RANDOM % ${#widths[@]}]}"; }
n=0 ports="" body="" memories=""

# operand NAME WIDTH: random bits, but often all 0, all 1, a small number or
# only the highest bit,
# because those are the cases that go wrong
operand() {
    local shift=$((RANDOM % 180)) kind=$((RANDOM % 150))
    body+="  wire [2:0] $1_k = r[$kind +: 3];
  wire [$(($2 - 1)):0] $1 = $1_k == 0 ? 0 : $1_k == 1 ? ~0 : $1_k == 2 ? r[$shift +: 7] : $1_k == 3 ? 1 << $(($2 - 1)) : r[$shift +: $2];
"
}
output() { ports+=", output [$(($1 - 1)):0] y$n"; }

two_inputs() { # type signed [largest width]
    local a b y
    a=$(pick) b=$(pick) y=$(pick)
    if [ -n "${3:-}" ]; then a=$((a > $3 ? $3 : a)) b=$((b > $3 ? $3 : b)); fi
    operand "a$n" "$a"; operand "b$n" "$b"; output "$y"
    local bn="b$n"
    # one in three compares equal numbers
    case $1 in eq|ne|eqx|nex|lt|le|gt|ge) ((RANDOM % 3)) || {
        b=$a bn="c$n"
        body+="  wire [$((a - 1)):0] c$n = r[199] ? a$n : a$n ^ r[198:196];
"
    } ;; esac
    body+="  \\\$$1 #(.A_SIGNED($2), .B_SIGNED($2), .A_WIDTH($a), .B_WIDTH($b), .Y_WIDTH($y)) u$n (.A(a$n), .B($bn), .Y(y$n));
"
    n=$((n + 1))
}
one_input() {
    local a y
    a=$(pick) y=$(pick)
    operand "a$n" "$a"; output "$y"
    body+="  \\\$$1 #(.A_SIGNED($2), .A_WIDTH($a), .Y_WIDTH($y)) u$n (.A(a$n), .Y(y$n));
"
    n=$((n + 1))
}
shifter() { # type signed_a signed_b
    local a y b=$((RANDOM % 8 + 2))
    a=$(pick) y=$(pick)
    ((RANDOM % 4)) || b=70
    # Icarus drops the highest bits of a very wide index, which $shiftx uses
    [ "$1" != shiftx ] || b=$((b > 30 ? 30 : b))
    operand "a$n" "$a"; operand "b$n" "$b"; output "$y"
    body+="  \\\$$1 #(.A_SIGNED($2), .B_SIGNED($3), .A_WIDTH($a), .B_WIDTH($b), .Y_WIDTH($y)) u$n (.A(a$n), .B(b$n), .Y(y$n));
"
    n=$((n + 1))
}
mux() { # selects
    local w=$1 s=$2
    operand "a$n" "$w"; output "$w"
    if [ "$s" = 1 ]; then
        operand "b$n" "$w"
        body+="  \\\$mux #(.WIDTH($w)) u$n (.A(a$n), .B(b$n), .S(r[7]), .Y(y$n));
"
    else
        body+="  wire [$((w * s - 1)):0] b$n = {$s{r[$((RANDOM % 60)) +: $w]}} ^ {$((w * s / 32 + 1)){r[77:46]}};
  wire [$((s - 1)):0] s$n = r[9] ? 0 : 1 << (r[20 +: 8] % $s);
  \\\$pmux #(.WIDTH($w), .S_WIDTH($s)) u$n (.A(a$n), .B(b$n), .S(s$n), .Y(y$n));
"
    fi
    n=$((n + 1))
}
register() { # type
    local w clk=$((RANDOM % 2)) en=$((RANDOM % 2)) rs=$((RANDOM % 2)) extra="" pins=""
    w=$(pick)
    operand "d$n" "$w"; output "$w"
    local value="$w'b" i
    for ((i = 0; i < w; i++)); do value+=$((RANDOM % 2)); done
    case $1 in *e) extra+=", .EN_POLARITY($en)" pins+=", .EN(r[33])" ;; esac
    case $1 in
        a*) extra+=", .ARST_POLARITY($rs), .ARST_VALUE($value)" pins+=", .ARST(r[41:39] == 3 ? 1'b$rs : 1'b$((1 - rs)))" ;;
        s*) extra+=", .SRST_POLARITY($rs), .SRST_VALUE($value)" pins+=", .SRST(r[36])" ;;
    esac
    body+="  \\\$$1 #(.WIDTH($w), .CLK_POLARITY($clk)$extra) u$n (.CLK(clk), .D(d$n), .Q(y$n)$pins);
"
    n=$((n + 1))
}

pieces() { # width of a piece: an input put together from parts of one register
    # $not, because Yosys turns $pos into plain wires
    local w=$1 at=$((RANDOM % 60))
    # a constant between two neighbours, a hole between two others, one repeated
    local a="{r[$((at + 3 * w + 1)) +: $w], r[$((at + 2 * w)) +: $w], 3'b101, r[$((at + w)) +: $w], r[$at +: $w], r[$at +: $w]}"
    output $((5 * w + 3))
    body+="  \\\$not #(.A_SIGNED(0), .A_WIDTH($((5 * w + 3))), .Y_WIDTH($((5 * w + 3)))) u$n (.A($a), .Y(y$n));
"
    n=$((n + 1))
}

memory() { # width words first-address
    local w=$1 last=$(($3 + $2 - 1)) i
    output "$w"
    body+="  mem_$n u$n (.clk(clk), .r(r), .y(y$n));
"
    # its own module, because Yosys must simplify it and must not simplify the rest
    memories+="module mem_$n(input clk, input [399:0] r, output [$((w - 1)):0] y);
  reg [$((w - 1)):0] m [$3:$last];
  initial begin
"
    for ((i = $3; i <= last; i += 2)); do memories+="    m[$i] = {$((w / 15 + 1)){15'd$RANDOM}};
"; done
    # two write ports that often meet, the second one writes only some bits
    memories+="  end
  always @(posedge clk) begin
    if (r[50]) m[r[3:0]] <= r[60 +: $w];
    if (r[51]) m[r[5] ? r[3:0] : r[9:6]][$((w / 2)):0] <= r[200 +: $w];
  end
  assign y = m[r[13:10]] ^ m[r[17:14]];
endmodule
"
    n=$((n + 1))
}

for signed in 0 1; do
    # Two rounds with the same width on every pin: 64 fills one word exactly,
    # and only 130 can carry through a whole word into the next.
    for round in 64 130 any any any any any any; do
        if [ $round = any ]; then widths=("${all_widths[@]}"); else widths=($round); fi
        for t in and or xor xnor add sub mul eq ne eqx nex lt le gt ge logic_and logic_or; do two_inputs $t $signed; done
        for t in div mod divfloor modfloor; do two_inputs $t $signed 64; done
        for t in not pos neg reduce_and reduce_or reduce_xor reduce_xnor reduce_bool logic_not; do one_input $t $signed; done
        for t in shl shr sshl sshr; do shifter $t $signed 0; done
        shifter shift $signed 0; shifter shift $signed 1; shifter shiftx 0 $signed
    done
done
for w in 1 8 64 65 130; do mux $w 1; mux $w 3; mux $w 9; mux $w 70; done
for w in 1 7 12 31 64; do pieces $w; pieces $w; done
memory 8 16 0; memory 64 13 0; memory 70 11 3; memory 130 16 0
for _ in 1 2 3 4; do for t in dff dffe adff adffe sdff sdffe sdffce; do register $t; done; done

cat <<V
module cells(input clk, input [31:0] stim$ports);
  reg [399:0] r = 0;
  always @(posedge clk) r <= {r[367:0], stim};
$body
endmodule
$memories
V
