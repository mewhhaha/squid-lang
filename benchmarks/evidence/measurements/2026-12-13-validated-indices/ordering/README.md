# Stable U32 ordering with typed positions

For 32,768 keys, [`sort.order_u32`](../../../../../std/sort.sq) ran
**10.43× as fast as sorting positions with `sort_stable_by`** and
**1.16× as fast as Ink's `order_u32`** in this Wasm benchmark. These
ratios measure the time to generate keys, sort their positions and
hash the order. The keys stay in place.

![CPU per key by stable ordering strategy](order.png)

## What changes for a caller

The [standard library example](../../../../../std/README.md#natural-ordering-and-sorting)
sorts the positions of one array and reads labels from another.
The positions have type `Index n`. Selecting from an array with a
different static length fails at compile time. For a dynamic array,
[bind its length inside a callback](../../../../../docs/language/guide.md#ordering-positions).

The helper starts with the identity order and returns it immediately
for already ordered keys. Up to 64 keys, insertion sort extends the
ordered prefix. For larger unsorted inputs it counts all four bytes
in one traversal, then visits the positions in order for each digit
from least to most significant. A byte shared by every key needs no
pass. The radix path uses a second array of positions and 1,024
counters. In the measured revision (`a70dadbf`), an explicit guard
protected each bucket write. The [subsequent proof](../radix/)
derives the cursor bound from the counts.

## Measurements

| Keys | Stable comparison | Ink | Typed order | Speedup over comparison | Speedup over Ink |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 32 | 1.480 µs | 0.784 µs | 0.480 µs | 3.12× | 1.64× |
| 65 | 3.480 µs | 1.600 µs | 1.442 µs | 2.40× | 1.06× |
| 1,024 | 80.535 µs | 13.273 µs | 11.309 µs | 7.20× | 1.14× |
| 32,768 | 4,150.500 µs | 474.625 µs | 397.625 µs | 10.43× | 1.16× |

Times are median CPU per call. Speedups are median ratios within each
of 36 rounds. The typed helper beat comparison sorting in every round.
It beat Ink in 36, 24, 26 and 30 rounds respectively. The 65-key case
has the smallest margin. Wasm sizes for the three programs were
10,115, 10,429 and 7,099 bytes respectively.

The [build script](measure_order.py) uses the same release compiler
and runtime bounds setting for all three programs. Both typed programs
also compiled in strict mode with identical Wasm at this revision.
The script records separate strict sizes and hashes when they differ.
The comparison uses `sort.sort_stable_by` on a typed identity order.
The second control extracts the unchanged helpers through radix
sorting from [Ink's source](https://github.com/mewhhaha/ink/blob/4c460cf3c623db2bef0ccfddfb6458264561576b/lib/sort.sq)
and checks the file hash.

The [runner](order.mjs) generates full-width keys with a period of
8,192, so each key occurs four times in the largest input. It verifies
checksums against JavaScript's stable sort. Each sample covers at least
131,072 keys including setup and invocation cleanup. Six warmup rounds
precede 36 measured rounds balanced over all six execution orders.
[Raw samples](results.json) are process CPU microseconds on a shared
Ryzen 7 7800X3D with Node 24.19.0. This measures a standalone sort.
No sibling application was migrated.

## Reproduction

Use revision `a70dadbf` for the recorded comparison. The current harness
uses the [new length-preserving result](../composition/) for fresh runs.
Run from the repository root with Node, NumPy and Matplotlib installed.
Omit both arguments to redraw the chart from recorded data.

```sh
d=benchmarks/evidence/measurements/2026-12-13-validated-indices/ordering
PYTHONPATH=. python3 "$d/measure_order.py" compiler-goose/build/squidc-goose ../ink/lib/sort.sq
```
