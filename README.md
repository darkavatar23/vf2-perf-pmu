# vf2-perf-pmu

Profiling NCNN inference on the StarFive VisionFive 2 with `perf` and the RISC-V SBI PMU.

## Goal

Explain *why* the hot layers of a YOLO/NCNN workload
([visionfive-yolo](https://github.com/darkavatar23/visionfive-yolo), Tapo C310 RTSP input)
are slow on the VisionFive 2: where wall-time goes (flamegraph) and what the hardware
counters say (D-cache/I-cache misses, branch mispredicts, TLB misses, pipeline interlocks),
using only stock firmware and a mainline 6.x kernel — no kernel patches.

## Current state (verified 2026-08-25)

The full stack already exists in mainline:

- **OpenSBI** has the SBI PMU extension since **v1.0 (Dec 2021)**, Atish Patra's series.
- **Linux** has the SBI PMU perf driver (`CONFIG_RISCV_PMU_SBI`) since **5.18**, and perf
  ships vendor event JSONs for the U74 core since **5.19** (`arch/riscv/sifive/u74`,
  renamed to `sifive/bullet` in 2024, updated again in a March 2025 series). The mapfile
  regex matches the JH7110 exactly (mvendorid `0x489`, marchid `0x8000000000000007`,
  mimpid `0x4210427`), so a recent perf resolves named U74 events out of the box.
- **StarFive's vendor U-Boot** (`JH7110_VisionFive2_devel` branch, `jh7110.dtsi`) carries
  the required `riscv,pmu` DT node: SBI events 0x5/0x6 (branch-instructions /
  branch-misses) mapped to selectors 0x4000/0x4001, plus a catch-all
  `riscv,raw-event-to-mhpmcounters` with counter mask `0x18` — i.e. **only mhpmcounter3
  and mhpmcounter4 are programmable** (2 events at a time), plus fixed cycle/instret.
- **Mainline kernel's `jh7110.dtsi` has NO `riscv,pmu` node** (only the unrelated
  `starfive,jh7110-pmu` power controller). hpmcounter events therefore depend on booting
  through StarFive's U-Boot/OpenSBI DT (the stock SPI-flash firmware). cycles +
  instructions always work via the fixed counters. The old vendor 5.15 kernel had a
  backported, partly broken driver — avoid it.
- **Real U74 events** exist beyond cycles/instret, encoded as bitfield selectors
  (low byte = class, upper bits = event mask):
  - class 0 — instruction commit: loads, stores, branches, jumps, FP ops…
  - class 1 — microarch: `BRANCH_DIRECTION_MISPREDICTION` 0x2001,
    `BRANCH_TARGET_MISPREDICTION` 0x4001, `ICACHE_BLOCKED` 0x801,
    `DCACHE_BLOCKED` 0x1001, `PIPELINE_FLUSH` 0x8001, various interlocks
  - class 2 — memory: `ICACHE_MISS` 0x102, `DCACHE_MISS` 0x202,
    `DCACHE_RELEASE` 0x402, `ITLB_MISS` 0x802, `DTLB_MISS` 0x1002, `UTLB_MISS` 0x2002
  - No L2 events.
- **Hardware-event sampling does NOT work and never will on this silicon**: the U74
  lacks the Sscofpmf extension (no counter-overflow interrupt), so `perf record` on
  cycles is rejected — dmesg shows *"Perf sampling/filtering is not supported as sscof
  extension is not available"*. `perf stat` with hw events is fine. Timer-based
  sampling with `-e cpu-clock` (or `task-clock`) works and is the standard VF2
  profiling path.
- **Flamegraphs work on riscv64**: `perf record -e cpu-clock -F 99 -g` +
  `perf script | stackcollapse-perf.pl | flamegraph.pl` (arch-independent).
  Frame-pointer unwinding needs NCNN built with `-fno-omit-frame-pointer`;
  `--call-graph dwarf` works but is heavy on a 1.5 GHz quad U74.

**The gap**: no cycle-accurate sampling attribution. Without Sscofpmf you cannot ask
"which function caused the D-cache misses" via sampling — only whole-run (or per-phase,
via `perf stat -I` or wrapping the inference loop) counter totals, plus statistical
cpu-clock flamegraphs for where wall-time goes. With only 2 programmable counters,
collecting the interesting set requires multiplexing or repeated runs. perf's generic
cache events (`cache-misses`, `L1-dcache-load-misses`) mostly show `<not supported>`;
use the SiFive vendor-named events (perf >= 6.12) or raw `rNNN` selectors.

Sources:

- https://github.com/riscv-software-src/opensbi/blob/master/docs/pmu_support.md
- https://www.kernel.org/doc/Documentation/devicetree/bindings/perf/riscv,pmu.yaml
- https://github.com/starfive-tech/u-boot/blob/JH7110_VisionFive2_devel/arch/riscv/dts/jh7110.dtsi
- https://github.com/torvalds/linux/blob/master/tools/perf/pmu-events/arch/riscv/mapfile.csv
- https://github.com/torvalds/linux/tree/master/tools/perf/pmu-events/arch/riscv/sifive/bullet
- https://lwn.net/Articles/879905/
- https://www.spinics.net/lists/linux-perf-users/msg27610.html
- https://forums.sifive.com/t/performance-counters-for-branch-misprediction/5892
- https://lkml.iu.edu/hypermail/linux/kernel/2503.2/09129.html
- https://www.brendangregg.com/FlameGraphs/cpuflamegraphs.html

## Hardware + software prerequisites

- StarFive VisionFive 2 (JH7110: 4x SiFive U74 RV64GC, no vector extension). No
  additional hardware is needed. (Cycle-exact event sampling would need
  Sscofpmf silicon, e.g. a P550-class board.)
- Stock SPI-flash firmware (StarFive U-Boot + OpenSBI) — this is what carries the
  `riscv,pmu` DT node.
- Any 6.x distro kernel with `CONFIG_RISCV_PMU_SBI=y`. perf >= 6.12 resolves U74
  events by name via the `sifive/bullet` JSON; older perf still works with raw `rNNN`.
- `perf` installed on the board (`linux-perf` / `linux-tools` package matching the kernel).
- NCNN + benchncnn built with `-fno-omit-frame-pointer` (for flamegraph call stacks)
  and ideally `-DNCNN_BENCHMARK=ON` (per-layer times).
- Brendan Gregg's FlameGraph scripts (see `FLAMEGRAPH.md`).

## Step-by-step plan

1. **Sanity-check the PMU** — run `board/check-pmu.sh` on the VF2. Expect
   `riscv-pmu-sbi` registered in dmesg plus the sscof-not-available warning
   (confirms SBI PMU is live and hw-event sampling is not).
2. **Baseline counters** — `perf stat ./benchncnn`: cycles, instructions, IPC always
   work (fixed counters). Then `perf stat -e branch-instructions,branch-misses` to
   confirm the DT-mapped events work on this image.
3. **Lazy first pass** — NCNN's own per-layer profiling (benchncnn with a
   `NCNN_BENCHMARK=1` build) tells you *which* layers dominate. Use perf only to
   explain *why* inside the hot GEMM/conv kernels.
