#!/usr/bin/env bash
# Writes the Icarus test bench for cells.v: same stimulus and trace format as
# `tishtrya run --random stim`.
#   tests/cells_tb.sh cells.v CLOCKS > cells_tb.v
set -euo pipefail
grep -oE 'output \[[0-9]+:0\] y[0-9]+' "$1" | awk -v clocks="$2" '
{ gsub(/[^0-9 ]/, " ", $2); split($2, w, " "); declare = declare "  wire [" w[1] ":0] " $3 ";\n"
  connect = connect ", ." $3 "(" $3 ")"; print_all = print_all "      $fwrite(f, \"" (NR > 1 ? " " : "") "%h\", " $3 ");\n" }
END { print "module cells_tb;\n  reg clk = 0;\n  reg [31:0] s = 1;\n  integer i, f;\n" declare \
  "  cells dut(.clk(clk), .stim(s)" connect ");\n  initial begin\n    f = $fopen(\"cells.trace\", \"w\");\n" \
  "    for (i = 0; i < " clocks "; i = i + 1) begin\n      #10;\n" print_all "      $fwrite(f, \"\\n\");\n" \
  "      clk = 1;\n      #10;\n      clk = 0;\n      s = s ^ (s << 13);\n      s = s ^ (s >> 17);\n      s = s ^ (s << 5);\n" \
  "    end\n    $fclose(f);\n  end\nendmodule" }'
