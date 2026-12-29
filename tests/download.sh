#!/usr/bin/env bash
# Tests a finished command line program, on the system it is made for: it says the right
# version, calculates the right picture, and keeps a board that other commands can use.
# With WINDOW, that program shows a board too, and closes when asked.  Only on a Mac does it
# need a real screen.
#
#   tests/download.sh PROGRAM NETLIST [WINDOW]
#                                         NETLIST: of bench/designs/vga.vhd, made with
#                                         tishtrya netlist, so this needs no GHDL here
#
# Needs zig (or ZIG=/path/to/zig) on PATH.  On Windows it runs in the shell of Git.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
program=$(realpath "$1") netlist=$(realpath "$2") window=${3:+$(realpath "$3")}
work=$(mktemp -d)
cp "$netlist" "$work/vga.json"
cp "$root/boards/de0-cv.zon" "$work/board.zon"
cp "$root/bench/designs/vga.pins.zon" "$work/pins.zon"
cd "$work"
# Relative paths and names without /, because Windows and its shell write paths differently.
export TISHTRYA_HOME=home TISHTRYA_PROJECTS=made TISHTRYA_SOCKET=socket
# The window must not ask GitHub here.
export TISHTRYA_UPDATES=file:///nothing
trap '"$program" quit > /dev/null 2>&1 || true; cd /; rm -rf "$work" || true' EXIT

version=$(sed -n 's/^ *\.version = "\(.*\)",/\1/p' "$root/build.zig.zon")
"$program" version | tr -d '\r' | grep -Fx "Tishtrya $version"
for mode in changed compiled; do
    "$program" run vga.json 2500000 --board board.zon --pins pins.zon --press SW0@0-3 --mode $mode --picture $mode.png
    cmp $mode.png "$root/tests/expected/vga.png"
    echo "$mode: the picture is right"
done
"$program" open vga.json --board board.zon --pins pins.zon --no-window
"$program" pause
"$program" run 2 pictures
"$program" picture board.png
[ -s board.png ]
"$program" state
"$program" quit

if [ -n "$window" ]; then
    export TISHTRYA_SOCKET=socket2
    # SDL draws without a screen through EGL, which macOS does not have: a real window there.
    [ "$(uname)" = Darwin ] || export SDL_VIDEODRIVER=offscreen
    "$window" vga.json --board board.zon --pins pins.zon --mode compiled > window.txt 2>&1 &
    shown=$!
    for _ in $(seq 60); do "$program" state > /dev/null 2>&1 && break; sleep 1; done
    "$program" state || { cat window.txt; exit 1; }
    "$program" window shown.png
    [ -s shown.png ]
    "$program" quit
    wait $shown || { echo "the window ended with $?"; cat window.txt; exit 1; }
    echo "window: opened, drew and closed"
fi
echo "download: ok"
