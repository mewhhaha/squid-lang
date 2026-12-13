# Validate vertex indices once

The strict loop used **4.9% less CPU** after removing the repeated
guard, and **9.2% less CPU** than the same loop with runtime bounds
checks. These measurements cover an isolated Wasm workload based on
Ink's navigation mesh.

For indices created inside the program, see [generated IDs and swaps](generated/),
[indices returned by a helper](returned/), [stable insertion sort](insertion/)
and [the complete short sort](merging/).
For a standard library API that returns typed positions, see
[stable U32 ordering](ordering/).
The [radix benchmarks](radix/) cover the bucket write in both the
generic algorithm and the standard library. See [composing orders](composition/)
for a three-axis vertex sort with length-preserving positions.

![CPU by validation strategy in Node](vertices.png)

## What changed

The [program](mesh.sq) first rejects any vertex ID outside
`positions.length / 3`. It then reads all three coordinates of every
selected vertex. The compiler at `141c41c1` rejected the first coordinate
in strict mode. To compile it, the programmer had to repeat the test
inside the second loop.

```squid
let j = ids[k]
if j >= count:
  return 0
```

With the new proof, only the binding is needed. The check of `k`
still follows from the range loop. An early success in the validator,
an edit to the indices or a shorter destination invalidates the proof.

## Execution

| Version | Median CPU | Wasm bytes | Paired CPU saved by the new version (95% interval) | Improved |
| --- | ---: | ---: | ---: | ---: |
| Strict with repeated guard | 14.471 ms | 5,824 | 4.93% (2.23 to 5.91) | 27/36 |
| Runtime bounds checks | 15.279 ms | 5,836 | 9.19% (7.50 to 11.82) | 36/36 |
| Strict with validated IDs | 13.816 ms | 5,809 | — | — |

The [harness](measure.py) checks that both release compilers emit
identical bytes for each control. Removing the extra guard saves one
`i32.ge_u`. Relative to runtime checks the strict version has three
fewer `i32.ge_u` and three fewer `unreachable` instructions.

[Node 24.19.0 / V8 13.6](results.jsonl) ran on a Ryzen 7 7800X3D.
Each sample measures process CPU for eight calls with 65,537 IDs and
1,024 three-word vertices. Each call repeats validation and summation
16 times. Setup, allocation and invocation cleanup are included.
The [runner](measure.mjs) also checks invalid last IDs before timing.
After six warmup rounds it rotates through all six orders for 36 rounds.
Savings are median paired percentages. Intervals use 20,000 bootstrap
resamples of whole rounds with seed 20261213.

## Unchanged projects

[Five scans](sites.csv) were recognized in the frozen Ink sources.
In `lib/navigation/mesh.sq`, the scan at line 155 justified 13 coordinate
reads on lines 199–213. Five other accesses in that section still need
proofs, including `starts[p]` and `indices[first + i]`. In the separate
`lib/mesh.sq`, the validator in `cook` and the reads in `solid_soup`
are in different functions. Passing the indices into that consumer
does not transfer the proof.

A diagnostic compiler compared the result of each visited index
check with and without the new facts, continuing past unresolved
index reads. It stopped before emitting Wasm. Other failures could
still end a body early, so these counts cover only visited checks.
Offsets in the CSV refer to source bytes. The navigation mesh source
SHA-256 was `47f7ff7d68b47bda042f5523917455964f13748dc09b466358e491c356784101`.
No additional matches appeared in Gdev's or Wchair's own sources.

The ordinary single-worker builds of Gdev, Wchair and an entry importing
all Ink modules produced byte-identical Wasm with runtime checks.
Both eight-worker compilers reproduced the two known live Gdev Wasm
variants. The inspected hardware frame PNG and trace matched exactly.

## Reproduce the benchmark

Set `BEFORE` and `AFTER` to the release compiler binaries. Run from the
repository root with WABT, Node, NumPy and Matplotlib installed.

```sh
d=benchmarks/evidence/measurements/2026-12-13-validated-indices
PYTHONPATH=$PWD python3 "$d/measure.py" "$BEFORE" "$AFTER" > "$d/results.jsonl"
python3 "$d/chart.py"
```
