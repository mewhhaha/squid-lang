# Proving bucket writes in radix sort

The compiler now accepts [Ink's sorting module](https://github.com/mewhhaha/ink/blob/f1fe73ac0bccdfe8441e9c4545af737329ed3996/lib/sort.sq)
unchanged in strict mode. Squid's [`sort.order_u32`](../../../../../std/sort.sq)
also drops its last explicit guard. At 65,537 keys, the generic
sort used **18.66% less CPU than runtime checks**. The library used
**4.47% less CPU than its previous implementation**.

![CPU for Ink's generic radix algorithm](vertices.png)

## What became provable

At `a70dadbf` both algorithms stopped at `next[at] := id` when checked
as ordinary Squid source. The checker knew that each ID selected a key.
It still needed to know how many IDs would land in each bucket.

The [new proof](../../../../../docs/compiler/INDEX_PROOFS.md#counting-passes)
links the counts, the exclusive prefix sum and the writes. Each pass
starts with every position exactly once. Counting and scattering use the
same keys and the same digit. Each bucket receives exactly as many writes
as the prefix sum reserved. Each write copies the ID it used to select
its bucket, so the next pass again visits every position once.

A duplicate ID can be in bounds and still overflow a bucket. A callback
with unknown effects can produce different keys in the two traversals.
The [regressions](../../../../../tools/squid-cli/tests/serve_soundness_and_misc/index_proofs.rs)
include both cases, incorrect offsets, skipped steps and early exits.

## Generic algorithm

The [fixture](../../../../../compiler-goose/tests/fixtures/radix_indices.sq)
uses Ink's identity fill and generic radix sort. The guarded version
adds a panic if `at >= n`. The runtime version keeps compiler checks
throughout the function. Its comparison with strict mode includes the
other checks that strict mode can eliminate once the program compiles.

| Program | Median CPU | Wasm bytes | Paired saving with inference (95% interval) | Faster rounds |
| --- | ---: | ---: | ---: | ---: |
| Strict with a guard | 6.489 ms | 8,089 | 1.59% (-0.34 to 3.41) | 21/36 |
| Runtime checks | 7.789 ms | 8,093 | 18.66% (17.22 to 19.79) | 36/36 |
| Strict with inference | 6.334 ms | 7,953 | — | — |

## Standard library

![CPU for the standard library sort](stdlib/vertices.png)

The [caller](stdlib/mesh.sq) uses `sort.order_u32` on a scoped array
and hashes the positions. The previous library has the original
panic guard from `a70dadbf`. The runtime control uses the new library
source with dynamic checks. The new strict build removes one more
unsigned comparison and trap than the runtime control. Other library
checks remain.

| Program | Median CPU | Wasm bytes | Paired saving with inference (95% interval) | Faster rounds |
| --- | ---: | ---: | ---: | ---: |
| Previous library | 6.893 ms | 7,889 | 4.47% (3.10 to 5.86) | 28/36 |
| Runtime checks | 6.965 ms | 7,799 | 3.96% (2.80 to 6.84) | 32/36 |
| Strict with inference | 6.596 ms | 7,788 | — | — |

## Method

The [harness](../measure.py) checks that the old compiler rejects the
unguarded generic sort in strict mode. Both compilers produce identical
Wasm for each control. Each call generates 65,537 keys with 257 distinct
values spread over all four bytes, sorts positions and hashes the result.
The [runner](../measure.mjs) compares the hashes against JavaScript's
stable sort for 0, 1, 15, 16, 17, 41 and 65,537 keys.

Each sample covers eight calls, including allocation and cleanup.
After six warmup rounds the runner cycles through all six execution
orders for 36 rounds. Savings are median percentage reductions within
rounds. The [charts](../chart.py) use 20,000 bootstrap resamples of
these paired reductions for 95% intervals. Times are process CPU on
a shared Ryzen 7 7800X3D running Node 24.19.0.

The [generic](results.jsonl) and [library](stdlib/results.jsonl) runs
used release compilers. An earlier [generic pilot](pilot.jsonl) and
[library pilot](stdlib/pilot.jsonl) used the same Wasm hashes. Both
generic runs showed a clear saving over runtime checks (17.73% in
the pilot). Neither could distinguish the speed of the inferred
version from that of the hand-written guard. The library pilot saved
3.19% over the previous implementation. Intervals in the tables
describe the release runs only.

## Cold compilation

The [counter](../merging/compile.py) records retired user instructions
across a new compiler process and its workers, including startup and
Wasm emission. The [18 rounds](compile.jsonl) use all six orders three
times each with zero cached modules.

| Strict generic build | Median instructions |
| --- | ---: |
| Old compiler, guarded sort | 216.269 million |
| New compiler, same guarded sort | 216.258 million |
| New compiler, guard removed | 215.725 million |

Removing the guard reduced compiler work by **0.25%** relative to the
guarded baseline. The difference on identical guarded source was
under 0.01%.

The baseline release compiler has SHA-256
`8a14c36d51cab8ed1e506c8bf80f6066d820478ea0d52bf2312779212cca5906`. The new compiler has SHA-256
`77099d356d69826cd6ebe0984b87524d19cc1e240b3d30655e53b88077681528`.

## Integration

The [Ink driver](ink.sq) imports the actual sibling module. The old
compiler reported `index_proof_required` on the bucket write. The
strict build now produces 17,326 bytes, down from 18,021 with runtime
checks. The [reference](ink.mjs) compares the order hashes for U32
and F32 keys at 14 sizes, including 32/33 and 128/129, duplicates and
NaNs. Both builds passed all 28 comparisons.

Single-worker builds with runtime checks produced byte-identical Wasm
before and after for frozen Gdev (341 modules), Wchair (118) and an
import-only Ink entry (248). On [12 alternating pairs](gdev.jsonl)
of uncached eight-worker Gdev builds, the median paired change in
retired instructions was −0.027% (95% interval −0.050% to +0.044%).
This workload showed no clear change. Both compilers emitted the same
two Wasm variants across those runs. The shared host had substantial
scheduling noise, so these runs cannot establish a wall-time gain.

One uncached eight-worker build of live Gdev per compiler produced
the same validated Wasm (`04ccbc1d1393…`). Pen rendered a hardware
frame with each build. Both the inspected PNG (`19a03f0a92e7…`) and
the frame trace (`21cd78655c31…`) matched byte for byte. This checks
one frame only.

## Reproduction

Use revision `99ac5493` for these scripts and standard library sources.
Later versions [preserve the count in the return type](../composition/).
Run from the repository root with the release compilers in `BEFORE`
and `AFTER`. The library comparison reads the earlier `std/sort.sq`
from Git. The direct Ink check uses `../ink/lib/sort.sq` at the revision
linked above. The scripts use Node, WABT, NumPy and Matplotlib. The
counter requires x86-64 Linux with user instruction counting available.
Set `INPUTS` to a directory containing frozen `gdev` and `ink` checkouts.
The first line of `gdev.jsonl` records the combined input digest,
including the current standard library.

```sh
d=benchmarks/evidence/measurements/2026-12-13-validated-indices
export PYTHONPATH=.
python3 "$d/radix/ink.py" "$BEFORE" "$AFTER"
for name in radix radix/stdlib
do
  python3 "$d/measure.py" "$BEFORE" "$AFTER" "$name" > "$d/$name/results.jsonl"
  python3 "$d/chart.py" "$name"
done
python3 "$d/merging/compile.py" "$BEFORE" "$AFTER" radix > "$d/radix/compile.jsonl"
python3 "$d/../2026-12-13-gdev-methods/instructions.py" "$BEFORE" "$AFTER" --root "$INPUTS" --pairs 12 > "$d/radix/gdev.jsonl"
```
