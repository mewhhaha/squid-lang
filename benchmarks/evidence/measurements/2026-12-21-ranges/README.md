# Guarded writes outside a variable slice

A live slice can now span repeated writes when a guard proves that each
index falls before its start or at or beyond its exclusive end. The
previous compiler rejected the guarded loop with `aliased_update`.
Replacing a full array copy can save substantial time. If the writes
can already move before the borrow, the two copy-free versions run at
similar speeds.

## Runtime

Median microseconds per invocation. Speedup is the median of the paired
copy time divided by the guarded time.

| Engine | Minimum slice length | Copy | Writes first | Guarded | Speedup over copy |
| --- | ---: | ---: | ---: | ---: | ---: |
| wtime x64 | 8 | 29.32 | 5.21 | 5.33 | 5.49× |
| wtime x64 | 256 | 43.49 | 5.32 | 5.49 | 7.96× |
| wtime x64 | 4,096 | 429.26 | 7.05 | 7.20 | 59.71× |
| Node 24 | 8 | 23.57 | 2.71 | 2.70 | 8.79× |
| Node 24 | 256 | 32.46 | 2.82 | 2.86 | 11.30× |
| Node 24 | 4,096 | 192.01 | 3.80 | 3.80 | 50.69× |

Each invocation makes 1,024 passes over one U32 array with four more
elements than the minimum slice length. A pass updates element zero,
alternates the slice length between the minimum and one more, writes
two elements beyond the slice and reads two elements inside it plus
both updated values. The guarded variant borrows before the writes.
The other variants either copy the whole array before borrowing or
move both writes ahead of the borrow. All variants require static
bounds proofs. The two existing variants each produce identical Wasm
across compilers.

Every round times 64 calls per variant after warmup. The runners cycle
through all six orders over 30 rounds. Every call checks a checksum and
finishes the invocation. Compilation and instantiation are excluded.
The sparse reads emphasize copying cost. Relative to moving the writes
first, the guarded loop took 2.0–2.9% longer on wtime and was within
0.2% on Node by median paired change. These measurements apply to the
source rewrite, with no automatic removal of explicit copies.

## Correctness

The [comparison check](verify.py) substitutes all six U32 comparison
operators at each endpoint in two guard forms. It enumerates the ten
nonempty slices of a four-element array and four write positions to
predict whether each guard excludes all overlap. The compiler rejected
all 66 unsafe guards and compiled the six safe guards. All 240 guest
invocations returned the expected values.

## Fresh builds

| Project | Previous ms | Current ms | Paired change | Interval |
| --- | ---: | ---: | ---: | ---: |
| Ink 2D lighting | 245.14 | 235.19 | −0.49% | −3.21% to +0.87% |
| Pen Citadel | 269.95 | 263.85 | −3.06% | −5.45% to −0.10% |

Each application runs in four batches of 16 fresh session pairs, alternating
order after a warmup pair per batch. The timer includes launching the
compiler and receiving the first build with four frontend and four semantic
workers. Every pair emitted identical Wasm. The first two columns are
independent medians. The paired change uses the median percentage change
within each pair. The interval spans the 24th and 41st sorted changes
(96.7% coverage for the median assuming independent pairs). The observed
Citadel reduction is small and the Ink interval includes zero.

A separate cross-check used the [survey entry points](../2026-12-21-survey/survey.py)
with two frontend workers for Ink and [Pen project sessions](../2026-12-21-survey/pen_sessions.py)
for Pen. Both compilers produced matching Wasm hashes for 222 Ink entries
and seven Pen entries, and matching diagnostic codes for four expected
Ink rejections.

## Reproduction

The compiler baseline is Squid `3199889f`. Both release builds used
goosew v2026.6-11 and Clang 23 at -O2 on Linux x64, Ryzen 7 3800X.
Use neighboring Ink `d7067321` and Pen `0ecca492`. The two runtime
harnesses are shared with the constant-slice study. Node 24.12.0 runs
with `--no-liftoff`.

```sh
b=benchmarks/evidence/measurements/2026-12-21-ranges
python3 "$b/verify.py" "$new"
taskset -c 6 python3 "$b/bench.py" "$old" "$new"
for batch in 1 2 3 4
do
  taskset -c 1-4 python3 "$b/../2026-12-21-disjoint/bench.py" "$old" "$new" --fresh
done
```

[Runtime data](runtime.csv) and [fresh builds](fresh.csv) use
microseconds. The four fresh batches have consecutive round numbers.

| Binary | SHA-256 |
| --- | --- |
| Previous | `5a6389173bf2d6f739f53243bbff003ade8aaba2a7841bfab7d4b2beadf9cd40` |
| Current | `3afdc231c1a817e4659981369be31a105878b7bdcbfe388c319d14c37dcebc6b` |
| wtime-aot | `b331beffd0241b2e2a083c932b4e6b13e1301065c8c32457bbfdb65d33085492` |
