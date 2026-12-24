# Composing orders without converting positions

A typed version of Ink's vertex sort used **16–34% less Wasm CPU**
across four input sizes and **3.96% fewer instructions to compile**
than the extracted original. Its Wasm shrank from 11,859 to 9,491
bytes. This measures a standalone sort on generated points. Ink itself
has not been migrated.

![CPU cost per vertex at four input sizes](mesh.png)

## What changes in Squid

Ink's [lexicographic order](https://github.com/mewhhaha/ink/blob/f1fe73ac0bccdfe8441e9c4545af737329ed3996/lib/mesh.sq#L257-L264)
sorts z, then y, then x. Stability preserves the order of earlier passes
when the current coordinates tie. The original code passes plain `U32`
positions into callbacks, then builds new arrays to compose successive
orders. Strict checking stops at `vertices[i].y` because the callback's
parameter type permits an arbitrary number.

The [Squid version](mesh.sq) uses the same view input and returns the
same numeric positions. It binds the view length once. Each intermediate
order has exactly that length and contains only positions in that range.

```squid
pub func lexicographic (vertices: &[Point3]): #[U32] =>
  return @storage.with_indices vertices (func vs => return do:
    let by_z = index.reorder_f32 (func i => vs[i].z) (index.all_view vs)
    let by_y = index.reorder_f32 (func i => vs[i].y) by_z
    let by_x = index.reorder_f32 (func i => vs[i].x) by_y
    return @array.generate by_x.length (func (i: U32) => index.to_u32 by_x[i])
  )
```

[The helper](../../../../../std/index.sq) computes a key once per input
position, sorts the keys' positions with `order_u32` and replaces each
result with the corresponding input ID in place. It keeps both zeros
tied and sorts NaNs last. An initial version called the key function
inside an array generator and was slower in a pilot. Filling a sized
key array in a direct loop removed that overhead.

