#!/usr/bin/env bash
# Runs the unit tests, then for every design in bench/designs:
#   1. makes the netlist from VHDL,
#   2. simulates that same netlist file and compares it with GHDL on every clock,
#   3. loads it with tishtrya and compares the report with tests/expected/,
#   4. runs it in the engine, in every mode, and compares that with GHDL too.
#      Then it predicts the state 500 clocks ahead, again and again.
#      The same on every GPU here, and also with CUDA if there is nvcc (or NVCC=...).
#      Without a GPU, a Vulkan driver that calculates on the processor takes its place.
#   5. does that once more on a board, if the design has a pins file, and
#      compares a picture of its screen with tests/expected/.  Then a recording
#      is played twice.
# It also tests the command line and the agent server on an open board, the formulas of tests/formulas.vhd, and a design without one.
# Last, it compares every kind of cell with the models that come with Yosys.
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
export ZIG="${ZIG:-zig}"
export XDG_CACHE_HOME="$work/cache" # always build compiled designs afresh
"${ZIG}" build test &
unit_tests=$!
"${ZIG}" build -Doptimize=ReleaseSafe
wait $unit_tests
echo "unit tests: ok"
[ "${1:-}" != --update ] || update=1
gpus=()
for name in nvidia amd intel llvmpipe; do
    # The last one is slow, so only if there is nothing else.
    [ $name != llvmpipe ] || [ ${#gpus[@]} -eq 0 ] || continue
    if "$root/zig-out/bin/tishtrya" gpus | grep -v "too old" | grep -qi $name; then gpus+=($name); fi
done
if nvidia-smi -L > /dev/null 2>&1 && command -v "${NVCC:-nvcc}" > /dev/null; then gpus+=(cuda); fi
if [ ${#gpus[@]} -gt 0 ]; then
    gpu=1
    export TISHTRYA_GPU=${gpus[0]}
    echo "GPU: ${gpus[*]}"
else
    echo "GPU: SKIPPED, no driver with Vulkan here"
fi

# Runs a design on each GPU, or only on those in $only.  All must write the same trace or
# picture.  The first 4096 clocks always run on the CPU, so this also checks that the GPU
# really had something to do.
on_gpu() {
    local name file='' i first=''
    for ((i = 1; i < $#; i++)); do
        case ${!i} in --trace | --picture) i=$((i + 1)) && file=${!i} ;; esac
    done
    # shellcheck disable=SC2068
    for name in ${only:-${gpus[@]}}; do
        "$root/zig-out/bin/tishtrya" run "$@" --mode gpu --gpu "$name" 2> gpu.txt || { cat gpu.txt; return 1; }
        grep '^GPU: [1-9][0-9]* pieces in' gpu.txt | sed "s/^GPU:/GPU: $name,/" || return 1
        grep -q '^GPU: [1-9]' gpu.txt || { cat gpu.txt; return 1; }
        [ -n "$file" ] || continue
        if [ -z "$first" ]; then first="$file.first" && cp "$file" "$first"; else cmp "$first" "$file"; fi
    done
}

check() {
    local d=$1 vhd="$root/bench/designs/$1.vhd"
    mkdir "$work/$d" && cd "$work/$d"
    "$root/zig-out/bin/tishtrya" netlist dut dut.json "$vhd"
    ghdl -a --std=08 "$vhd" "$root/bench/tb.vhd"
    ghdl -e --std=08 tb
    ghdl -r --std=08 tb -gCYCLES=$clocks -gTRACE=vhdl.trace > /dev/null
    yosys -q -p "read_json dut.json; opt_clean; write_verilog -noattr dut.v"
    if [ "$d" = load ]; then
        # Verilog loads only when loading begins.  In VHDL, and in the netlist, the
        # register follows the value until it ends, so say that too.  "always @*" waits for
        # a change, so a load that is there from the start needs a line of its own.
        awk '/always @\(.*, / { print; getline; print; sub(/^ +/, ""); follow = follow "  initial #1 " $0 "\n  always @* " $0 "\n"; next }
            /^endmodule/ { printf "%s", follow } { print }' dut.v > follow.v
        [ "$(grep -c 'always @\* if' follow.v)" -eq 3 ]
        mv follow.v dut.v
    fi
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
    local mode
    for mode in "--mode everything" "--mode changed" "--mode changed --rewind 777" \
        "--mode compiled" "--mode compiled --group 2 --rewind 777"; do
        # shellcheck disable=SC2086
        "$root/zig-out/bin/tishtrya" run dut.json $clocks --random stim --set rst=0 --set rst=1@0-3 \
            --outputs q --skip 4 --trace engine.trace $mode
        cmp vhdl.trace engine.trace
    done
    # Its three state machines must be found, or it tests nothing.
    if [ "$d" = gates ]; then
        grep -c 'fn read_gate' "$XDG_CACHE_HOME"/tishtrya/*/design.zig | grep -q ':3$' || { echo "no gates found"; return 1; }
    fi
    # Predictions must not disturb the run.  All must be right, except for memory:
    # nobody can predict random writes, so there all wrong ones must be noticed.
    local right="32 of 32"
    [ "$d" != memory ] || right="0 of 32"
    # Some registers of this one change for the first time after the predictor has begun.
    [ "$d" != gates ] || right="29 of 32"
    for mode in changed compiled; do
        "$root/zig-out/bin/tishtrya" run dut.json $clocks --random stim --set rst=0 --set rst=1@0-3 \
            --outputs q --skip 4 --trace engine.trace --mode $mode --predict 500 2> predict.txt
        cmp vhdl.trace engine.trace
        grep "^$right predictions right" predict.txt || { cat predict.txt; return 1; }
    done
    # Many pieces of time at once.  A short run would end before they begin, but
    # --threads waits for them.
    local many
    "$root/zig-out/bin/tishtrya" run dut.json $clocks --random stim --set rst=0 --set rst=1@0-3 \
        --set rst=1@9000-9002 --outputs q --skip 4 --trace one.trace --mode compiled --threads 1
    for many in "--threads 3 --piece 200" "--threads 8 --piece 1111"; do
        # shellcheck disable=SC2086
        "$root/zig-out/bin/tishtrya" run dut.json $clocks --random stim --set rst=0 --set rst=1@0-3 \
            --set rst=1@9000-9002 --outputs q --skip 4 --trace engine.trace --mode compiled $many 2> pieces.txt
        cmp one.trace engine.trace
        grep '^[1-9][0-9]* pieces of' pieces.txt || { cat pieces.txt; return 1; }
        # shellcheck disable=SC2086
        "$root/zig-out/bin/tishtrya" run dut.json $clocks --random stim --set rst=0 --set rst=1@0-3 \
            --outputs q --skip 4 --trace engine.trace --mode compiled $many
        cmp vhdl.trace engine.trace
    done
    if [ -n "${gpu:-}" ]; then
        # 100 pieces do not fill the last block of threads
        on_gpu dut.json $clocks --random stim --set rst=0 --set rst=1@0-3 --set rst=1@9000-9002 \
            --outputs q --skip 4 --trace engine.trace --threads 100 --piece 150
        cmp one.trace engine.trace
        on_gpu dut.json $clocks --random stim --set rst=0 --set rst=1@0-3 \
            --outputs q --skip 4 --trace engine.trace --threads 32 --piece 333
        cmp vhdl.trace engine.trace
    fi
    # The same clock and reset, now through a board.
    local pins="$root/bench/designs/$d.pins.zon" board="$root/boards/de0-cv.zon"
    if [ -f "$pins" ]; then
        "$root/zig-out/bin/tishtrya" board dut.json "$board" "$pins"
        "$root/zig-out/bin/tishtrya" run dut.json $clocks --random stim --board "$board" --pins "$pins" \
            --press SW0@0-3 --outputs q --skip 4 --trace engine.trace --rewind 777
        cmp vhdl.trace engine.trace
        # A Quartus file must give the same connections as our own pins file.
        diff <("$root/zig-out/bin/tishtrya" board dut.json "$board" "$pins") \
            <("$root/zig-out/bin/tishtrya" board dut.json "$board" "$root/tests/$d.qsf")
        # Its second picture.  The expected one was compared with vga_probe, a
        # monitor written in VHDL, in GHDL.  Rewinding must not change it.
        "$root/zig-out/bin/tishtrya" run dut.json 2500000 --board "$board" --pins "$pins" \
            --press SW0@0-3 --mode compiled --rewind 500000 --picture picture.png
        cmp picture.png "$root/tests/expected/$d.png"
        "$root/zig-out/bin/tishtrya" run dut.json 2500000 --board "$board" --pins "$pins" \
            --press SW0@0-3 --mode compiled --threads 4 --piece 7000 --picture many.png
        cmp many.png "$root/tests/expected/$d.png"
        if [ -n "${gpu:-}" ]; then
            on_gpu dut.json 2500000 --board "$board" --pins "$pins" --press SW0@0-3 --threads 1000 --picture gpu.png
            cmp gpu.png "$root/tests/expected/$d.png"
        fi
        # A recording, played twice in one go, must give the same answers and
        # picture both times, in every mode, and with many pieces at once.
        local mode play="$root/tests/play.jsonl"
        for mode in everything changed "compiled --threads 1" "compiled --threads 4 --piece 3000" ${gpu:+gpu}; do
            # shellcheck disable=SC2086
            { cat "$play"; echo '{"do":"load","name":"start"}'; tail -n +5 "$play"; } |
                "$root/zig-out/bin/tishtrya" serve dut.json --board "$board" --pins "$pins" --mode $mode > "$mode.answers"
            [ "$(grep -c '"ok":true' "$mode.answers")" -eq 15 ]
            cmp <(sed -n 5,9p "$mode.answers") <(sed -n 11,15p "$mode.answers")
            cmp play.png "$root/tests/expected/$d.png"
            cmp everything.answers "$mode.answers"
        done
        # Buttons pressed and released, and a jump back, while many pieces run.
        for mode in "compiled --threads 1" "compiled --threads 4 --piece 3000" ${gpu:+gpu}; do
            # shellcheck disable=SC2086
            "$root/zig-out/bin/tishtrya" serve dut.json --board "$board" --pins "$pins" --mode $mode \
                < "$root/tests/buttons.jsonl" > "buttons $mode.answers"
            cmp "buttons compiled --threads 1.answers" "buttons $mode.answers"
        done
        [ "$(grep -c '"ok":true' "buttons compiled --threads 1.answers")" -eq "$(wc -l < "$root/tests/buttons.jsonl")" ]
    fi
}

check_cells() {
    mkdir "$work/cells$1" && cd "$work/cells$1"
    SEED=$1 "$root/tests/cells.sh" > cells.v
    "$root/tests/cells_tb.sh" cells.v 8000 > cells_tb.v
    # Without simplifying, so that every cell stays as it was written.
    yosys -q -p "read_verilog -icells cells.v; hierarchy -top cells; proc mem_*; proc -noopt cells
        flatten -noscopeinfo; memory_collect; clean; write_json cells.json"
    iverilog -g2012 -s cells_tb -o cells cells_tb.v cells.v "$(yosys-config --datdir)/simlib.v"
    vvp -n cells > /dev/null
    local mode modes=()
    for mode in everything changed compiled "compiled --group 7"; do
        # shellcheck disable=SC2086
        ( "$root/zig-out/bin/tishtrya" run cells.json 8000 --random stim --mode $mode --trace "$mode.trace" &&
            awk -f "$root/tests/compare.awk" cells.trace "$mode.trace" ) &
        modes+=($!)
    done
    for mode in "${modes[@]}"; do wait "$mode"; done
    if [ -n "${gpu:-}" ]; then
        # On the processor this takes almost 4 GB each time, so one set after the other.
        if [ "${gpus[0]}" = llvmpipe ]; then exec 9> "$work/turn" && flock 9; fi
        on_gpu cells.json 8000 --random stim --trace gpu.trace --threads 64 --piece 128
        if [ "${gpus[0]}" = llvmpipe ]; then exec 9>&-; fi
        awk -f "$root/tests/compare.awk" cells.trace gpu.trace
    fi
}

# Digits that share their wires, with a board file made from a .ucf file.
check_digits() {
    mkdir "$work/digits" && cd "$work/digits"
    "$root/zig-out/bin/tishtrya" netlist dut dut.json "$root/tests/digits.vhd"
    "$root/zig-out/bin/tishtrya" import "$root/tests/digits.ucf" board.zon
    local mode
    for mode in everything changed compiled; do
        printf '%s\n' '{"do":"run","clocks":100}' '{"do":"look"}' '{"do":"press","name":"btn"}' '{"do":"run","clocks":2345}' '{"do":"look"}' |
            "$root/zig-out/bin/tishtrya" serve dut.json --board board.zon --mode $mode > $mode.txt
        grep '"digit0":"0","digit1":"0","digit2":"C.","digit3":"-"' $mode.txt
        grep '"digit0":"1","digit1":"0","digit2":"C.","digit3":"-"' $mode.txt
    done
}

# Older VHDL, and logic that can never settle.
# The command line, with a host without a window: from a new project to a press that moves
# something, with and without mistakes.
check_cli() {
    mkdir "$work/cli" && cd "$work/cli"
    export TISHTRYA_HOME="$work/cli/home" TISHTRYA_PROJECTS="$work/cli/made" TISHTRYA_SOCKET="$work/cli/socket"
    t() { timeout 60 "$root/zig-out/bin/tishtrya" "$@"; }
    says() { # TEXT COMMAND...: it succeeds and says that
        local text=$1
        shift
        t "$@" > said.txt 2>&1 || { echo "failed: $*"; cat said.txt; return 1; }
        grep -qi -- "$text" said.txt || { echo "\"$text\" is missing after: $*"; cat said.txt; return 1; }
    }
    refuses() { # TEXT COMMAND...
        local text=$1
        shift
        if t "$@" > said.txt 2>&1; then echo "not refused: $*"; cat said.txt; return 1; fi
        grep -qi -- "$text" said.txt || { echo "\"$text\" is missing after: $*"; cat said.txt; return 1; }
    }
    "$root/zig-out/bin/tishtrya" host > host.txt 2>&1 &
    cli_host=$!
    trap "kill $cli_host 2> /dev/null || true" EXIT
    for _ in $(seq 100); do [ -S socket ] && break; sleep 0.05; done
    says 'no projects yet' projects
    refuses 'no project is open' state
    says 'is open' new "Ball game" --example screen
    refuses 'already exists' new "Ball game"
    [ -s made/ball-game/ball_game.vhd ]
    says 'done' pause
    says 'stands still' state
    says 'done' run 2 pictures
    says 'saved' picture a.png
    says 'done' press KEY2 --for 100ms
    says 'saved' picture b.png
    ! cmp -s a.png b.png
    says 'done' back 1000
    # The square was moved, and going back undoes that.
    t read left > moved.txt
    says 'done' remember
    says 'done' press KEY3 --for 100ms
    t read left > again.txt
    ! cmp -s moved.txt again.txt
    says 'done' go-back
    t read left | cmp - moved.txt
    says 'waves' watch x VGA_HS
    says 'x' waves x --before 5 --after 5
    says "done" set KEY3 on
    says "KEY3" state
    says "done" set KEY3 off
    refuses 'KEY7' press KEY7
    refuses 'no signal' read nothing
    refuses 'no command' prss KEY1
    refuses 'window' window x.png
    # Boards
    says 'digits' board add "$root/tests/digits.ucf"
    says '1.0 MHz' boards
    refuses 'clock' board use digits
    says 'Terasic' state
    says 'is in the list' board new Other --buttons 2 --leds 4 --mhz 12
    says 'done' board remove other
    # Parts that are the wrong way round
    refuses 'nothing' board fix --low nothing
    says 'KEY' state
    says 'done' board fix --high KEY --paused
    says 'is open' open "$root"/tests/digits.{vhd,ucf} --paused
    says 'done' run 100ms
    shown() { t look | sed -n 's/^digits *//p' | tr -d '.'; } # -C00, and the point stands behind its digit
    shown > right.txt
    says 'done' board fix --first-digit other --paused
    says 'done' run 100ms
    shown | rev | cmp - right.txt
    [ "$(tr -d ' ' < right.txt | wc -c)" -gt 3 ]
    # What a board would be, before the design is open, and corrections on the way
    says 'digits from left to right' setup "$root"/tests/digits.{vhd,ucf}
    says 'is open' open "$root"/tests/digits.vhd --board "$root/tests/digits.ucf" --first-digit left --paused
    says 'known board' setup "$root"/tests/digits.{vhd,ucf}
    says 'is open' open "$root"/tests/digits.vhd --board "$root/tests/digits.ucf" --first-digit right --paused
    # An edge inside the edge of another signal
    says 'is open' open "$root/tests/stands.vhd" --paused
    says 'stands' state
    says 'done' run 500
    says 'never happens' advice
    # The programs of others
    says 'yosys' tools
    refuses 'there is no ghdl in' settings --ghdl /nowhere
    says 'done' settings --ghdl "$(dirname "$(command -v ghdl)")"
    says 'is open' build
    says 'done' settings --ghdl auto
    says 'is open' open "Ball game"
    refuses 'no added board' board remove other
    # A file that the design reads: it is found in the folder above, and a new one is noticed
    cp -r "$root/tests/program" program
    says 'is open' open program/rtl/lamps.vhd --paused
    says 'done' run 3
    says 'led.*4' read led
    says 'done' run 2ms
    sleep 1
    printf '%s\n' 10000000 01000000 00100000 00010000 > program/program.data
    # Without asking for it, by the thread that looks at the files all the time
    for _ in $(seq 60); do t do '{"do":"status"}' | grep -q '"files_changed":true' && break; sleep 0.05; done
    says '"files_changed":true' do '{"do":"status"}'
    says 'is open' build --paused
    says 'done' run 3
    says 'led.*32' read led
    mv program/program.data elsewhere.data
    refuses 'folders above' build
    says 'is open' open "Ball game"
    # A mistake in the VHDL, and its repair
    cp made/ball-game/ball_game.vhd good.vhd
    sed 's/^begin/begin nonsense/' good.vhd > made/ball-game/ball_game.vhd
    refuses 'ball_game.vhd:' build
    says 'Terasic' state
    cp good.vhd made/ball-game/ball_game.vhd
    says 'is open' build
    # The GPU that was chosen is the one that is used.
    if [ -n "${gpu:-}" ]; then
        says "$TISHTRYA_GPU" gpus
        says 'done' settings --gpu "$TISHTRYA_GPU" --mode gpu
        says 'on the graphics card (.*'"$TISHTRYA_GPU" build
        refuses 'there is no GPU "nonsense" here' settings --gpu nonsense
        says 'done' settings --gpu auto --mode auto
        says 'is open' build
    fi
    says '"ok":true' state --json
    says 'press KEY2' log
    says 'done' close
    says 'Ball game' projects
    says 'done' forget "Ball game"
    refuses 'no project called' forget "Ball game"
    says 'is open' open "$root/tests/digits.vhd" "$root/tests/digits.ucf"
    says 'done' quit
    wait $cli_host
}

# The same board for an AI agent, over the Model Context Protocol: an old client, which begins
# with `initialize`, and a new one, whose every message says its version.
check_agent() {
    mkdir "$work/agent" && cd "$work/agent"
    export TISHTRYA_HOME="$PWD/home" TISHTRYA_PROJECTS="$PWD/made" TISHTRYA_SOCKET="$PWD/socket"
    coproc agent { exec "$root/zig-out/bin/tishtrya" mcp --no-window 2> agent.err; }
    agent_pid=$agent_PID
    trap '"$root/zig-out/bin/tishtrya" quit > /dev/null 2>&1; kill $agent_pid 2> /dev/null || true' EXIT
    local number=0 meta='' taken_back=none
    ask() { # TEXT METHOD PARAMS: the answer has that text
        number=$((number + 1))
        echo "{\"jsonrpc\":\"2.0\",\"id\":$number,\"method\":\"$2\",\"params\":{$3}}" >&"${agent[1]}"
        local line=''
        while read -r -t 60 -u "${agent[0]}" line; do
            [[ $line == *"\"id\":$taken_back,"* ]] && { echo "an answer that nobody wants: ${line:0:300}"; return 1; }
            [[ $line == *"\"id\":$number,"* ]] && break
        done
        [[ $line == *"$1"* ]] || { echo "\"$1\" is missing after: $2 $3"; echo "${line:0:600}"; return 1; }
    }
    tool() { ask "$1" tools/call "\"name\":\"$2\",\"arguments\":{$3}$meta"; }
    ask '"code":-32602' tools/list ''
    ask '"protocolVersion":"2025-06-18"' initialize '"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}'
    echo '{"jsonrpc":"2.0","method":"notifications/initialized"}' >&"${agent[1]}"
    ask '"name":"commands"' tools/list ''
    ask '"code":-32601' nonsense ''
    tool 'no board is open' run '"for":"1ms"'
    tool 'Terasic DE0-CV' commands '"lines":["boards"]'
    tool 'is open' new_project '"name":"Agent game","example":"screen"'
    tool 'agent_game.vhd' state ''
    tool 'Stands still at clock 0 ' state ''
    tool '"type":"image"' run '"for":"3 pictures","picture":true'
    tool 'at clock' press '"name":"KEY3","for":"100ms"'
    tool 'left = ' signals '"read":["left"]'
    tool 'left' waves '"signals":["left"],"before":5'
    tool '2 commands after it were not' commands '"lines":["run 5","prss KEY1","state","state"]'
    tool '"isError":true' press '"name":"KEY9"'
    # The command line sees what the agent did.
    "$root/zig-out/bin/tishtrya" log | grep -q '^agent .*press KEY3 --for 100ms'
    meta=',"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}'
    ask '"resultType":"complete"' server/discover "${meta:1}"
    ask '"code":-32022' server/discover '"_meta":{"io.modelcontextprotocol/protocolVersion":"1900-01-01"}'
    tool '"resultType":"complete"' build ''
    # The answer to a call that was taken back must not come.
    number=$((number + 1))
    echo "{\"jsonrpc\":\"2.0\",\"id\":$number,\"method\":\"tools/call\",\"params\":{\"name\":\"run\",\"arguments\":{\"for\":\"9000s\"}$meta}}" >&"${agent[1]}"
    sleep 0.5
    echo "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":$number}}" >&"${agent[1]}"
    taken_back=$number
    tool 'Stands still' state ''
    # It ends when the client is gone.
    exec {agent[1]}>&-
    timeout 5 tail --pid=$agent_pid -f /dev/null
    [ ! -s agent.err ]
    HOME="$PWD/person" "$root/zig-out/bin/tishtrya" skills > /dev/null
    [ -s person/.claude/skills/tishtrya/SKILL.md ] && [ -s person/.agents/skills/vhdl-for-boards/references/vga.md ]
}

# GHDL before 2026-12-27 cannot read x**2.  Then the same product is written out.
old_vhd="$work/older.vhd"
cp "$root/tests/older.vhd" "$old_vhd"
"$root/zig-out/bin/tishtrya" netlist dut "$work/older.json" "$old_vhd" > "$work/older.said" 2>&1 || true
if grep -q 'non-constant exponentiation' "$work/older.said"; then
    echo "x**2: SKIPPED, this GHDL is too old for it"
    sed -i 's/(x - 7) \*\* 2/(x - 7) * (x - 7)/' "$old_vhd"
    ! cmp -s "$root/tests/older.vhd" "$old_vhd"
fi

check_older() {
    mkdir "$work/older" && cd "$work/older"
    "$root/zig-out/bin/tishtrya" netlist dut dut.json "$old_vhd" 2> warning.txt
    grep 'older.vhd:.*flag' warning.txt
    grep -A 1 'nothing reads them' warning.txt | grep '^  older.vhd:24: "forgotten"$'
    "$root/zig-out/bin/tishtrya" import "$root/tests/older.ucf" board.zon --mhz 24
    printf '%s\n' '{"do":"run","clocks":100}' '{"do":"look"}' |
        "$root/zig-out/bin/tishtrya" serve dut.json --board board.zon > look.txt
    grep '"digit0":"7","digit1":"3"' look.txt
    if "$root/zig-out/bin/tishtrya" netlist dut loop.json "$root/tests/loop.vhd" 2> loop.txt; then return 1; fi
    grep 'never settles' loop.txt
    grep '^  loop.vhd:13$' loop.txt
}

# A register that feeds itself without a clock makes one step per clock of the board, in
# every mode, and the user is told.
check_spin() {
    mkdir "$work/spin" && cd "$work/spin"
    "$root/zig-out/bin/tishtrya" netlist dut dut.json "$root/tests/spin.vhd" 2> warning.txt
    grep '^  spin.vhd:17$' warning.txt
    local mode
    for mode in everything changed "compiled --threads 1"; do
        # shellcheck disable=SC2086
        "$root/zig-out/bin/tishtrya" run dut.json 12 --set go=1 --set go=0@3-6 --mode $mode --trace short.trace
        [ "$(tr '\n' ' ' < short.trace)" = "00 10 20 30 31 32 33 34 44 54 64 74 " ]
    done
    local inputs="--set go=1 --set go=0@3-6 --set go=0@20000-30000"
    # shellcheck disable=SC2086
    "$root/zig-out/bin/tishtrya" run dut.json 50000 $inputs --mode compiled --threads 1 --trace one.trace
    # shellcheck disable=SC2086
    "$root/zig-out/bin/tishtrya" run dut.json 50000 $inputs --mode compiled --threads 4 --piece 1000 --trace many.trace
    cmp one.trace many.trace
    if [ -n "${gpu:-}" ]; then
        # shellcheck disable=SC2086
        on_gpu dut.json 50000 $inputs --threads 32 --piece 333 --trace gpu.trace
        cmp one.trace gpu.trace
    fi
}

# Balls that move teach the predictor a group that is too wide.  The counter in it must
# still have a formula, or nearly every piece is wrong from then on.
check_wide() {
    mkdir "$work/wide" && cd "$work/wide"
    "$root/zig-out/bin/tishtrya" netlist dut dut.json "$root/tests/wide.vhd"
    "$root/zig-out/bin/tishtrya" run dut.json 3000000 --mode compiled --threads 1 --trace one.trace
    [ -z "${gpu:-}" ] && return
    on_gpu dut.json 3000000 --trace gpu.trace
    cmp one.trace gpu.trace
    # The balls move 59 times.
    only=$TISHTRYA_GPU on_gpu dut.json 60000000 > long.txt
    cat long.txt
    [ "$(sed -n 's/^GPU: .* batches, \([0-9]*\) wrong.*/\1/p' long.txt)" -le 150 ]
    [ "$(sed -n 's/^GPU: .* \([0-9]*\) pieces.*/\1/p' long.txt)" -ge 1000 ]
}

# Exactly `dx` may be found.  The outputs must stay the same, no more pieces of time are
# wrong, and whoever asks for `dx` gets the right value or null, never a wrong one.
check_fleeting() {
    mkdir "$work/fleeting" && cd "$work/fleeting"
    "$root/zig-out/bin/tishtrya" netlist dut dut.json "$root/tests/fleeting.vhd"
    grep -c '^  "tishtrya_fleeting": \["[^,]*"\],$' dut.json
    sed 2d dut.json > plain.json
    local tool="$root/zig-out/bin/tishtrya" mode x wrong=() inputs="--set stop=0 --set stop=1@700000-900000"
    # shellcheck disable=SC2086
    "$tool" run dut.json 1000000 $inputs --mode compiled --threads 1 --trace one.trace
    for x in plain dut; do
        # shellcheck disable=SC2086
        "$tool" run $x.json 1000000 $inputs --mode compiled --threads 4 --piece 700 --trace many.trace 2> many.txt
        cmp one.trace many.trace
        cat many.txt
        wrong+=("$(sed -n 's/^.* pieces of .*, \([0-9]*\) wrong.*/\1/p' many.txt)")
    done
    # A register that is not predicted must not spoil the formulas of the others.
    [ "${wrong[1]}" -le $((wrong[0] + 20)) ]
    if [ -n "${gpu:-}" ]; then
        # shellcheck disable=SC2086
        on_gpu dut.json 1000000 $inputs --trace gpu.trace
        cmp one.trace gpu.trace
    fi
    local name ask
    name=$(echo '{"do":"signals","match":"dx"}' | "$tool" serve dut.json | grep -o '"[a-z0-9_]*dx"')
    ask="{\"do\":\"read\",\"signals\":[$name,\"x\"]}"
    # After "load", nothing is known about the time before.
    printf '%s\n' '{"do":"run","clocks":2000000}' '{"do":"save","name":"a"}' "$ask" '{"do":"run","clocks":1234567}' "$ask" \
        '{"do":"set","name":"stop","value":1}' '{"do":"run","clocks":3000}' "$ask" '{"do":"load","name":"a"}' "$ask" \
        '{"do":"run","clocks":500000}' "$ask" > commands.jsonl
    for mode in "compiled --threads 1" "compiled --threads 4 --piece 3000" ${gpu:+gpu}; do
        # shellcheck disable=SC2086
        "$tool" serve dut.json --mode $mode < commands.jsonl | grep values > "$mode.answers"
        cat "$mode.answers"
        [ "$(wc -l < "$mode.answers")" -eq 5 ]
        # All others must be the same as without pieces.
        diff "compiled --threads 1.answers" "$mode.answers" > different.txt || [ "$(grep '^>' different.txt | grep -vc ':null,"x"')" -eq 0 ]
        # The first two and the last can be found out.
        [ "$(sed -n '1p;2p;5p' "$mode.answers" | grep -c null)" -eq 0 ]
    done
    grep -q null "compiled --threads 4 --piece 3000.answers"
}

# A register without a formula: nothing may go wrong, and predicting must stop to jump.
# What was learned must be used by the second run.
check_chaos() {
    mkdir "$work/chaos" && cd "$work/chaos"
    "$root/zig-out/bin/tishtrya" netlist dut dut.json "$root/tests/chaos.vhd"
    local i
    "$root/zig-out/bin/tishtrya" run dut.json 1000000 --clock clk --mode compiled --threads 1 --trace one.trace
    for i in 1 2; do
        "$root/zig-out/bin/tishtrya" run dut.json 1000000 --clock clk --mode compiled --threads 4 --piece 5000 \
            --trace many.trace 2> many.txt
        cmp one.trace many.trace
        grep '^[1-9][0-9]* pieces of .*, [0-9] wrong' many.txt || { cat many.txt; return 1; }
        ls "$XDG_CACHE_HOME"/tishtrya/learned/* > /dev/null
    done
}

# Jumps with formulas must end exactly where running every clock ends.  Its design
# has one register for every kind of formula.
check_formulas() {
    mkdir "$work/formulas" && cd "$work/formulas"
    "$root/zig-out/bin/tishtrya" netlist dut dut.json "$root/tests/formulas.vhd"
    local inputs="--set rst=0 --set rst=1@0-3 --set fast=0 --set fast=1@7000000-7400000 --mode compiled" ahead
    # shellcheck disable=SC2086
    "$root/zig-out/bin/tishtrya" run dut.json 8000000 $inputs --threads 1 --trace /dev/stdout | sha256sum > one.sum &
    # shellcheck disable=SC2086
    "$root/zig-out/bin/tishtrya" run dut.json 8000000 $inputs --threads 4 --piece 7000 --trace /dev/stdout | sha256sum > many.sum &
    for ahead in 997 9999 70000; do
        # shellcheck disable=SC2086
        "$root/zig-out/bin/tishtrya" run dut.json 9000000 $inputs --predict $ahead 2> "$ahead.txt" &
    done
    wait
    cmp one.sum many.sum
    for ahead in 997 9999 70000; do
        cat "$ahead.txt"
        grep -q '^[1-9][0-9]* jumps with formulas' "$ahead.txt"
        grep -q 'random: xor of bits, every 1 clocks' "$ahead.txt"
        grep -q 'line: repeats after 50000 clocks' "$ahead.txt"
        grep -q 'slow: changes by 1 in 2 clocks' "$ahead.txt"
        grep -q 'dice: xor of bits, every 2 clocks' "$ahead.txt"
        grep -q 'timer: changes by 1 in 1 clocks' "$ahead.txt"
        grep -q 'down: changes by -1 in 1 clocks' "$ahead.txt"
        grep -q 'ball: changes at most 1 times in 50000 clocks' "$ahead.txt"
        grep -q 'ticks: waits for another one' "$ahead.txt"
        # Three registers become runners after three mistakes.  Nothing else may be
        # wrong, not even once.  Only `coin` may be, when it begins to move again.
        [ "$(grep -c 'wrong 3 times: .*, now predicted$' "$ahead.txt")" -eq "$(grep 'wrong' "$ahead.txt" | grep -vc ' coin, ')" ]
        ! grep -q "wrong \([3-9]\|[0-9][0-9]\+\) times: coin, " "$ahead.txt"
    done
}

designs=() pids=() failed=0
for f in bench/designs/*.vhd; do
    d=$(basename "$f" .vhd)
    designs+=("$d")
    ( set -e; check "$d" ) > "$work/$d.log" 2>&1 &
    pids+=($!)
done
( set -e; check_formulas ) > "$work/formulas.log" 2>&1 &
formulas=$!
( set -e; check_chaos ) > "$work/chaos.log" 2>&1 &
chaos=$!
( set -e; check_digits ) > "$work/digits.log" 2>&1 &
digits=$!
( set -e; check_cli ) > "$work/cli.log" 2>&1 &
cli=$!
( set -e; check_agent ) > "$work/agent.log" 2>&1 &
agent_check=$!
( set -e; check_older ) > "$work/older.log" 2>&1 &
older=$!
( set -e; check_spin ) > "$work/spin.log" 2>&1 &
spin=$!
( set -e; check_fleeting ) > "$work/fleeting.log" 2>&1 &
fleeting=$!
( set -e; check_wide ) > "$work/wide.log" 2>&1 &
wide=$!
cell_pids=()
for seed in 1 2 3; do
    ( set -e; check_cells $seed ) > "$work/cells$seed.log" 2>&1 &
    cell_pids+=($!)
done
for i in "${!designs[@]}"; do
    if wait "${pids[$i]}"; then
        echo "${designs[$i]}: netlist same as VHDL on every clock, report ok, engine ok"
    else
        echo "${designs[$i]}: FAILED"
        sed 's/^/    /' "$work/${designs[$i]}.log" | tail -20
        failed=1
    fi
done

if wait $formulas; then
    echo "formulas: jumps end where running every clock ends"
else
    echo "formulas: FAILED"
    sed 's/^/    /' "$work/formulas.log" | tail -20
    failed=1
fi

if wait $chaos; then
    echo "chaos: what has no formula is noticed"
else
    echo "chaos: FAILED"
    sed 's/^/    /' "$work/chaos.log" | tail -20
    failed=1
fi

if wait $digits; then
    echo "digits: right, although they share their wires"
else
    echo "digits: FAILED"
    sed 's/^/    /' "$work/digits.log" | tail -20
    failed=1
fi

if wait $cli; then
    echo "command line: makes, runs, breaks and repairs a project"
else
    echo "command line: FAILED"
    sed 's/^/    /' "$work/cli.log" | tail -20
    failed=1
fi

if wait $agent_check; then
    echo "agent: plays over MCP with old and new clients, and takes a run back"
else
    echo "agent: FAILED"
    sed 's/^/    /' "$work/agent.log" | tail -20
    failed=1
fi

if wait $older; then
    echo "older VHDL: accepted, and a loop is explained"
else
    echo "older VHDL: FAILED"
    sed 's/^/    /' "$work/older.log" "$work"/older/*.txt | tail -20
    failed=1
fi

if wait $fleeting; then
    echo "fleeting: only what never matters is left out, and nobody gets a wrong value"
else
    echo "fleeting: FAILED"
    sed 's/^/    /' "$work/fleeting.log" | tail -20
    failed=1
fi

if wait $wide; then
    echo "wide: a counter in a group that is too wide keeps its formula"
else
    echo "wide: FAILED"
    sed 's/^/    /' "$work/wide.log" | tail -20
    failed=1
fi

if wait $spin; then
    echo "spin: a register that feeds itself makes one step per clock"
else
    echo "spin: FAILED"
    sed 's/^/    /' "$work/spin.log" "$work"/spin/*.txt | tail -20
    failed=1
fi

for seed in 1 2 3; do
    if wait "${cell_pids[$((seed - 1))]}"; then
        echo "all kinds of cells, set $seed: engine same as the Yosys models"
    else
        echo "cells, set $seed: FAILED"
        sed 's/^/    /' "$work/cells$seed.log" | tail -20
        failed=1
    fi
done
exit $failed
