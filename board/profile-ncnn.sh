#!/bin/sh
# profile-ncnn.sh — runs ON the VisionFive 2 board itself (copy it over first).
# Profiles an NCNN binary (e.g. benchncnn) with perf stat hardware counters
# and a cpu-clock sampling profile. Leaves perf.data behind for FLAMEGRAPH.md.
#
# Usage: sh profile-ncnn.sh <binary> [args...]
#   e.g. sh profile-ncnn.sh ./benchncnn 8 4 0 -1 0
#
# Notes for this silicon (JH7110 / SiFive U74):
# - Only 2 programmable hpmcounters -> raw events are run in PAIRS, one
#   perf stat run each, to avoid multiplexed (approximate) counts.
# - NO hardware-event sampling (no Sscofpmf): perf record uses cpu-clock.
# - Raw rNNN selectors work on any perf; perf >= 6.12 also knows them by
#   name (DCACHE_MISS etc.) via the sifive/bullet JSON.

set -u

BINARY="${1:?usage: profile-ncnn.sh <binary> [args...]}"
shift

if [ ! -x "$BINARY" ]; then
    echo "error: '$BINARY' is not an executable file" >&2
    exit 1
fi
if ! command -v perf >/dev/null 2>&1; then
    echo "error: perf not installed (linux-perf/linux-tools for $(uname -r))" >&2
    exit 1
fi

echo "== 1/3 perf stat: fixed + DT-mapped events =="
perf stat -e cycles,instructions,branch-instructions,branch-misses -- "$BINARY" "$@"

echo
echo "== 2/3 perf stat: U74 raw events, two at a time =="
# 4 sequential full runs instead of one multiplexed run: exact counts beat
# clever scheduling on a 2-counter PMU.
for PAIR in \
    "r202,r102   DCACHE_MISS,ICACHE_MISS" \
    "r2001,r4001 BRANCH_DIRECTION_MISPREDICTION,BRANCH_TARGET_MISPREDICTION" \
    "r1002,r802  DTLB_MISS,ITLB_MISS" \
    "r1001,r801  DCACHE_BLOCKED_cycles,ICACHE_BLOCKED_cycles"
do
    EVENTS=${PAIR%% *}
    LABEL=${PAIR##* }
    echo
    echo "-- $LABEL ($EVENTS) --"
    perf stat -e "$EVENTS" -- "$BINARY" "$@" || {
        echo "raw events failed — boot DT probably lacks the riscv,pmu node (run check-pmu.sh)"
        break
    }
done

echo
echo "== 3/3 perf record (cpu-clock, 99 Hz, call graphs) =="
# cycles sampling is rejected on U74 (no Sscofpmf) — cpu-clock is the VF2 path.
# Call stacks need the binary built with -fno-omit-frame-pointer.
perf record -e cpu-clock -F 99 -g -o perf.data -- "$BINARY" "$@"

echo
echo "== perf report (top 50 lines) =="
perf report --stdio -i perf.data | head -50

echo
echo "perf.data saved in $(pwd) — see FLAMEGRAPH.md to turn it into a flamegraph."