The [type changes](../../../../../docs/compiler/INDEX_PROOFS.md#composing-position-arrays)
also work independently of floating-point sorting. Previously,
`index.all`, `index.all_view` and `sort.order_u32` returned `#[Index n]`.
They now return `#[n; Index n]`. Code that explicitly returns the old type
may need a new annotation. The original Ink sources remain unchanged.

## Execution

| Vertices | Original Ink | Typed, runtime | Typed, strict | Strict saving vs Ink (95% interval) | Faster rounds |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 32 | 82.08 ns | 54.14 ns | 55.86 ns | 33.60% (30.92 to 35.32) | 34/36 |
| 128 | 63.87 ns | 56.14 ns | 55.00 ns | 15.73% (14.63 to 18.71) | 34/36 |
| 4,096 | 51.72 ns | 44.96 ns | 43.84 ns | 15.74% (14.87 to 16.99) | 33/36 |
| 65,537 | 41.36 ns | 38.60 ns | 32.99 ns | 16.38% (13.48 to 21.46) | 33/36 |

Times are median CPU per vertex. Most of the saving is already present
with the new library and runtime checks. Comparing just the typed
versions, strict checking saved 1.91% at 128 vertices and 2.07% at
4,096. At the smallest and largest sizes the intervals for that
comparison include zero. Strict mode removes 20 more Wasm bytes.

The [driver](measure_composition.py) extracts the original function
from Ink and imports its real sorting module. Both release compilers
emit identical Wasm for this source with runtime checks. The typed
columns use the new compiler and library. Comparing those two columns
isolates the effect of the compiler's index-check setting.

The [runner](run.mjs) generates each coordinate by multiplying the row
number by a different U32 constant, wrapping at 32 bits and taking the
remainder modulo 31. The resulting integer coordinates are represented
exactly by F32. Ties are frequent. The runner compares order hashes with
an independent stable sort at 14 sizes, including zero, one and both
sides of the short-sort thresholds.

Each timed sample processes at least 131,072 vertices. Timings include
generating the points, sorting them, materializing numeric positions,
hashing the result and cleaning up. After six warmups, 36 rounds rotate
through all six execution orders. [Samples](results.json) are process
CPU microseconds under Node 24.19.0 on a shared Ryzen 7 7800X3D.
Savings are median reductions within rounds. The [chart script](chart.py)
uses 20,000 bootstrap resamples of the paired reductions for 95% intervals.

## Cold compilation

![Cold compiler work for the mesh ordering example](cold.png)

The initial implementation pulled in the full sorting module. It used
about 355 million instructions, 52% more than the original. Moving the
position helpers into `std/index` lets callers import only the operations
on indices. `std/sort` re-exports them for callers that also sort values.
Importing just `std/index` avoids two modules and cuts compiler work by
**36.48%** relative to the broader import. The Wasm hashes match.

| Fresh build | Modules | Median user instructions | Wasm bytes |
| --- | ---: | ---: | ---: |
| Original Ink with runtime checks | 3 | 233.854 million | 11,859 |
| Typed mesh via `std/sort`, strict | 5 | 353.569 million | 9,491 |
| Typed mesh via `std/index`, runtime | 3 | 224.343 million | 9,511 |
| Typed mesh via `std/index`, strict | 3 | 224.582 million | 9,491 |
| Two orders, old compiler with guard | 5 | 349.942 million | 7,452 |
| Two orders, new compiler with guard | 5 | 350.951 million | 7,452 |
| Two orders, direct composition | 5 | 350.489 million | 7,332 |
| Two orders, direct composition via `std/index` | 3 | 221.501 million | 7,332 |
| Checked read alone, old library | 3 | 212.819 million | 4,973 |
| Checked read alone, new library | 3 | 218.382 million | 4,973 |

The [composition example](compose.sq) isolates a smaller change. Both
orders cover the same input. On the old compiler the program must
convert each position to U32 and check it against the other order's
length. Both compilers produce identical Wasm for this guarded source.
The new compiler also accepts the direct `xs[b[i]]` expression. Removing
the guard alone saves 120 bytes
and 0.13% of compiler work on the new compiler. With both imports this
still costs 0.16% more to compile than the old guarded version. Using
only `std/index` brings that cost 36.70% below the old baseline.

The larger `std/index` has a cost for programs that only call
`index.checked`. The [small read example](measure_composition.py)
took 2.61% more instructions to compile and produced identical Wasm.
In a separate five-run pilot, moving the order helpers into their own
module brought this read back within 0.02% of baseline. Importing both
modules for the typed mesh increased its compile cost by 1.9%.
Keeping them together favors callers that compose positions. A compiler
that can skip unused function bodies could reduce the cost for both
cases, provided it still checks the library as a whole when publishing it.

The counter covers a fresh compiler process and its workers through
Wasm emission. Each case runs 16 times with no cached modules and
rotating order. The [library setup](libraries.py) presents each version
at the same absolute path. Counts measure compiler work on this host.
Wall time varies with scheduling.

## Integration

On [12 alternating pairs of cold Gdev builds](gdev.jsonl), the median
paired change in user instructions was −0.019% (95% interval −0.061%
to +0.039%). An apparent improvement of 0.20% with different library
paths disappeared when both used the same path. There is no measurable
Gdev improvement here. All 12 candidate builds and eight baseline builds
had the same Wasm hash. The four remaining baseline builds shared a
second hash. See the [earlier measurements of parallel build variation](../merging/).

Single-worker builds with runtime checks matched their baselines byte
for byte for frozen Gdev (341 modules), Wchair (118) and an import-only
Ink entry (248). Uncached eight-worker builds of live Gdev produced
the same validated Wasm (`04ccbc1d1393…`) for this comparison. Pen
rendered one hardware frame per build. The inspected 640×480 PNG
(`19a03f0a92e7…`) and trace (`21cd78655c31…`) were byte-identical.

## Reproduction

Use release compiler binaries in `BEFORE` (revision `99ac5493`) and
`AFTER`. The scripts expect the Ink revision linked above in `../ink`,
Node, NumPy, Matplotlib and x86-64 Linux with user instruction counting
enabled. Run from the repository root.

```sh
d=benchmarks/evidence/measurements/2026-12-13-validated-indices/composition
export PYTHONPATH=.
python3 "$d/measure_composition.py" "$BEFORE" "$AFTER" > "$d/results.json"
python3 "$d/chart.py"
```

The optional Gdev comparison needs frozen `gdev` and `ink` directories
under `INPUTS`. Each compiler uses its matching standard library.

```sh
python3 "$d/gdev.py" "$BEFORE" "$AFTER" "$INPUTS" > "$d/gdev.jsonl"
```
