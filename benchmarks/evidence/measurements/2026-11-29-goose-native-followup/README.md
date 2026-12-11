# Native codegen and benchmark follow-up

Squid used **2.4% less CPU time** across the 16 medium workloads by
geometric mean of paired ratios. In the same session, Squid moved from
**1.103× to 1.073× Goose CPU time** using the geometric mean of the
per-workload medians. All outputs matched and the 12 other native binaries
were byte-identical. The runner used one warmup and eight rotations on
CPU 5. [Samples and artifact hashes](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-goose-native-followup/comparison.json).

| Workload | Before (ms) | After (ms) | Goose (ms) | Paired CPU reduction |
|---|---:|---:|---:|---:|
| `respond` | 160.35 | 131.72 | 113.13 | 17.5% |
| `scene` | 64.44 | 54.45 | 48.36 | 13.4% |
| `calc` | 165.70 | 157.52 | 128.91 | 4.3% |
| `blur` | 26.18 | 26.07 | 21.18 | flat |

## Changes retained

- `respond` reuses a 38-byte line-item buffer. Two 16-byte stores write the
  fixed-width fields, then the formatter writes the three to five price
  digits and closing brace. A single bulk append copies the item into the
  response. The focused control reduced paired CPU time by 23.6% and won
  all nine rounds. Small, medium, and large outputs matched Goose and C++.
  [Focused samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-goose-native-followup/item-writer.json).
- `scene` uses the same Wasm as before. wtime combines four consecutive F32
  reads at adjacent offsets and uses the loaded vectors directly during
  packing. Its native executable replaces 12 scalar moves and 12 lane
  inserts with three packed reads and the remaining vector operations.
  The focused reduction was 14.0%, winning all 12 rounds. The native oracle
  checks signed zero and an access whose final lane crosses the memory
  boundary, including whether the store remains unchanged after the trap.
  [Focused samples and instruction counts](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-goose-native-followup/scene-native.json).
- `calc` consumes the first digit it has already read and evaluates through the
  child of each grouping node. The parse still records grouping nodes.
  The combined control saved 4.5% in the focused run. All three input sizes
  matched Goose. [Parser controls](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-goose-native-followup/calc-parser.json).
- `blur` finishes each row's SIMD work before loading the next row. The
  focused control saved 3.5%. Small and medium outputs matched Goose.
  Large blur reproduced the baseline `unreachable` trap.
  [Scheduling controls](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-goose-native-followup/blur-schedule.json).

## Remaining storage and backend work

Circular probe distances reduced LRU time by 4.7–6.1% in the initial tests,
then lost in the first suite run. The 24-round repeat split 12 wins each
way. The final candidate uses the previous deletion path and reproduces
the original native executable. The pool-offset and masked-offset source
experiments also failed to show a gain. The medium run has 4,937,489 hits
and 1,232,184 capacity evictions, derived from insertions, explicit removals
and final occupancy. Separate profiles for those paths would narrow the
scope of a compiler change. An owner-aware representation would need to
carry the range proof for stored links through calls and track the liveness
of recycled slots independently. This is a larger change across the checker
and lowering. Its CPU payoff remains unmeasured. If a future 25% LRU
reduction holds and other workloads stay fixed, the suite gap moves from
7.3% to about 5.4%.
[Initial probe experiment](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-goose-native-followup/lru-probe-order.json) · [Full run and repeat](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-goose-native-followup/lru-validation.json).

The native changes recover part of the measured `scene` headroom. The
`calc` and `blur` improvements here are source changes. The full gains from
the same-Wasm Clang controls remain open for wtime.

## Qualification

The wtime native AOT gate passed 133 unit and oracle tests and 9 CLI tests.
Two tests remained ignored. The AOT crate passed Clippy with warnings
denied. The native Squid stdlib passed 32 tests and 317 assertions.
Pen ran the existing reviewed Gdev Wasm with the candidate wtime binary
on NVIDIA Vulkan. All six checks passed. The inspected PNG in
`attempt-467wej9t` matched the golden SHA-256
`19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8`.
