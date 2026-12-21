# Neighbor indexing, slice widths and array growth

Release compiler `e8de8fd6` removed 17 static bounds checks across three
Ink test modules compared with `51328844`. The two compilers emitted identical
Wasm for the other 219 [Ink entry points](ink.csv). Both passed Wasm validation
on all 222. These counts describe the generated code. Runtime was not timed.

| Ink module | Bytes before | Bytes after | Bounds checks before | Bounds checks after |
| --- | ---: | ---: | ---: | ---: |
| tests/incremental.sq | 44,475 | 44,259 | 101 | 97 |
| tests/navigation_heap.sq | 24,331 | 23,677 | 81 | 69 |
| tests/owned_changes.sq | 40,112 | 40,057 | 88 | 87 |

The [survey](../../2026-12-21-survey/survey.py) supplied the Ink targets
excluding expected rejections. For each normal build, validate with WABT,
then count unsigned index comparisons that branch to a trap in the changed
modules. The pattern includes branches that store a diagnostic first.

```python
r'i32\.ge_u\s+if[^\n]*\n\s*(?:i32\.const 772\s+i32\.const [0-9]+\s+i32\.store\s+)?unreachable\s+end'
```

With `--require-index-proofs` in place of `--runtime-index-checks`, both
compilers accepted ground, orbit and the bubbles performance test. The remaining
219 reported the same first unproved line across both versions, spanning
195 locations. Fourteen stopped at `lib/codec.sq:185`. The 2D lighting
example stopped at `examples/d2_lighting.sq:42`.

The changed modules plus hardening passed 21 tests with 119 assertions.
The lighting example returns a custom float packet. Running the export
`test_d2_lighting_room` directly returned `#[1.0, 0.0]` on both builds.

## Focused check

The full [fixture](../../../../../compiler-goose/tests/fixtures/flow_neighbors.sq)
passes strict mode on the new compiler. For a comparison that the baseline
can compile in runtime mode, start at `func adjacent` and remove
`equal_byte x x, sum_bytes (), ` from the result. This excludes the two
new numeric conversions. The reduced fixture switched from a required
proof diagnostic to a strict pass. In runtime mode it shrank from 6,574 to
6,475 bytes and lost 11 bounds checks. Both returned the same results for
0, 1, 2, 3, 255, 256 and 4,294,967,295.

## Fresh builds

| Workload | Before (ms) | After (ms) | Paired change (ms) | 95% interval (ms) | Faster pairs of 64 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Ink 2D lighting | 190.91 | 186.07 | -7.46 | [-11.22, -2.44] | 46 |
| Ink hardening | 335.73 | 329.68 | -3.04 | [-5.70, -0.36] | 40 |
| Strict proof fixture | 20.13 | 20.42 | -0.96 | [-1.28, -0.58] | 44 |
| 96 proven indices | 14.33 | 13.46 | -0.78 | [-1.07, -0.35] | 46 |
| 96 wrong-array guards | 16.57 | 15.79 | -0.84 | [-1.21, -0.53] | 50 |

Use the [previous reproduction commands](../limits/README.md#reproduction)
with `51328844` as variant 0 and `e8de8fd6` as variant 1. Both used Goose
`v2026.6-11`, Clang 23 and Ink `e7fbfcb3` on a Ryzen 7 3800X. The
[mixed run](timing.csv) and [control](misses.csv) used fresh compiler
processes with warm filesystem caches. All five workloads produced
byte-identical Wasm between versions.

Each block of eight pairs used four of each build order. The first two
columns are independent medians. The paired median and sign-test interval
use candidate minus baseline within each pair, so the direction can differ
from subtracting the first two columns. All five paired medians were lower
in both build orders. Shared host load can correlate nearby measurements.
These numbers check for added compile cost on existing workloads.
