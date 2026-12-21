# Writes between live slices

The old compiler rejected two writes to the gap between a borrowed
prefix and suffix. It also accepted a conflicting update when the
second slice had moved into a tuple and the first had reached its last
read. In the regression test, writing 99 made the tuple observe 99
in place of 13. The new checker rejects that update. It checks every
live reader before permitting a write and keeps each reader attached
to the updated array until its own last use.

## Runtime

The [guest generator](multiple.py) uses the same checksum and timing
runners as the earlier slice studies. Each call makes 1,024 passes over
one U32 array. Two equally sized slices cover all but two elements in
the middle. Each pass updates element zero, borrows both slices, writes
both elements in the gap and reads the outermost values through the
slices plus both new values. The copy variant takes both views of one
full array copy per pass. The reordered variant moves the writes before
both borrows. Both existing variants produce identical Wasm across the
two compilers. All builds require static bounds proofs.

After warmup, each of 30 rounds runs 64 invocations of each variant.
The order cycles through all six permutations. Every invocation checks
the result and calls the finish hook. Compilation and instantiation are
excluded. Times are medians in microseconds per invocation. Speedup is
the median of paired copy time divided by time with both borrows live.
This sparse-read workload emphasizes the cost of copying. Existing
programs still perform their explicit copies.

| Engine | Total borrowed U32s | Copy | Writes first | Both live | Speedup over copy |
| --- | ---: | ---: | ---: | ---: | ---: |
| wtime x64 | 8 | 37.30 | 6.68 | 7.00 | 5.38× |
| wtime x64 | 256 | 57.10 | 7.04 | 7.32 | 7.73× |
| wtime x64 | 4,096 | 514.71 | 8.31 | 8.35 | 61.66× |
| Node 24 | 8 | 26.90 | 2.47 | 2.37 | 11.32× |
| Node 24 | 256 | 38.00 | 2.53 | 2.44 | 15.64× |
| Node 24 | 4,096 | 278.12 | 4.47 | 4.22 | 66.91× |

Moving the writes before the borrows was already fast. Relative to that
order, keeping both slices live took 0.1–5.8% longer on wtime and
0.8–3.6% less time on Node by median paired change. Background builds
shared the machine, so small differences should be treated cautiously.
Both copy-free variants saved 192 Wasm bytes at each size.

## Correctness

The [enumeration](verify.py) considers all ten nonempty slices of a
four-element array plus the four nonempty suffixes written without an
explicit end. It checks every ordered pair of those 14 views with every
ordered pair of write positions. A write must fall outside both slices.
All 308 safe programs ran with correct results. All 2,828 overlapping
cases failed with `aliased_update`. Replaying the 72 guard combinations
from the variable slice study also passed.
The tests also cover three overlapping or separate readers, reversed
declaration order, repeated writes, retained aliases and which binding
the diagnostic names.

A separate comparison used the [survey entry points](../2026-12-21-survey/survey.py)
with two frontend workers for Ink and [Pen project sessions](../2026-12-21-survey/pen_sessions.py)
for Pen. Both compilers produced matching Wasm hashes for 222 Ink entries
and seven Pen entries, and matching diagnostic codes for four expected
Ink rejections.

## Fresh builds

| Project | Previous ms | Current ms | Paired change | Interval |
| --- | ---: | ---: | ---: | ---: |
| Ink 2D lighting | 438.23 | 417.34 | −2.23% | −6.89% to +3.43% |
| Pen Citadel | 370.29 | 382.80 | +0.93% | −1.75% to +3.33% |

Four batches each alternate compiler order for 16 pairs after a warmup
pair. The timer includes launching a new project session and receiving
the first build with four frontend and four semantic workers. Every pair
emitted identical Wasm. The first two columns are independent medians.
Paired change uses the median percentage change within pairs. The
interval spans the 24th and 41st sorted changes out of 64, giving 96.7%
coverage for the median under independent sampling. Host load varied
substantially. Neither application showed a clear change in build time.

## Reproduction

Use release compilers from Squid `364ba3e5` and this change, with
neighboring Ink `d7067321` and Pen `0ecca492`. Both compilers used
goosew v2026.6-11 and Clang 23 at -O2 on Linux x64, Ryzen 7 3800X.
Node 24.12.0 ran with `--no-liftoff`.

```sh
b=benchmarks/evidence/measurements/2026-12-21-multiple
python3 "$b/verify.py" "$new"
python3 "$b/../2026-12-21-ranges/verify.py" "$new"
taskset -c 6 python3 "$b/multiple.py" "$old" "$new"
for batch in 1 2 3 4
do
  taskset -c 1-4 python3 "$b/../2026-12-21-disjoint/bench.py" "$old" "$new" --fresh
done
```

[Runtime data](runtime.csv) and [fresh builds](fresh.csv) use
microseconds. The four fresh batches have consecutive round numbers.

| Binary | SHA-256 |
| --- | --- |
| Previous | `3afdc231c1a817e4659981369be31a105878b7bdcbfe388c319d14c37dcebc6b` |
| Current | `3d91eeadd09e10b8f223d3b9da083ba51cf2e9a390d4ec57b1b4e26a2827a8c6` |
| wtime-aot | `b331beffd0241b2e2a083c932b4e6b13e1301065c8c32457bbfdb65d33085492` |