4. **Counter data** — `board/profile-ncnn.sh` runs `perf stat` with U74 raw selectors
   two at a time (r202 DCACHE_MISS, r102 ICACHE_MISS, r2001 branch-direction
   mispredict, r1002 DTLB_MISS, r1001 DCACHE_BLOCKED…).
5. **Where cycles go** — same script then does `perf record -e cpu-clock -F 99 -g`
   (never plain `perf record` — cycles sampling fails on U74) and prints the top of
   `perf report --stdio`. Turn the saved `perf.data` into a flamegraph per
   `FLAMEGRAPH.md`.
6. **Correlate** — combine flamegraph hotspots with counter deltas around the
   inference loop (per-phase via `perf stat -I 1000` if needed).

## Scripts in this repo

All scripts are POSIX sh and run **on the board** itself — copy them over with scp
or a USB drive.

- `board/check-pmu.sh` — one-shot PMU sanity check: kernel version, kernel config,
  dmesg PMU lines, `perf list` head, and a minimal `perf stat` on the fixed counters.
- `board/profile-ncnn.sh` — parameterized (`profile-ncnn.sh <binary> [args…]`):
  `perf stat` passes over the events known to exist (fixed, DT-mapped, raw U74 pairs),
  then a cpu-clock `perf record -g` + `perf report --stdio` summary. Leaves `perf.data`
  behind for `FLAMEGRAPH.md`.
- `FLAMEGRAPH.md` — exact commands to turn `perf.data` into an SVG flamegraph,
  including the riscv64 quirks.

## Known risks

- **Wrong firmware = no hpmcounter events.** An image that boots through a mainline
  U-Boot/DT (no `riscv,pmu` node) silently loses everything except cycles/instret.
  Verify on the exact image in use (step 1).
- **Only 2 programmable counters** — more than 2 raw events per `perf stat` run means
  multiplexed (approximate) counts; the script runs them in pairs instead.
- **Generic perf cache events show `<not supported>`** — this is expected, not a bug;
  use vendor-named or raw events.
- **No hw-event sampling, ever, on this silicon** (no Sscofpmf) — don't burn time
  trying to make `perf record` on cycles work.
- **dmesg may need root**; run the scripts with sudo or as root on the board.
- **Old vendor 5.15 kernel** has a partly broken backported driver — use a 6.x kernel.

## License

MIT — see `LICENSE`.

Flamegraphs are generated with [Brendan Gregg's FlameGraph](https://github.com/brendangregg/FlameGraph)
scripts (cloned at run time, not vendored here). The profiled workload comes from
[NCNN](https://github.com/Tencent/ncnn) and
[visionfive-yolo](https://github.com/darkavatar23/visionfive-yolo).
