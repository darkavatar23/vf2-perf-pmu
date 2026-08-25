#!/bin/sh
# check-pmu.sh — runs ON the VisionFive 2 board itself (copy it over first).
# One-shot sanity check of the SBI PMU stack. Read-only, safe to re-run.
# Usage: sh check-pmu.sh   (run as root or with sudo: dmesg may be restricted)

set -u

echo "== Kernel =="
uname -a

echo
echo "== Kernel config (RISCV_PMU) =="
if [ -r /proc/config.gz ]; then
    zcat /proc/config.gz | grep RISCV_PMU || echo "no RISCV_PMU symbols found (bad: SBI PMU driver missing)"
else
    echo "/proc/config.gz not available (CONFIG_IKCONFIG_PROC not set); trying /boot config"
    grep RISCV_PMU "/boot/config-$(uname -r)" 2>/dev/null || echo "no config found, skipping"
fi

echo
echo "== dmesg (pmu / sscof) =="
# Expect: 'riscv-pmu-sbi' registered + 'Perf sampling/filtering is not supported
# as sscof extension is not available' (normal on U74 — no Sscofpmf).
dmesg 2>/dev/null | grep -i 'pmu\|sscof' || echo "dmesg empty or restricted (try as root)"

if ! command -v perf >/dev/null 2>&1; then
    echo
    echo "perf not installed — install linux-perf/linux-tools for kernel $(uname -r), then re-run"
    exit 1
fi

echo
echo "== perf list (first 40 lines) =="
perf list 2>/dev/null | head -40

echo
echo "== perf stat fixed counters (must always work) =="
perf stat -e cycles,instructions true

echo
echo "== perf stat DT-mapped branch events (works only via StarFive firmware DT) =="
# '<not supported>' here means the boot DT lacks the riscv,pmu node.
perf stat -e branch-instructions,branch-misses true || echo "branch events unavailable on this image"
