#!/usr/bin/env bash
# Tests `tishtrya update` with the finished files of a release, on the system they are for:
# an old Tishtrya must only look when it should only look, must stay as it is if a download
# is damaged or has the wrong version, and must replace itself and the window.
# Nothing asks GitHub: a file says the same as GitHub would.
#
#   tests/update.sh FILES                 the folder with the files of the release
#
# Needs zig (or ZIG=/path/to/zig) on PATH.  On Windows it runs in the shell of Git.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
files=$(realpath "$1")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
version=$(sed -n 's/^ *\.version = "\(.*\)",/\1/p' "$root/build.zig.zon")

end=
case "$(uname)" in MINGW* | MSYS*) end=.exe ;; esac
# Windows and its shell write paths differently.
url() { if [ -n "$end" ]; then echo "file:///$(cygpath -m "$1")"; else echo "file://$1"; fi; }
sum() { if command -v sha256sum > /dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
says() { "$1" version | tr -d '\r'; }

release() { # VERSION FILE_OF_ANSWER [DIGEST]: what GitHub would say
    local f name first=1
    {
        printf '{"tag_name":"v%s","html_url":"https://example.org/new","assets":[' "$1"
        for f in "$files"/tishtrya*; do
            name=$(basename "$f")
            [ $first = 1 ] || printf ','
            first=0
            printf '{"name":"%s","browser_download_url":"%s","digest":"sha256:%s"}' "${name//$version/$1}" "$(url "$f")" "${3:-$(sum "$f")}"
        done
        printf ']}'
    } > "$2"
}

(cd "$root" && "${ZIG:-zig}" build -Dsay-version=0.0.1 --prefix "$work/built")
mkdir "$work/here"
old="$work/here/tishtrya$end" window="$work/here/tishtrya-window$end"
cp "$work/built/bin/tishtrya$end" "$old"
case "$(uname)" in
    # There it is an app, and stands where programs stand.
    Darwin) app="$work/home/Applications/Tishtrya.app" && mkdir -p "$app/Contents/MacOS" && window="$app/Contents/MacOS/tishtrya-window" ;;
esac
# It also says 0.0.1, and only that counts here.
cp "$old" "$window"
export TISHTRYA_HOME="$work/data"
[ "$(uname)" != Darwin ] || export HOME="$work/home"
unset APPDIR APPIMAGE
same() { [ "$(says "$old")" = "Tishtrya 0.0.1" ] && cmp "$old" "$work/built/bin/tishtrya$end" && cmp "$window" "$old"; }
clean() { [ -z "$(ls -A "$work/here" | grep -v "^tishtrya\(-window\)\?$end\$")" ] && [ -z "$(ls -A "$work/data")" ]; }

release "$version" "$work/right.json"
release "$version" "$work/damaged.json" "$(printf '0%.0s' $(seq 64))"
release 9.9.9 "$work/wrong.json"
release 0.0.1 "$work/nothing.json"

export TISHTRYA_UPDATES
TISHTRYA_UPDATES=$(url "$work/nothing.json")
"$old" update | grep -F "0.0.1 is the newest"
TISHTRYA_UPDATES=$(url "$work/right.json")
"$old" update --check < /dev/null | tee "$work/said"
grep -qF "Tishtrya $version is there, you have 0.0.1" "$work/said"
same && clean && echo "update: --check only looks"
for x in damaged wrong; do
    TISHTRYA_UPDATES=$(url "$work/$x.json")
    ! "$old" update < /dev/null > "$work/said" 2>&1
    tail -1 "$work/said"
    same && clean && echo "update: with a $x file everything stays"
done
grep -q "not the version\|cannot make\|does not start" "$work/said"
! TISHTRYA_UPDATES=http://example.org/x "$old" update 2>&1 | grep -v "not a safe address"

TISHTRYA_UPDATES=$(url "$work/right.json")
# An agent: it looks first, and installs when the person agreed.
ask() { printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}' "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"update\",\"arguments\":$1}}" | "$old" mcp; }
cp "$old" "$work/kept$end"
ask '{}' | tee "$work/said" | grep -q "Ask the person" && ! grep -q '"isError":true' "$work/said"
same && clean && echo "update: an agent looks"
ask '{"install":true}' > "$work/said"
grep -q "is now $version" "$work/said" || { cat "$work/said"; exit 1; }
[ "$(says "$old")" = "Tishtrya $version" ]
[ "$("$window" --version | tr -d '\r')" = "Tishtrya $version" ]
echo "update: an agent installs"
"$old" update | grep -F "$version is the newest"

# The same from the command line, only the program itself.
rm -rf "${app:-$window}"
rm "$old" && cp "$work/kept$end" "$old"
"$old" update < /dev/null
[ "$(says "$old")" = "Tishtrya $version" ]
[ -n "$end" ] || clean
echo "update: ok"
