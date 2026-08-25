# From perf.data to a flamegraph (VisionFive 2 / riscv64)

`board/profile-ncnn.sh` leaves a `perf.data` recorded with
`perf record -e cpu-clock -F 99 -g`. Turn it into an SVG on the board itself
(or copy `perf.data` + the binaries to another Linux box with the same perf version).

## Commands

```sh
# one-time: get Brendan Gregg's scripts (arch-independent Perl)
git clone --depth 1 https://github.com/brendangregg/FlameGraph.git

perf script -i perf.data > out.perf
./FlameGraph/stackcollapse-perf.pl out.perf > out.folded
./FlameGraph/flamegraph.pl out.folded > ncnn.svg
```

Open `ncnn.svg` in any browser (it is interactive — click to zoom, Ctrl+F to search).

Filter to the hot kernels once you know them, e.g.:

```sh
grep -i 'conv\|gemm\|sgemm' out.folded | ./FlameGraph/flamegraph.pl > ncnn-conv.svg
```

## riscv64 quirks

- **Record with `-e cpu-clock` (or `task-clock`), never plain `perf record`.**
  Default cycles sampling is rejected on the U74 (no Sscofpmf counter-overflow
  interrupt); dmesg says "Perf sampling/filtering is not supported as sscof
  extension is not available". The FlameGraph scripts don't care what the
  sample event was.
- **Frame pointers**: the default `-g` uses frame-pointer unwinding, so NCNN
  and benchncnn must be built with `-fno-omit-frame-pointer` (add it to
  `CMAKE_C_FLAGS`/`CMAKE_CXX_FLAGS`) or stacks collapse into one frame.
- **DWARF fallback**: `perf record -e cpu-clock -F 99 --call-graph dwarf,8192`
  works without frame pointers but is heavy on the 1.5 GHz quad U74 — big
  perf.data, slow `perf script`. Prefer rebuilding with frame pointers.
- **Symbols**: strip nothing, and run `perf script` where the exact binaries
  (and their libraries) live, or hotspots show as hex addresses. `[unknown]`
  frames usually mean a stripped libc/libgomp, not a broken unwinder.
- 99 Hz for ~10 s of inference gives ~1000 samples per core — enough for a
  statistical picture; raise `-F` or run longer if the SVG looks sparse.
