# Borrowing parts of an array inside a record

The ownership checker now recognizes direct indexed reads and slices of
an owned field such as `state.xs`. A write must miss all live reads of
that field. Reads of `state.ys` stay independent. The proof covers one
field before the outer array index. Nested record paths and indirect
accessors still require other evidence.

## Runtime

The [workload](fields.py) holds two views of an array field with a
two-element gap. Each invocation makes 1,024 passes. A pass sets the
first element, borrows the two slices, writes both elements of the gap
and updates a sibling scalar field between those writes. It reads the
outermost elements through the views and the two new values through
the owner. One alternative copies only the array field before taking
the two views. The other moves all three writes before the borrows.
Both alternatives produce identical Wasm across compilers. All builds
require static index proofs. The original compiler rejects the version
with both borrows live.

Each variant runs 64 times per round after warmup. The runners cycle
through all six orders over 30 rounds. Every call checks the result and
finishes the invocation. Compilation and instantiation are excluded.
Times are median microseconds per invocation. Speedup is the median
paired ratio of copy time to time with both borrows live. This loop
emphasizes copying cost through sparse reads. Existing explicit copies
still run until removed from the source.

| Engine | Total borrowed U32s | Copy | Writes first | Both live | Speedup over copy |
| --- | ---: | ---: | ---: | ---: | ---: |
| wtime x64 | 8 | 60.68 | 13.17 | 13.16 | 4.71× |
| wtime x64 | 256 | 87.26 | 13.54 | 13.36 | 6.65× |
| wtime x64 | 4,096 | 890.95 | 17.91 | 17.44 | 48.14× |
| Node 24 | 8 | 45.62 | 6.59 | 6.74 | 6.78× |
| Node 24 | 256 | 53.02 | 6.40 | 6.19 | 8.61× |
| Node 24 | 4,096 | 644.16 | 9.44 | 9.17 | 55.03× |

Keeping both borrows live was within 3% of moving the writes first by
median paired change on both engines. Both copy-free variants saved
192 Wasm bytes at all three sizes. Other builds shared the machine.
Compare variants within a round, since absolute timings varied under
load.

## Correctness

The previous compiler accepted three conflicting writes. A second
slice could escape through a tuple, a whole-record alias could remain
live after a sibling update, or iterating one slice could drop another
reader of the same field. In each example, writing 99 replaced the 13
still visible through the alias. These are now regression tests in
[the ownership suite](../../../../tests/cli/test_ownership_paths.py).

The [enumeration](verify.py) uses two arrays of length three. It takes
each nonempty slice of the first array and pairs it with each nonempty
slice of either array. It tries both writes at all six field and index
combinations with a scalar field update between them. The expected
result is calculated from the set of occupied positions.

All 780 safe programs executed with the expected values. The compiler
rejected all 1,812 conflicts with `aliased_update`. Replaying the
standalone array study also passed all 3,136 cases.

A separate comparison used the [survey entry points](../2026-12-21-survey/survey.py)
with two frontend workers for Ink and [Pen project sessions](../2026-12-21-survey/pen_sessions.py)
for Pen. Both compilers produced matching Wasm hashes for 222 Ink entries
and seven Pen entries, and matching diagnostic codes for four expected
Ink rejections.

## Fresh builds

| Project | Previous ms | Current ms | Paired change | Interval |
| --- | ---: | ---: | ---: | ---: |
| Ink 2D lighting | 516.91 | 527.48 | +1.26% | −1.53% to +5.77% |
| Pen Citadel | 607.90 | 629.98 | +1.13% | −1.01% to +6.74% |

Each application runs in four batches of 16 fresh session pairs,
alternating order after a warmup pair per batch. The timer includes
launching the compiler and receiving the first build with four frontend
and four semantic workers. Every pair emitted identical Wasm.
The first two columns are independent medians. Paired change uses the
median percentage change within pairs. The interval spans the 24th and
41st sorted changes out of 64, giving 96.7% coverage for the median
assuming independent pairs. Both estimates were slightly slower, with
enough variation under concurrent load to leave the direction uncertain.

## Reproduction

Use release compilers from Squid `2255dce2` and this change, with
neighboring Ink `d7067321` and Pen `0ecca492`. Both compilers used
goosew v2026.6-11 and Clang 23 at -O2 on Linux x64, Ryzen 7 3800X.
Node 24.12.0 ran with `--no-liftoff`.

```sh
b=benchmarks/evidence/measurements/2026-12-21-field-borrows
python3 "$b/verify.py" "$new"
python3 "$b/../2026-12-21-multiple/verify.py" "$new"
taskset -c 6 python3 "$b/fields.py" "$old" "$new"
for batch in 1 2 3 4
do
  taskset -c 1-4 python3 "$b/../2026-12-21-disjoint/bench.py" "$old" "$new" --fresh
done
```

[Runtime data](runtime.csv) and [fresh builds](fresh.csv) use
microseconds. The four fresh batches have consecutive round numbers.

| Binary | SHA-256 |
| --- | --- |
| Previous | `3d91eeadd09e10b8f223d3b9da083ba51cf2e9a390d4ec57b1b4e26a2827a8c6` |
| Current | `dbbff4d44284525d29c511b4d39a7cc22af91b31aa64d75f6bc72e156db80532` |
| wtime-aot | `b331beffd0241b2e2a083c932b4e6b13e1301065c8c32457bbfdb65d33085492` |
