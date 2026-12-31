#!/usr/bin/env bash
# Tests the window without showing it:
#   1. clicks through it with the vga design, then gives the recording of that to
#      `tishtrya serve`, which must end with exactly the same picture,
#   2. runs on a slower board, which must give that board's real speed,
#   3. runs without a board, and with a file that is not a netlist,
#   4. opens a folder and chooses its top entity,
#   5. makes projects and boards, drops files, breaks and repairs the VHDL, uses the menus,
#      waves and advice, in a large and a small window, while the real command line
#      changes the same board,
#   6. walks through the waves while the engine makes new ones,
#   7. chooses signals of the parts of a design, finds them and gives them colours,
#   8. reads, pages, writes and rewinds the sample's memory,
#   9. looks for a newer version, which a file has instead of GitHub,
#  10. is ended by the command line.
# The first one also on the GPU, if there is an NVIDIA GPU and nvcc (or NVCC=...).
# Everything Tishtrya keeps goes to a temporary folder, not to the person's own.
#
# Needs zig (or ZIG=/path/to/zig), ghdl and yosys on PATH.  To keep the pictures
# of the window: app/tests/run.sh FOLDER
#
# To look for mistakes with memory: CHECK_FLAGS="-Doptimize=ReleaseSafe" writes over all
# memory that is given back, and with -Dcheck-threads too it finds threads that use the
# same memory without a lock.  Both are too slow for the test of the
# speed: SKIP_SPEED=1 leaves it out.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
pictures=
[ $# -eq 0 ] || pictures=$(realpath "$1")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export ZIG="${ZIG:-zig}" SDL_VIDEODRIVER=offscreen XDG_CACHE_HOME="$work/cache"
# The window looks for a newer version once a day.  Here it finds nothing, as without internet.
export TISHTRYA_UPDATES="file://$work/nothing"

(cd "$root" && "$ZIG" build -Doptimize=ReleaseFast --prefix "$work/root") &
command_line=$!
(cd "$root/app" && "$ZIG" build check test ${CHECK_FLAGS:--Doptimize=ReleaseFast} --prefix "$work/app")
wait $command_line
cd "$work"
"$work/root/bin/tishtrya" netlist dut vga.json "$root/bench/designs/vga.vhd"
board="$root/boards/de0-cv.zon" pins="$root/bench/designs/vga.pins.zon"


window() { # NAME SCRIPT ARGUMENTS
    local name=$1 script=$2 size=${SIZE:-960 860}
    shift 2
    mkdir -p "$name"
    # shellcheck disable=SC2086  # the size is two words
    if (cd "$name" && export TISHTRYA="$work/root/bin/tishtrya" TISHTRYA_SOCKET="$work/$name/socket" \
        TISHTRYA_HOME="$work/$name/home" TISHTRYA_PROJECTS="$work/$name/made" &&
        timeout $limit "$work/app/bin/check" "$script" $size "$@") > "$name.log" 2>&1; then
        echo "$name: $(grep '^window: ' "$name.log")"
    else
        echo "$name: FAILED"
        tail -8 "$name.log"
        [ -z "$pictures" ] || cp "$name/failed.png" "$pictures/$name-failed.png" || true
        return 1
    fi
}

modes=(compiled)
limit=300 # a quick test does not wait for it; those of GitHub can be very slow
if [[ "${CHECK_FLAGS:-}" == *check-threads* ]]; then
    echo "GPU: SKIPPED, the drivers do not run with a check of the threads"
    limit=900 # some take a minute alone, and here all run at once
    export VK_DRIVER_FILES=/dev/null VK_ICD_FILENAMES=/dev/null
elif "$work/root/bin/tishtrya" gpus | grep -v "part of the processor\|too old\|no GPU"; then
    modes+=(gpu)
else
    echo "GPU: SKIPPED, no graphics card with Vulkan here"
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
printf 'key 2\nwait 600\nkey space\nexpect paused\nshot window.png\nkey Ctrl+5\nexpect widget no memories\n' > none.txt
pids=()
# The real speed can only be right on a computer that is fast enough.
if [ -n "${SKIP_SPEED:-}" ]; then
    echo "slow: SKIPPED, as asked"
else
    window slow "$work/slow.txt" "$work/vga.json" --board "$work/slow.zon" --pins "$pins" --mode compiled & pids+=($!)
fi
window no_board "$work/none.txt" "$work/vga.json" --clock clk --mode compiled & pids+=($!)
printf 'expect failed\nshot window.png\n' > broken.txt
window broken "$work/broken.txt" "$root/app/tests/play.txt" --mode compiled & pids+=($!)
SIZE="1280 820" window projects "$root/app/tests/projects.txt" & pids+=($!)
# GHDL before 2026-12-27 cannot read x**2.  Then the same product is written out.
old_vhd="$work/older.vhd"
cp "$root/tests/older.vhd" "$old_vhd"
"$work/root/bin/tishtrya" netlist dut "$work/older.json" "$old_vhd" > "$work/older.said" 2>&1 || true
if grep -q 'non-constant exponentiation' "$work/older.said"; then
    echo "x**2: SKIPPED, this GHDL is too old for it"
    sed -i 's/(x - 7) \*\* 2/(x - 7) * (x - 7)/' "$old_vhd"
    ! cmp -s "$root/tests/older.vhd" "$old_vhd"
fi
mkdir boards && cp "$root"/tests/{digits,older}.ucf "$root/tests/digits.vhd" "$old_vhd" boards
cp boards/digits.vhd boards/good.vhd
sed 's/time <= time + 1;/time <= time + ;/' boards/good.vhd > boards/broken.vhd
SIZE="1280 820" window boards "$root/app/tests/boards.txt" & pids+=($!)
window waves "$root/app/tests/waves.txt" "$work/vga.json" --board "$board" --pins "$pins" --mode compiled & pids+=($!)
cp -r "$root/tests/memory-debug" "$work/memory-design"
window memory "$root/app/tests/memory.txt" "$work/memory-design" --mode changed & pids+=($!)
window quit "$root/app/tests/quit.txt" "$work/vga.json" --board "$board" --pins "$pins" & pids+=($!)
echo '{"tag_name":"v9.9.9","html_url":"https://example.org/new","assets":[]}' > release.json
TISHTRYA_UPDATES="file://$work/release.json" window update "$root/app/tests/update.txt" & pids+=($!)
mkdir -p folders/nothing && cp -r "$root/tests/folder" folders
cp folders/folder/rtl/lamp.vhd folders/folder/rtl/parts/lamp_types.vhd folders
sed "s/downto count_t'high - 3/downto count_t'high - 3) xor \"1111\"/; s/\"1111\"));/\"1111\");/" folders/lamp.vhd > folders/lamp2.vhd
SIZE="1280 820" window folders "$root/app/tests/folders.txt" & pids+=($!)
mkdir signals && cp -r "$root/tests/folder" signals
SIZE="1280 820" window signals "$root/app/tests/signals.txt" & pids+=($!)
for size in "1280 820" "800 600"; do
    SIZE=$size window "tools_${size% *}" "$root/app/tests/tools.txt" "$work/vga.json" --board "$board" --pins "$pins" --mode compiled & pids+=($!)
done
failed=0
for p in "${pids[@]}"; do wait "$p" || failed=1; done

if [ -n "$pictures" ]; then
    for f in */*.png; do
        case $f in */again.png | */picture-*) ;; *) cp "$f" "$pictures/${f/\//-}" ;; esac
    done
fi
exit $failed
