# Graph and blur across all Suite 1 sizes

Squid has the lowest median CPU time in all six workload and size
combinations on each core. The median of the same-round CPU ratios
also favors Squid against every reference. Large graph uses 29.5–37.6%
less CPU time than Goose and large blur uses 6.2–7.1% less. Both large
cases lead Goose in all eight pairs of each run. Median peak RSS drops
from 106.5 to 75.5 MiB for large graph and from 131.9 to 96.0 MiB for
large blur compared with the previous Squid implementation.
[Per-size timings](../../../../BENCHMARK.md#graph-and-blur-with-the-existing-storage-expressions) ·
[CPU 5 samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-graph-blur/paired-cpu5.json) · [CPU 6 samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-graph-blur/paired-cpu6.json).

## Work preserved

Graph still generates the same directed edges, keeps their order within
each CSR row, and computes shortest-path distances from the same four
sources. A pair of bitsets records consecutive frontier layers. Visiting
set bits in vertex order changes only the order within a layer. The
traversal reads full offsets from the original CSR start array.

Blur still generates every original pixel, applies all 16 radius-one
passes and their integer rounding, and preserves the original border
rules. Small images use the full-image stencil. Large images process
column tiles with enough halo for all 16 passes. Before writing a tile
back, the algorithm saves the original pixels that the next tile needs.
The final reduction sums every output byte using the existing SIMD
operators. Both algorithms use the existing contiguous array expression.
Graph uses standard bit operations and blur uses ordinary views and SIMD.

The graph witness compares every ordered edge and distance on 31 and
1,033 vertices, and fingerprints every row and all four distance arrays
on 500,000 and 2,000,000 vertices. The blur witness compares every output
pixel on seven widths, forcing tiles on five ragged or small widths. It
fingerprints the complete 8,192 by 8,192 result. The reference for these
checks is the previous Squid implementation at `ad298355`. The standard
benchmark output also matches all native references at every size, and
the stock runner matched Goose across all 48 Suite 1 cases.
[Exact outputs and fingerprints](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-graph-blur/witness.json).

## Performance experiments

Building large CSR and scanning its validation digest took about 100 ms
in the first phase screen. Narrowing the row and queue descriptors helped some runs.
A per-row fallback for large descriptors was costly, and a whole-graph
layout choice remained slower than bitset frontiers. The bitset traversal
streams CSR rows and removes the span queue. A separate bitset for
visited vertices improved one large run but lost time at smaller sizes.
The final code retains the byte stamp, which is simpler across the
measured sizes.

The large blur initialization and checksum together took about 100 ms
in the first phase screen. Short row stripes that wrote a full
intermediate image were slower. Column tiling with a separate destination
improved the result. Reusing the source image with a saved halo strip
removed the second full-image buffer. The tile core budget leaves room
for current inputs under the default guest storage settings. The
widening byte sum also improves the small, untiled case.

A reusable extension for stencil code would be a shape-checked borrow
of a strided array tile with a read-only halo and a separate writable
core. It could carry row extents once for checked SIMD loads and express
the disjoint writes directly. This would require shaped views and
ownership and lowering support. Its performance benefit remains an
estimate. The two benchmark changes run with the current compiler and
storage expressions.

## Reproduction

The measurements use the optimized Squid compiler and wtime AOT
`52f073e`, native Goose `d5ae5bb`, Clang 23.1.5 and the pinned Rust compiler.
The suite runner stages the original input sizes and all native references.

```sh
WTIME_AOT_BIN="$PWD/../wtime/tools/wtime-aot/target/release/wtime-aot" \
  taskset -c 5 python3 benchmarks/goose-suite/run_suite.py \
  --only graph,blur --sizes small,medium,large --langs squid,goose,cpp,rust \
  --reps 1 --warmups 1 --out build/graph-blur.json
```

Stage the Squid sources at `ad298355` separately with the same toolchain and
flags. For the paired runs, use the suite's `measure_proc` and `squid_runner`
on the staged binaries. Rotate the baseline, candidate, Goose, two C++
and two Rust executables each round, reversing their order after a full
rotation. After one checked warmup, measure 12 rounds at small and medium
sizes and eight at large size. Check every stdout line. Run on CPUs 5 and
6, reversing workload order on the second core.
