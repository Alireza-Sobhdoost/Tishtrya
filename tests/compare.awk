# Compares two traces, value by value:  awk -f compare.awk REFERENCE TRACE
# An undefined digit (x or z) in the reference matches anything, because the
# engine only knows 0 and 1.  Line 1 is skipped: at time 0, Icarus sees the
# clock go from undefined to 0 as a falling edge.
function same(want, got,   k, c) {
    if (want == got) return 1
    if (length(want) != length(got) || want !~ /[XZ]/) return 0
    for (k = 1; k <= length(want); k++) {
        c = substr(want, k, 1)
        if (c != "X" && c != "Z" && c != substr(got, k, 1)) return 0
    }
    return 1
}
NR == FNR { reference[FNR] = toupper($0); lines = FNR; next }
FNR > 1 {
    n = split(reference[FNR], want, " ")
    if (n != NF) { print "line " FNR ": " NF " values, expected " n; failed = 1; exit }
    for (i = 1; i <= n; i++) if (!same(want[i], $i) && !(i in bad)) {
        bad[i] = 1
        print "output " i - 1 ", clock " FNR - 1 ": " $i ", expected " want[i]
        failed = 1
    }
}
END {
    if (!failed && (lines < 2 || FNR != lines)) { print FNR " lines, expected " lines; failed = 1 }
    exit failed
}
