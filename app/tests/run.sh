#!/usr/bin/env bash
# Tests the window without showing it:
#   1. clicks through it with the vga design, then gives the recording of that to
#      `tishtrya serve`, which must end with exactly the same picture,
#   2. runs on a slower board, which must give that board's real speed,
#   3. runs without a board, and with a file that is not a netlist.
# The first one also on the GPU, if there is an NVIDIA GPU and nvcc (or NVCC=...).
#
# Needs zig (or ZIG=/path/to/zig), ghdl and yosys on PATH.  To keep the pictures
# of the window: app/tests/run.sh FOLDER
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export ZIG="${ZIG:-zig}" SDL_VIDEODRIVER=offscreen XDG_CACHE_HOME="$work/cache"

(cd "$root" && "$ZIG" build -Doptimize=ReleaseFast --prefix "$work/root") &
command_line=$!
(cd "$root/app" && "$ZIG" build check test -Doptimize=ReleaseFast --prefix "$work/app")
wait $command_line
cd "$work"
"$root/scripts/netlist.sh" dut vga.json "$root/bench/designs/vga.vhd"
board="$root/boards/de0-cv.zon" pins="$root/bench/designs/vga.pins.zon"

window() { # NAME SCRIPT ARGUMENTS
    local name=$1 script=$2
    shift 2
    mkdir -p "$name"
    if (cd "$name" && timeout 60 "$work/app/bin/check" "$script" 960 860 "$@") > "$name.log" 2>&1; then
        echo "$name: $(grep '^window: ' "$name.log")"
    else
        echo "$name: FAILED"
        tail -5 "$name.log"
        return 1
    fi
}

modes=(compiled)
if nvidia-smi -L > /dev/null 2>&1 && command -v "${NVCC:-nvcc}" > /dev/null; then
    modes+=(gpu)
else
    echo "GPU: SKIPPED, no NVIDIA GPU or no nvcc here"
fi
for mode in "${modes[@]}"; do
    window "play_$mode" "$root/app/tests/play.txt" "$work/vga.json" --board "$board" --pins "$pins" --mode "$mode"
    (cd "play_$mode" && { cat recording-*.jsonl; echo '{"do":"picture","file":"again.png"}'; } |
        "$work/root/bin/tishtrya" serve "$work/vga.json" --board "$board" --pins "$pins" --mode compiled > answers &&
        ! grep -v '"ok":true' answers && cmp picture-*.png again.png)
    echo "play_$mode: serve gives the same picture"
done

sed 's/50000000/5000000/' "$board" > slow.zon
! cmp -s "$board" slow.zon
printf 'wait 1500\nexpect speed 5\nshot window.png\n' > slow.txt
printf 'key 2\nwait 600\nkey space\nexpect paused\nshot window.png\n' > none.txt
pids=()
window slow "$work/slow.txt" "$work/vga.json" --board "$work/slow.zon" --pins "$pins" --mode compiled & pids+=($!)
window no_board "$work/none.txt" "$work/vga.json" --clock clk --mode compiled & pids+=($!)
printf 'expect failed\nshot window.png\n' > broken.txt
window broken "$work/broken.txt" "$root/app/tests/play.txt" --mode compiled & pids+=($!)
for p in "${pids[@]}"; do wait "$p"; done

[ $# -eq 0 ] || for d in play_compiled slow no_board broken; do cp $d/window.png "$1/$d.png"; done
