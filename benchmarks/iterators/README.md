# Generic iteration

A generic `for` over an array or view should be as cheap as writing the same
loop with an explicit input type. [pipelines.sq](pipelines.sq) checks two
ways to express this. The first pair maps a six-round integer mix and sums
the results through `iter.from_iterable` or the explicitly typed producer.
The second pair writes the loop in an ordinary generic function or directly
in a typed export. The generic function uses no iterator library calls.

[Structural equality](equivalence.sq) builds a pair of collections once
and compares them eight times. The three cases differ at the first item,
match throughout or differ at the last item. A zipped traversal lets
arrays and views share the same loop. Packed pairs and optional values
also exercise separate storage for fields and constructor tags. Run
`python3 benchmarks/iterators/run.py --suite equivalence --size 8191`
and add `--backend v8` to measure V8.

The [source idioms audit](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-22-source-idioms/README.md)
checks the cost of `yield @copy item` with a scalar item. `view_unit`
tests a unit stride against the direct range. `view_ordinal` uses
`iter.enumerate` to get the position of each item in a stepped range.
Compare it with `view_stride` and `view_step`, which recover that position
by dividing the generated index. Pass `--baseline-home DIR` to compare
a second standard library in `DIR/std` with the same compiler and inputs.

Additional suites measure longer pipelines and short inner loops.
[Reductions](reductions.sq) covers zipped products, including views with a
nonzero start, windows, chunks, strides and chained streams.
[Transformers](transformers.sq) covers 14 operations including enumeration,
adjacent pairs, prefix sums, duplicate removal and nested streams.
[Layers](layers.sq) compares `iter.map` and `iter.filter` with equivalent
`produce` loops. The map callbacks capture the range length. Stages run
in groups of four so the same helpers exercise eight, twelve and sixteen
stages. The mixed chains alternate a map and a filter.
[Snapshots](snapshots.sq) builds four-word rows, copies them, edits the
first word of every copy and sums both versions. Compare `rows.copy`
with copying one row at a time from an array or a stream. The repeated
case checks that two slots pointing at the same row become independent.
The size counts words, rounded up to a whole row.
[Slices](slices.sq) sums shifted views in groups of one to 256 elements
and as one whole view. It also checks a map and filter pipeline and a
running total. Short groups measure the cost of setting up each traversal.
Groups of 15, 16 and 17 expose the cost of the last partial vector.
[Buffers](buffers.sq) reads a preloaded host buffer of 32-bit words. Its
six checks cover sums, XOR, shifted slices, selection, running totals and
early termination. Pass `--suite buffers --size 65536` for a 256 KiB input.
[Sequences](sequences.sq) compares direct loops, stream reductions, explicit
cursor walks and collection. The tail cases pull one item and sum the
remaining cursor. The five-item cases stop that cursor early. Array
measurements include generation. A ramp and a repeated value use constant-size
descriptors. Frozen spans, flat sequences and packed arrays exercise
materialized storage. Use 8191 items when comparing older cursor builds
that exhaust their allocation slots at 65536.

[Sequence updates](sequpdate.sq) edits every element of a repeated value,
a ramp in either direction, a frozen span and an ordinary sequence. Each
case checks both the result and a saved snapshot. The indexed version
uses the same ramp. Sparse writes, a single middle write and 32 read-only
walks check the cost when only part of the sequence changes or none of it
does. Use 8191 elements for paired runs with older compilers. At 65536
elements, older builds can run out of guest memory during dense updates.

[Choices](choices.sq) selects either an array or a range at run time, with
opposite branches for even and odd sizes. It also compares passing a named
generator, forwarding to it, writing a lambda inline and saving the lambda
in a local. Compare `outside` and `chosen` to see the effect of moving the
condition from the array to the generator. The Python runner computes a
reference result for each export.
[Producers](producers.sq) compares `iter.map` and `iter.filter` with
handwritten producers and stream comprehensions. All routes generate the
same array before summing the emitted values. Use an odd size to exercise
both the vector loop and the scalar remainder. The `zip` cases square
each element by pairing an array with itself. The `chain` cases process
two consecutive traversals of that array.
[Seeking](seeking.sq) skips the requested number of matches and sums
the last seven. It compares a standard filter with conditional yields,
a comparison against a captured limit, a map and a chained input.
When the matching positions are known, the result can be as cheap as
the fixed cost of an invocation.

[Suffixes](suffixes.sq) uses local functions to transform, filter and
limit a stream. The source can open at a given offset. A pure one-to-one
transform preserves that offset. A filter must count matches, and a chain
must carry any unspent count into its second input. The tests also check
a limit whose remaining count is observable.

[Forwarding](forwarding.sq) runs the same stateful handler with a direct
effect call and through a local helper. At 8,191 purchases the loop finishes
with money left. At 65,536 purchases it stops on the first unaffordable
item. Both paths check the receipt and remaining balance.

[Builders](builders.sq) collects a producer whose output count the
compiler cannot predict. Compare an owned loop, a delegated producer,
an inferred collection, an explicit initial capacity and a consumer that
pushes each value. The conditional case keeps only even values. Each
measurement includes summing the array to check its contents.
[Compare](compare.sq) checks byte slices and array ranges. A shift of 256
bytes preserves the input pattern and a shift of one byte produces a
mismatch. Use `--suite compare --size 65536` for long equal ranges or
`--size 271` for a 15-byte tail.

## Results

Median thread CPU time per call in microseconds on a Ryzen 7 7800X3D, Linux
x86-64, CPU 4. Baseline [0aed3090](https://github.com/mewhhaha/squid-lang/commit/0aed30908b10d9b2266f5f786445c1bf729150ae)
and the specialized compiler use the same standard library. The table links
to the raw nanosecond samples.

| Source and traversal | [Native before](native.json) | Native after | Speedup | [V8 before](v8.json) | V8 after | Speedup |
|---|---:|---:|---:|---:|---:|---:|
| View · from_iterable | 220.25 | 5.32 | 41.43× | 140.80 | 113.76 | 1.24× |
| View · from_view | 5.29 | 5.31 | 1.00× | 113.55 | 114.27 | 0.99× |
| View · generic function | 5.41 | 5.29 | 1.02× | 143.22 | 108.01 | 1.33× |
| View · direct loop | 5.38 | 5.31 | 1.01× | 107.69 | 108.99 | 0.99× |
| Array · from_iterable | 272.40 | 67.06 | 4.06× | 187.20 | 111.17 | 1.68× |
| Array · from_array | 67.04 | 68.99 | 0.97× | 112.64 | 110.57 | 1.02× |
| Array · generic function | 145.29 | 67.88 | 2.14× | 213.27 | 105.94 | 2.01× |
| Array · direct loop | 66.32 | 67.16 | 0.99× | 103.54 | 103.53 | 1.00× |

For both input types the generic pipeline now emits the same Wasm function
body byte for byte as its typed counterpart. The module shrank from 9,972
to 8,437 bytes. The native backend was already able to optimize the simple
generic function over a view before this change. The larger gain comes
from removing cursor operations inside the higher-order pipeline, which
allows Clang to vectorize the mixing arithmetic. This is a compute-heavy
microbenchmark. Other transformations and backends will see different gains.

## Writing a producer outside the standard library

To check that the compiler treats a local producer the same way, insert
this function after the import in `pipelines.sq` and replace both uses of
`iter.from_iterable` with `push_each`. Both versions produced byte-identical
Wasm with 37839a5d.

```squid
@[inline]
func push_each values: [a] => produce:
  for item in values:
    yield item
```

The generic `for` determines how to read each item. It specializes even
without `@[inline]`, as in `checksum`. Here `@[inline]` also exposes the
consumer to the producer so the compiler can put its work in the loop.
When the consumer stops, `yield` exits the producer before the next item.

## Reproduce

Build the release CLI and compiler with `just build`. Run from the repository
root with Python 3, Clang and Wtime AOT for native, or Node with
`process.threadCpuUsage` for V8. The recorded runs used Wtime
[6946bfe6](https://github.com/mewhhaha/wtime/commit/6946bfe6b63949d66119a1a79d64292728c56496),
Clang 23.1.5 and Node 24.19.0.

```sh
export WTIME_AOT_BIN="$PWD/../wtime/tools/wtime-aot/target/release/wtime-aot"
python3 benchmarks/iterators/run.py
python3 benchmarks/iterators/run.py --backend v8
python3 benchmarks/iterators/run.py --suite reductions --size 16384
python3 benchmarks/iterators/run.py --suite transformers --size 8191 --backend v8
python3 benchmarks/iterators/run.py --suite layers --size 8191
python3 benchmarks/iterators/run.py --suite slices --size 65536
python3 benchmarks/iterators/run.py --suite sequences --size 8191
python3 benchmarks/iterators/run.py --suite sequpdate --size 8191
python3 benchmarks/iterators/run.py --suite choices --size 16385
python3 benchmarks/iterators/run.py --suite producers --size 16385
python3 benchmarks/iterators/run.py --suite seeking --size 65536
python3 benchmarks/iterators/run.py --suite suffixes --size 65536
python3 benchmarks/iterators/run.py --suite forwarding --size 65536
```

For paired measurements save the earlier `squidc-goose` binary before
rebuilding. Pass it as `--baseline /path/to/old/squidc-goose`. Use
`--compiler` to select the candidate, `--json PATH` for samples and SHA-256
digests of both compilers, iterator libraries and modules, and `--size N`
to vary the input from 1 to 65,536 items.

The default `pipelines` suite uses 24,056 deterministic bytes. Each route processes the
same bytes and the harness checks the result of each batch against a Python
reference. Input generation, compilation, instantiation and host communication
with the benchmark driver are outside the clock. Each invocation includes the
ABI reset, solve and finish calls. Views use preloaded host memory. Owned
arrays get a fresh input packet each time. Compare routes within a source type.

All suites except pipelines and buffers take a U32 size.
Generating the values inside Squid
is timed, including array construction when the benchmark uses arrays.
Every call ends with `squid:finish_invocation`. Each batch checks the final
result against Python, including wrapping arithmetic and incomplete tails.

The runner warms each export, calibrates batches to about 18 ms, then
interleaves the two builds in alternating forward and reverse order for 13
rounds. It measures CPU time on the calling thread to exclude time descheduled
on a busy machine. The recorded system was under load, so small differences
between equivalent routes should be treated as noise.

## Collecting scalar streams

[collect.sq](collect.sq) transforms 16,384 integers and returns an owned
array. Each of the first six loops emits one scalar per input. The compiler
reserves room before entering the loop and omits the per-item growth check.
At this checkpoint the typed helper and the filter both used checked pushes.
The next section measures [size propagation through typed helpers](#typed-stream-helpers).

The table compares [d0edbf3e](https://github.com/mewhhaha/squid-lang/commit/d0edbf3e908d7db3d1c062efe8c303d68c2149cd)
with [62112c7b](https://github.com/mewhhaha/squid-lang/commit/62112c7b0e1e1be49b588e6920b6ab194a4aa9a1), using the same standard library. Each row
reports median elapsed microseconds per invocation and the final size of
guest linear memory in 64 KiB pages. Memory includes the result packet.
The two-map case also benefits from keeping both maps inline.

| Source | Before (µs) | After (µs) | Paired change | Pages |
|---|---:|---:|---:|---:|
| Range comprehension | 46.55 | 11.37 | -75.6% | 5 → 4 |
| Producer with a loop | 46.29 | 11.32 | -75.6% | 5 → 4 |
| One map | 70.90 | 11.62 | -83.2% | 5 → 4 |
| Two maps | 329.20 | 23.22 | -93.1% | 5 → 4 |
| Array comprehension | 73.71 | 14.69 | -79.3% | 6 → 5 |
| View and map | 118.22 | 82.69 | -31.0% | 6 → 5 |
| Typed stream helper | 95.23 | 104.54 | -0.5% | 6 → 6 |
| Filter | 73.69 | 76.08 | -0.1% | 3 → 3 |

[Raw pairs](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/iterators/collect.jsonl) are in nanoseconds, baseline first. The runner
alternates execution order, discards 20 warm-up pairs and records 100 pairs
per case. It times reset and guest execution, then verifies every result
element outside the timed interval. Each case starts with fresh instances.
These measurements used Node 24.19.0 on Linux x86-64, Ryzen 7 7800X3D, CPU 4.
The paired change is the median percentage change within each pair.
The typed helper and filter have identical Wasm instructions before and
after. Both paired changes are below 1% in magnitude, even though the
separate medians vary with the load on the machine.

### Typed stream helpers

A `[U32]` parameter wraps the source in a lazy traversal. Each additional
traversal carries its own stop flag. The compiler now follows the array
through these layers when every callback forwards one item and the
collector always continues. Returning `iter.map` from a helper also benefits
from keeping the mapper and its source visible to the caller.

The [paired measurements](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/iterators/collect-typed.jsonl) compare 62112c7b with 36fdb2fc
on the same host, using the method above. The first six cases use
one less 64 KiB page each. The filter remains on the checked path.

| Pipeline | Before (µs) | After (µs) | Paired change | Pages |
|---|---:|---:|---:|---:|
| Array | 71.31 | 14.68 | -79.3% | 6 → 5 |
| Borrowed view | 132.96 | 111.97 | -14.0% | 6 → 5 |
| Range | 72.66 | 19.43 | -73.8% | 5 → 4 |
| Two nested helpers | 66.71 | 23.82 | -66.0% | 6 → 5 |
| Helper followed by map | 70.95 | 15.47 | -78.1% | 6 → 5 |
| Helper returning map | 587.45 | 26.71 | -95.5% | 6 → 5 |
| Filter (control) | 46.97 | 47.77 | +0.8% | 3 → 3 |

### Bounded streams

The compiler uses the remaining counts in the stream state. Starting with
the source length, it subtracts each `skip` count down to a minimum of zero
and caps the result at each `take` limit in order. A zip starts with the
shorter length. Collection still evaluates the source once and respects
downstream cancellation.

The [raw pairs](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/iterators/collect-bounded.jsonl) compare [36fdb2fc](https://github.com/mewhhaha/squid-lang/commit/36fdb2fc00abd6dbfbe6861a34bef1abceeaee6c)
with the bounded collection optimization using the same methodology.
Each new case collects 16,384 items. The `take` and window cases start
with the range `0..4294967295u32`. The two zip inputs differ by one
element. The direct pair case sums the stored pairs in the guest and the
runner verifies that checksum. All other cases check each output item.

| Pipeline | Before (µs) | After (µs) | Paired change | Pages |
|---|---:|---:|---:|---:|
| `take` | 47.04 | 12.36 | -73.7% | 5 → 4 |
| `skip` | 79.47 | 23.56 | -70.4% | 5 → 4 |
| `skip` then `take` | 71.10 | 30.95 | -56.5% | 5 → 4 |
| `zip` into pairs | 194.06 | 129.70 | -33.2% | 8 → 6 |
| `zip` then `map` | 169.21 | 121.91 | -28.0% | 8 → 7 |
| `zip_with` | 146.14 | 111.37 | -23.9% | 8 → 7 |
| `zip_arrays` then `map` | 104.92 | 79.90 | -23.7% | 8 → 7 |

To reproduce the bounded cases from the repository root, set `BASELINE` to
the compiler built at 36fdb2fc and use the release CLI.

```sh
export SQUID_HOME="$PWD"
cli=build/squid
SQUIDC_BIN="$BASELINE" "$cli" build benchmarks/iterators/collect.sq build/before.wasm
SQUIDC_BIN="$PWD/compiler-goose/build/squidc-goose" "$cli" build benchmarks/iterators/collect.sq build/after.wasm
taskset -c 4 node --no-liftoff --no-wasm-lazy-compilation benchmarks/iterators/collect.mjs build/before.wasm build/after.wasm
```

### Jumping over skipped items

The [raw pairs](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/iterators/collect-skip.jsonl) compare [cd67d222](https://github.com/mewhhaha/squid-lang/commit/cd67d2220ad29810e38ad7f7b54a3933a7fc7d5a)
with the compiler that advances the source index before the loop. Use the
commands above with `BASELINE` built at cd67d222. The runner checks each
returned array or checksum. It records 100 alternating pairs after 20
warm-up pairs on Node 24.19.0, Linux x86-64, Ryzen 7 7800X3D, CPU 4.
Machine load varied between runs. Compare times within each pair.

| Pipeline | Before (µs) | After (µs) | Paired change |
|---|---:|---:|---:|
| Range → skip → sum | 19.97 | 0.23 | -98.9% |
| Array → typed helper → skip → sum | 21.69 | 1.46 | -93.2% |
| Host view → skip → sum | 21.00 | 0.21 | -99.0% |
| Array and view → zip_with → skip → sum | 25.67 | 4.14 | -83.8% |
| Range → skip → collect | 42.34 | 22.07 | -47.9% |
| Range → skip → take → collect | 55.44 | 32.63 | -41.0% |

The sums keep the last eight of 16,384 items. The array cases include
generating the inputs. The host view reads preloaded U32s. The collection
cases skip 16,384 items and return the next 16,384. Guest memory size
was unchanged in all 24 cases. The benchmark module grew by 352 bytes
(37,627 to 37,979).

The jump uses the remaining skip count at loop entry. It leaves the final
item of an earlier `take` to the loop so the producer still receives its
stop signal. Zips check both input lengths before jumping. A filter,
effectful callback or potentially trapping operation ahead of `skip`
keeps the original traversal.

### Custom seekable producers

[seek.sq](seek.sq) uses a cursor in a `for ever` loop. The first three
routes sum the last eight values of the same producer. `walk` starts at zero
and calls `iter.skip` on an ordinary stream. `seek` passes the factory to
`iter.seekable` before calling `iter.skip`. The control, `direct`, opens
the producer at the requested offset.

| Input items | Walk (µs) | Seek (µs) | Direct (µs) |
|---:|---:|---:|---:|
| 8 | 0.027 | 0.034 | 0.031 |
| 16,384 | 9.945 | 0.034 | 0.031 |
| 1,048,576 | 649.796 | 0.035 | 0.032 |

The explicit offset kept the cost close to the direct call as the prefix
grew. With no prefix to skip, the wrapper cost about 7 ns more than
walking. These numbers measure a producer with constant-time positioning.
The factory determines the cost of seeking.

[Raw samples](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/iterators/seek.jsonl) are nanoseconds per call on Node 24.19.0,
Linux x86-64, Ryzen 7 7800X3D, CPU 4. The runner rotates execution order
and records 100 rounds after 20 warm-ups. Each sample averages 128 calls
except the two long walks, which use one call per round. Each call includes
the invocation finish hook and a checksum check.

```sh
export SQUID_HOME="$PWD"
build/squid build benchmarks/iterators/seek.sq build/seek.wasm
taskset -c 4 node --no-liftoff --no-wasm-lazy-compilation benchmarks/iterators/seek.mjs build/seek.wasm
```

### Seeking through stream adapters

The [composed routes](seek.sq) also sum the final eight items. Both
`mapped` and `mixed` double each value. The chained and mixed cases
skip half the prefix first, then skip the other half. The mixed route
places a take and a map between the two skips.

[Paired measurements](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/iterators/seek-offsets.jsonl) use the same host and runner as
above. The baseline uses [214691a1](https://github.com/mewhhaha/squid-lang/commit/214691a14780ecc680bf2b5115f2babca5e2bec3)
and its standard library. The old map and take required an ordinary
stream, so the baseline starts those two routes with `iter.skip 0`.
Chained and mixed use identical source on both builds. The runner
rotates all routes in one process. It times a single call for each
long baseline walk and batches 128 calls for short operations.

Median time per call in microseconds, including the invocation finish hook.

| Pipeline | 16,384 before | 16,384 after | 1,048,576 before | 1,048,576 after |
|---|---:|---:|---:|---:|
| Map → skip | 267.768 | 0.057 | 18,073.157 | 0.067 |
| Take → skip | 21.000 | 0.059 | 1,348.072 | 0.069 |
| Skip → skip | 10.560 | 0.058 | 649.336 | 0.068 |
| Skip → take → map → skip | 9.690 | 0.060 | 617.636 | 0.068 |

At 1,048,576 items, opening the cursor directly took 52 ns. The
mixed pipeline took 68 ns. At eight items, where there is no prefix
to skip, the mixed pipeline took 38 ns before and 38 ns after.

When the compiler can see one traversal and prove the intervening
maps safe to omit, it combines the skips before opening the cursor.
Each take limits how much of its input can be discarded. A skip that
exhausts the window can avoid opening the cursor altogether. If the
combined offset exceeds `U32.max`, the callback consumes the excess.
A filter, an unknown mapper, or a call that might trap can still require
walking a prefix.

The [24 collection controls](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/iterators/collect-offsets.jsonl) retained the same
guest memory sizes. The ordinary range → skip → take → collect case
went from 16.32 to 14.61 µs. The full collection benchmark grew from
38,197 to 38,415 Wasm bytes.

To reproduce the comparison, set `BASE` to the baseline checkout with
its release compiler built. Pass that Wasm as the optional second file
after the current build.

```sh
sed '/^\/\/ Helpers used/,$d; /^io mapped /,/^io chained /s/return iter.seekable (rows length)$/& |> iter.skip 0/' \
  benchmarks/iterators/seek.sq > build/seek-before.sq
"$BASE/compiler-goose/build/squidc-goose" build-project build/seek-before.sq \
  build/seek-before.wasm --std-root "$BASE/std" --prelude "$BASE/std/prelude.sq"
taskset -c 4 node --no-liftoff --no-wasm-lazy-compilation \
  benchmarks/iterators/seek.mjs build/seek.wasm build/seek-before.wasm
```

### Seeking through helpers

The [helper comparison](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/iterators/seek-helpers.jsonl) uses identical [Squid source](seek.sq)
on [ba245df5](https://github.com/mewhhaha/squid-lang/commit/ba245df5b87e74e4d28979ae2d93bb1a33bf0cb9)
and the updated compiler. The runner uses the same host, warm-up, sampling
and checksum checks as the adapter comparison. Each route consumes the
last eight items. The forwarding helper leaves them unchanged. The other
four double them.

Median time per call in microseconds, including the invocation finish hook.

| Helper | 16,384 before | 16,384 after | 1,048,576 before | 1,048,576 after |
|---|---:|---:|---:|---:|
| Factory with skip, take and map | 307.454 | 0.047 | 21,066.856 | 0.066 |
| Typed map | 11.820 | 0.039 | 961.245 | 0.058 |
| Typed comprehension | 10.430 | 0.038 | 951.474 | 0.058 |
| Forwarded step and seed | 205.868 | 0.042 | 14,078.050 | 0.056 |
| Map calling an `@[noinline]` function | 247.129 | 0.046 | 16,463.671 | 0.055 |

At 1,048,576 items, the direct cursor took 47 ns per call and the typed
comprehension took 58 ns. With eight items and no prefix to skip, the
comprehension took 49 ns before and 47 ns after.

The compiler keeps a known producer visible through short, straight-line
stream factories. It checks for one traversal and follows the callback to
prove that each input produces one output, subject to take and skip limits.
It can inspect a scalar helper while leaving the retained calls out of
line. A filter, extra yields or a runtime choice of producer can still
require walking the prefix. The speedup here depends on a cursor that
can start at any row in constant time.

Set `BASE` to the baseline checkout with its release compiler built.

```sh
export SQUID_HOME="$PWD"
build/squid build benchmarks/iterators/seek.sq build/seek.wasm
"$BASE/compiler-goose/build/squidc-goose" build-project benchmarks/iterators/seek.sq \
  build/seek-before.wasm --std-root "$BASE/std" --prelude "$BASE/std/prelude.sq"
taskset -c 4 node --no-liftoff --no-wasm-lazy-compilation \
  benchmarks/iterators/seek.mjs --helpers build/seek.wasm build/seek-before.wasm
```

### Skipping predictable filter matches

[filters.sq](filters.sq) sums the final eight of `n` matching items. Each
case calls `iter.skip (n - 8)`. The input lengths differ. The even test
reads from `0..2*n`, the shifted test from `5..3*n+5`, and the low-bit
test from `0..4*n`. The two threshold cases select opposite halves of
`0..2*n`. The window takes the first `n` even items from `0..4*n`.

The [raw samples](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/iterators/filters.jsonl) compare the same source with
[f3631dc6](https://github.com/mewhhaha/squid-lang/commit/f3631dc6cc7aa9c7d0edb2400055bc1750cdb2d4)
and the updated compiler, each with its own standard library. The runner
uses the host and sampling method above. It checks every sum, rotates
the routes and records 100 rounds after 20 warm-ups.

Median time per call in microseconds, including the invocation finish hook.

| Predicate | 16,384 before | 16,384 after | 1,048,576 before | 1,048,576 after |
|---|---:|---:|---:|---:|
| `i % 2 == 0` | 23.285 | 0.032 | 1,334.767 | 0.042 |
| `i % 3 == 2` from 5 | 31.779 | 0.038 | 2,457.787 | 0.049 |
| `i >= n` | 20.750 | 0.030 | 1,349.963 | 0.039 |
| `i < n` | 17.320 | 0.030 | 1,228.303 | 0.040 |
| Even, then take n | 27.140 | 0.038 | 1,797.035 | 0.043 |
| `(i & 3) == 1` | 34.220 | 0.032 | 2,530.251 | 0.037 |

At 1,048,576 matches, directly computing the last eight even values took
43 ns per call and the even filter took 42 ns. At eight matches, where
there is no prefix to skip, the even filter took 33 ns before and 32 ns after.
The extra positioning code grew this benchmark from 10,226 to 11,056 Wasm
bytes. The existing `seek.sq` and `collect.sq` benchmarks produced identical
Wasm on both compilers.

For a threshold comparison, the compiler narrows the loop bounds. For a remainder
or a low-bit mask, it computes the first matching value, the number of
matches and the stride between them. The skip counts those matches.
An oversized skip consumes only the matches available in the current
range. The rest can carry over into a later range or a final yield.

For arbitrary scores, see [seeking through arbitrary records](#seeking-through-arbitrary-records)
for the cost of building and reusing a match index.

To reproduce, set `BASE` to a checkout of f3631dc6 with its release compiler built.

```sh
export SQUID_HOME="$PWD"
build/squid build benchmarks/iterators/filters.sq build/filters.wasm
"$BASE/compiler-goose/build/squidc-goose" build-project benchmarks/iterators/filters.sq \
  build/filters-before.wasm --std-root "$BASE/std" --prelude "$BASE/std/prelude.sq"
taskset -c 4 node --no-liftoff --no-wasm-lazy-compilation \
  benchmarks/iterators/seek.mjs --filters build/filters.wasm build/filters-before.wasm
```

## Seeking through arbitrary records

[The benchmark](indexed.sq) reads pages of eight matches from 65,536
four-word rows. The [runner](indexed.mjs) supplies pseudorandom scores
and checks every result against an independent JavaScript selection.
Each timed invocation constructs the rows, performs one of the following
strategies, and finishes the invocation.

- **Scan** runs a lazy filter from the start for each page.
- **Snapshot** copies the matching rows once with `array.filter` and
  slices the resulting array directly for each page.
- **Index** builds `iter.indexed_filter` once. Each `iter.skip` starts
  at the requested match position and `iter.take` stops after eight rows.

The [raw samples](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/iterators/indexed.jsonl) include setup and index construction
even for a single page. With zero pages, the scan column measures row
construction alone. The 32-page workload walks backwards from the last
page. Longer runs cycle through 64 pages at either end of the matches.
They compare only the two reusable selections.

Median thread CPU time in microseconds per invocation on Node 24.19.0, Linux x86-64,
Ryzen 7 7800X3D, CPU 4. The runner rotates workloads and strategies
for 20 warm-up rounds and 100 measured rounds. To account for coarse CPU
timers, each sample averages 32 independent invocations, except for the
32-page scan which takes one invocation per sample. The raw samples also
include wall time in nanoseconds. Other builds were active during the run.

| Matches | Pages | Scan | Snapshot | Index |
|---:|:---|---:|---:|---:|
| 1,042 | Build only | 86.6 | 199.4 | 184.6 |
| 1,042 | First page | 91.3 | 196.7 | 186.7 |
| 1,042 | Last page | 324.2 | 191.8 | 184.5 |
| 1,042 | 32 near end | 6,898.5 | 194.0 | 185.2 |
| 1,042 | 4,096 near start | — | 311.4 | 519.4 |
| 1,042 | 4,096 near end | — | 308.3 | 518.8 |
| 32,988 | Build only | 90.9 | 451.2 | 383.1 |
| 32,988 | First page | 89.7 | 451.2 | 383.7 |
| 32,988 | Last page | 555.5 | 452.8 | 388.9 |
| 32,988 | 32 near end | 14,905.5 | 456.9 | 387.1 |
| 32,988 | 4,096 near start | — | 570.3 | 714.1 |
| 32,988 | 4,096 near end | — | 572.8 | 706.0 |

For 32 late pages, repeated filtering used about 37–39 times as much
CPU time as indexing. For 4,096 pages of the dense selection, the index
took about 714 µs near the start and 706 µs near the end. A copied
snapshot took 573 µs near the end. Contiguous rows avoid the extra
lookup on each read. For just the first page, lazy filtering won at
both densities because it could stop early.

The position array stores four bytes per match. At 32,988 matches its
payload is 131,952 bytes. The row snapshot holds 527,808 bytes. These
figures exclude array capacity, allocator overhead and the original rows.
The index keeps those rows borrowed until the last use.

Run these commands from the repository root after building the release CLI and compiler.

```sh
export SQUID_HOME="$PWD"
build/squid build benchmarks/iterators/indexed.sq build/indexed.wasm
taskset -c 4 node --no-liftoff --no-wasm-lazy-compilation \
  benchmarks/iterators/indexed.mjs build/indexed.wasm
```

## Bitmap and position indexes

[The bitmap benchmark](bitmap.sq) compares `iter.bitmap_filter` and
`iter.indexed_filter` on the same 65,536 four-word rows and pseudorandom
scores as the preceding benchmark. The bitmap stores 64 rows per word
and one cumulative match count per eight words. To seek, it binary
searches the counts and finds the requested set bit within that block.
It only performs this search once per page.

### Memory

The [runner](bitmap.mjs) builds each index over host-backed scores in
a fresh Wasm instance so the guest does not need to allocate the rows.
It checks each index's `index_bytes` against the expected payload and
records the guest linear memory size before and after the call. All
guests started at 64 KiB.

| Matches | Positions payload | Bitmap payload | Final guest memory, positions | Final guest memory, bitmap |
|---:|---:|---:|---:|---:|
| 1,042 | 4,168 B | 8,704 B | 64 KiB | 64 KiB |
| 2,068 | 8,272 B | 8,704 B | 128 KiB | 64 KiB |
| 32,988 | 131,952 B | 8,704 B | 576 KiB | 64 KiB |

The payload excludes unused capacity and headers. Guest memory includes
the runtime, allocator, space from growing arrays and the result packet.
It grows in 64 KiB pages and does not shrink at invocation end. These
measurements exclude host input memory.

The bitmap uses 8,192 bytes for bits plus 512 bytes for cumulative counts.
At 2,176 matches its payload equals the position array. At 32,988 matches
it saves 93.4%. For sparse selections, storing positions saves space.

### Build and lookup time

All times below use median wall time per invocation. The first two columns
of timings estimate build time by subtracting the median time to create
the rows alone from the time to create the rows and index. The last two
include creating the rows, building the index and reading 32 pages of
eight matches backwards from the last page.

| Matches | Build positions (µs) | Build bitmap (µs) | 32 pages, positions (µs) | 32 pages, bitmap (µs) |
|---:|---:|---:|---:|---:|
| 1,042 | 61.6 | 66.1 | 106.3 | 117.1 |
| 2,068 | 59.3 | 63.8 | 104.6 | 114.4 |
| 32,988 | 211.9 | 64.3 | 256.5 | 111.1 |

For lookup costs, each invocation reads 32,768 pages at offsets spread
across the selection by a multiplicative hash. Subtracting the median
zero-query invocation and dividing by 32,768 gives the estimated cost
per page, including offset calculation, row reads and checksum.

| Matches | One row, positions (ns) | One row, bitmap (ns) | Eight rows, positions (ns) | Eight rows, bitmap (ns) |
|---:|---:|---:|---:|---:|
| 1,042 | 6.7 | 28.8 | 45.4 | 78.4 |
| 2,068 | 7.2 | 32.8 | 47.5 | 66.9 |
| 32,988 | 9.0 | 36.1 | 50.3 | 75.8 |

The bitmap built faster on the dense data and won the 32-page workload.
The position index had lower lookup costs at every density. For many
reads of the same selection, consider how much memory you can spend
to avoid the bitmap search.

The [raw results](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/iterators/bitmap.jsonl) at [602998bc](https://github.com/mewhhaha/squid-lang/commit/602998bc) include thread CPU time in microseconds
and wall time in nanoseconds. The runner rotates routes and workloads,
checks every checksum against JavaScript, and records 60 rounds after
12 warm-ups. Each sample averages 128 calls for row creation alone, 48
for builds and short runs, or six for long runs. Each call includes
the invocation finish hook. Other builds were active on this Linux
x86-64 Ryzen 7 7800X3D host running Node 24.19.0.

Run from the repository root with the release CLI and compiler built.

```sh
export SQUID_HOME="$PWD"
build/squid build benchmarks/iterators/bitmap.sq build/bitmap.wasm
taskset -c 4 node --no-liftoff --no-wasm-lazy-compilation \
  benchmarks/iterators/bitmap.mjs build/bitmap.wasm
```

## Adaptive index selection

`iter.adaptive_filter` minimizes the logical size of the selected index.
It evaluates the predicate once per row and chooses among three layouts.

- Global positions cost four bytes per match.
- A global bitmap costs eight bytes per 64 rows and four per 512 rows,
  rounding each group up.
- A block index costs eight bytes per 512-row block for a cumulative
  count and buffer offset. Empty and full blocks need no further data.
  Other blocks use the smaller of local 16-bit positions and bitmap words.
  A full-length block uses positions through 32 matches, then bitmap words.
  The final block can be shorter.

Ties favor global positions, then the global bitmap. A block seek
searches the cumulative counts once, then visits the remaining blocks in
order until the consumer stops. There is no single global density cutoff.

### Mixed densities

The original [mixed benchmark](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/iterators/mixed.jsonl) compared the whole-array policy at
[6eee0143](https://github.com/mewhhaha/squid-lang/commit/6eee0143)
with the first block implementation at
[71062e5c](https://github.com/mewhhaha/squid-lang/commit/71062e5c).
The [runner](bitmap.mjs) checks the selected representation, exact payload
and query checksums against independent JavaScript results.
The samples cover 128 blocks of 512 four-word rows.
Within each block, a permutation spreads the matches across the rows.

| Dataset | Matches per block | Total | Previous bytes | Current bytes | Saved |
|---|---|---:|---:|---:|---:|
| Rare | 256 every 32nd block, one elsewhere | 1,148 | 4,592 | 1,528 | 66.7% |
| Islands | 256 every eighth block, zero elsewhere | 4,096 | 8,704 | 2,048 | 76.5% |
| Bands | 252 in the first half, four in the second | 16,384 | 8,704 | 5,632 | 35.3% |
| Alternating | Four and 252 in alternating blocks | 16,384 | 8,704 | 5,632 | 35.3% |
| Uniform | 128 everywhere | 16,384 | 8,704 | 8,704 | 0% |
| Sparse | Two everywhere | 256 | 1,024 | 1,024 | 0% |
| Full | Alternating empty and full blocks | 32,768 | 8,704 | 1,024 | 88.2% |

Uniform and sparse retained the original global bitmap and position list
respectively. All other datasets selected blocks.

### Time and working memory

Each cell shows **previous / current** median wall time. Setup includes
creating the rows and building the index. The 32-page workload includes
setup and reads eight matches per page, walking backwards from the last
page. The scattered estimates subtract setup from the median time for
32,768 probes and divide by the number of probes. They include offset
calculation, row reads and the checksum.

| Dataset | Setup (µs) | Setup + 32 pages (µs) | Scattered row (ns) | Scattered eight-row page (ns) |
|---|---:|---:|---:|---:|
| Rare | 111.0 / 113.1 | 113.2 / 116.1 | 5.5 / 30.4 | 27.3 / 58.6 |
| Islands | 108.2 / 110.0 | 110.4 / 112.6 | 27.7 / 31.8 | 55.7 / 59.7 |
| Bands | 108.7 / 113.7 | 111.1 / 115.9 | 33.4 / 37.5 | 57.7 / 64.4 |
| Alternating | 108.6 / 114.0 | 110.5 / 116.0 | 32.9 / 37.1 | 57.0 / 62.9 |
| Uniform | 108.6 / 109.7 | 110.2 / 111.2 | 29.5 / 31.0 | 57.6 / 60.7 |
| Sparse | 110.6 / 110.4 | 111.8 / 111.7 | 5.8 / 5.8 | 27.7 / 27.0 |
| Full | 108.5 / 109.4 | 110.3 / 111.4 | 33.3 / 20.6 | 57.1 / 42.9 |

The largest lookup penalty came from replacing direct global positions
with a directory search on Rare. Choose `iter.indexed_filter` for repeated
random reads when the extra storage is acceptable. Full blocks avoided
reading bitmap words entirely.

The first block implementation held the initial bitmap alongside the
compacted buffers during construction.
Repeating each layout over 1,048,576 host-backed scores in fresh guests
showed the cost. Guest linear memory grew from an initial 64 KiB to
192 KiB under the previous policy and 256 KiB with blocks for Islands,
Bands and Alternating. Rare went from 320 to 192 KiB. The other three
ended at 192 KiB with both policies. These numbers include the allocator
and spare capacity. They exclude the input.

### Density sweep and reproduction

The [density sweep](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/iterators/adaptive.jsonl) sets the low bit of each score using
a shuffled row order to produce eleven exact match counts. With 2,176
matches on 65,536 rows, the two global choices tie at 8,704 bytes and
blocks use 5,376 bytes. With 4,096 matches spread this way, the selected
block payload is 8,570 bytes, compared with 2,048 for Islands at the same
count. The [earlier sweep](https://github.com/mewhhaha/squid-lang/blob/6eee0143/benchmarks/iterators/README.md#adaptive-index-selection)
describes the two global choices alone.

Both mixed builds use `@[noinline]` on the benchmark query helper. Without
it, the compiler inlined the previous query and kept the larger new query
out of line, changing timings even on the two unchanged layouts. The
runner rotates datasets and versions over 12 warm-ups and 60 measured
rounds. It averages 48 calls for setup and short workloads or six for
scattered probes, including the invocation finish hook. Measurements used
Node 24.19.0 on Linux x86-64, CPU 4 of a Ryzen 7 7800X3D, with other
builds active.

To compare the current checkout against the whole-array policy, run

```sh
export SQUID_HOME="$PWD"
BASE=$(mktemp -d)
git archive 6eee0143 std benchmarks/iterators/bitmap.sq | tar -x -C "$BASE"
sed -i '/^func query/i@[noinline]' "$BASE/benchmarks/iterators/bitmap.sq"
compiler-goose/build/squidc-goose build-project "$BASE/benchmarks/iterators/bitmap.sq" \
  build/whole.wasm --std-root "$BASE/std" --prelude "$BASE/std/prelude.sq"
build/squid build benchmarks/iterators/bitmap.sq build/bitmap.wasm
taskset -c 4 node --no-liftoff --no-wasm-lazy-compilation \
  benchmarks/iterators/bitmap.mjs build/bitmap.wasm --mixed build/whole.wasm
taskset -c 4 node --no-liftoff --no-wasm-lazy-compilation \
  benchmarks/iterators/bitmap.mjs build/bitmap.wasm --adaptive
```

## Directory search and construction memory

The [directory benchmark](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/iterators/directory.jsonl) compares both versions of
`iter.adaptive_filter` against the same independently generated matches,
layout costs and page checksums. **Before** is [71062e5c](https://github.com/mewhhaha/squid-lang/commit/71062e5c).
All selected layouts and logical payload sizes stayed the same.

At [799c848d](https://github.com/mewhhaha/squid-lang/commit/799c848d),
both the global bitmap and mixed blocks began probing three boundaries
per round to narrow the search to one quarter of the directory. The probes
can run independently, halving the number of dependent search steps on
large directories. Equal cumulative counts represent empty blocks.
The search finds the first count strictly greater than the requested
offset, so it skips runs of empty blocks without scanning them.

### Construction memory

The builder stages up to two matches per block on average as 16-bit
positions. Through that limit global positions are guaranteed to win
because they fit in the cost of the block directory alone. Above it,
the builder expands the prefix once and continues with bitmap words.
Mixed indexes reuse the position buffer and compact dense words in place.
A truncated word array can retain spare capacity.

The table reports **before / after** guest linear memory in KiB. Each
measurement starts with a fresh 64 KiB Wasm guest, builds one index over
host-backed scores and records the final memory size. Wasm pages only
grow, so this captures the high-water mark to 64 KiB granularity. It
includes allocator overhead, scratch buffers and the selected index.
It excludes input storage and does not measure live heap bytes or RSS.

| Dataset | 1,048,576 rows | 8,388,608 rows |
|---|---:|---:|
| Rare | 192 / 192 | 1,280 / 1,280 |
| Islands | 256 / 192 | 1,344 / 1,280 |
| Bands | 256 / 192 | 1,792 / 1,280 |
| Alternating | 256 / 192 | 1,792 / 1,280 |
| Uniform | 192 / 192 | 1,152 / 1,216 |
| Sparse | 192 / 128 | 1,280 / 320 |
| Full | 192 / 192 | 1,216 / 1,280 |
| Empty | 192 / 64 | 1,152 / 192 |

At 8,388,608 rows, the position buffer for Uniform and Full
costs four bytes per block without displacing any other buffer. For
Uniform, use `iter.bitmap_filter` if you know the distribution in advance.

### Lookup time

The timings use the same seven layouts as the mixed benchmark. The
large input repeats the small one 16 times. Each cell gives the median
**before / after** thread CPU time over 60 rounds following 12 warm-ups.
Other builds were active on this machine, so the tables use thread CPU
time to exclude time waiting to run. The raw samples also include wall
time. The runner rotates case and version order between rounds.

Setup includes creating four-word rows, filtering them and building the
index. The short workload includes setup and 32 eight-row pages from the
end. The scattered row and page estimates subtract median setup from
the median total, then divide by the number of probes. This includes
calculating offsets, reading rows and computing checksums.

For 65,536 rows (128 blocks), each round averages 48 setup or short calls
and six calls with 32,768 scattered probes each.

| Dataset | Setup (µs) | Setup + 32 pages (µs) | Scattered row (ns) | Scattered eight-row page (ns) |
|---|---:|---:|---:|---:|
| Rare | 200.3 / 205.5 | 201.8 / 204.1 | 47.3 / 44.2 | 101.4 / 98.6 |
| Islands | 193.2 / 196.0 | 196.1 / 200.0 | 51.1 / 49.5 | 96.3 / 93.3 |
| Bands | 200.1 / 201.2 | 201.2 / 202.4 | 58.1 / 59.2 | 103.4 / 104.2 |
| Alternating | 196.9 / 197.5 | 196.2 / 204.9 | 57.6 / 55.1 | 101.9 / 99.2 |
| Uniform | 191.8 / 194.0 | 187.6 / 200.0 | 46.0 / 45.7 | 96.5 / 95.4 |
| Sparse | 187.2 / 184.0 | 190.3 / 188.1 | 9.5 / 9.9 | 46.3 / 48.0 |
| Full | 193.8 / 197.2 | 195.3 / 200.9 | 30.3 / 28.3 | 72.4 / 70.2 |

For 1,048,576 rows (2,048 blocks), each round averages four setup calls
and two calls with 65,536 scattered probes each.

| Dataset | Setup (µs) | Scattered row (ns) |
|---|---:|---:|
| Rare | 3,380.6 / 3,336.0 | 58.3 / 54.0 |
| Islands | 3,234.4 / 3,314.0 | 73.2 / 69.2 |
| Bands | 3,217.8 / 3,350.6 | 113.8 / 119.7 |
| Alternating | 3,335.4 / 3,324.2 | 105.6 / 98.2 |
| Uniform | 3,077.9 / 3,243.4 | 94.1 / 103.7 |
| Sparse | 3,254.8 / 3,112.4 | 13.3 / 13.7 |
| Full | 3,230.9 / 3,333.1 | 54.0 / 52.7 |

Across the six layouts that search a directory, the median percentage
reduction in estimated single-row CPU time was 3.7% at 128 blocks and
4.0% at 2,048 blocks. Sparse uses direct positions and serves as a
control. At 2,048 blocks, Rare and Alternating saved about 7%, while
Bands took 5% longer and Uniform took 10% longer. Setup was up to 5.4%
slower. The changes mainly help repeated seeks.

Treat the timing estimates as workload-specific. These measurements
used Node 24.19.0 on CPU 4 of a Ryzen 7 7800X3D under Linux with other
builds running. Across those same six layouts, the median of the paired
CPU savings for a complete invocation including setup and all scattered
single-row probes was 3.5% at 128 blocks and 0.3% at 2,048 blocks.
Small differences are sensitive to contention and the setup subtraction.

### Reproduction

Build the release compiler and CLI, then run the following from the
repository root. Both builds use the same query helper and compiler.

```sh
export SQUID_HOME="$PWD"
BASE=$(mktemp -d)
git archive 71062e5c std benchmarks/iterators/bitmap.sq | tar -x -C "$BASE"
compiler-goose/build/squidc-goose build-project "$BASE/benchmarks/iterators/bitmap.sq" \
  build/before.wasm --std-root "$BASE/std" --prelude "$BASE/std/prelude.sq"
build/squid build benchmarks/iterators/bitmap.sq build/bitmap.wasm
taskset -c 4 node --no-liftoff --no-wasm-lazy-compilation \
  benchmarks/iterators/bitmap.mjs build/bitmap.wasm --directory build/before.wasm
```

## Uniform bitmap lookup

The original Uniform case took 10% longer per lookup with four-way search
than with binary search at 2,048 blocks. That number varied under load.
A controlled comparison that changed only the search back to binary
gave inconsistent results. Both searches still walk a directory even
when a single calculation can identify the block.

For a global bitmap with `n` blocks and `total` matches, a valid offset
predicts block `floor(offset * n / total)`. The product uses 64 bits.
The index accepts the prediction only when the previous cumulative count
is at most the offset and the block's count exceeds it. Otherwise it
runs the four-way search. The empty and past-end cases return before
division. Mixed blocks still use four-way search directly. There is no
new metadata or construction pass.

### Results

The [focused comparison](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/iterators/uniform.jsonl) uses three builds of the same
[query](bitmap.sq). Binary is [71062e5c](https://github.com/mewhhaha/squid-lang/commit/71062e5c),
four-way is [799c848d](https://github.com/mewhhaha/squid-lang/commit/799c848d)
and estimate adds the checked prediction to four-way. Each row gives
**estimated thread CPU nanoseconds per scattered single-row query**.
The last column measures the median percentage CPU saving across paired
whole invocations against four-way, including setup.

| Engine | Blocks | Layout | Binary | Four-way | Estimate | Whole invocation saved |
|---|---:|---|---:|---:|---:|---:|
| V8 | 128 | Uniform | 45.0 | 44.1 | 37.8 | 19.2% |
| V8 | 2,048 | Uniform | 74.5 | 77.7 | 55.1 | 16.8% |
| V8 | 2,048 | Jitter | 79.9 | 75.6 | 50.4 | 17.6% |
| V8 | 2,048 | Skew | 76.7 | 80.2 | 69.0 | 5.4% |
| Goose wtime x64 | 128 | Uniform | 149.4 | 166.5 | 151.3 | 6.7% |
| Goose wtime x64 | 2,048 | Uniform | 265.4 | 275.8 | 248.3 | 6.8% |
| Goose wtime x64 | 2,048 | Jitter | 244.8 | 250.8 | 214.0 | 7.6% |
| Goose wtime x64 | 2,048 | Skew | 243.2 | 266.2 | 274.6 | −2.3% |

Every layout selects 25% of rows and uses the global bitmap. Uniform
has 128 matches per block. Jitter alternates 129 and 127. Skew repeats
64 blocks with 176 matches followed by 64 with 80. Of 65,536 large
probes, the predicted block was correct for 65,536, 65,280 and 1,408
respectively. Skew almost always pays for both the estimate and the
search. Its native lookup cost rose by 3.2%. V8 results for Skew varied
in direction across exploratory runs.

A separate [repeat of the seven-layout benchmark](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/iterators/uniform-control.jsonl)
compared four-way and estimate using `bitmap.mjs --directory`. At
2,048 blocks, Uniform fell from 49.2 to 38.6 ns per query in V8. The
paired whole invocation saved 18.9%. Each other layout took the same
code path as before and paired changes at that size stayed within 2.5%.
All selected layouts, logical sizes and measured guest memory sizes
were unchanged. Absolute timings varied with other builds on this host.

### Method and reproduction

The [driver](uniform.py) uses the same scores for [V8](uniform.mjs)
and the Goose wtime x64 backend. It verifies every checksum against the
matching source rows. Each workload rotates the build order over six
warm-ups and 30 measured rounds. For 128 blocks (65,536 rows) it uses
32,768 queries. For 2,048 blocks (1,048,576 rows) it uses 65,536.
Subtract median setup CPU time from median total CPU time and divide
by the query count to estimate the cost per lookup. V8 averages batches
of calls to amortize its coarse CPU clock. The native driver measures
one call with the thread CPU clock. Both include the invocation finish
hook and exclude compiling and loading the module.

Run on Linux x64 with the release Goose compiler, Python 3, Node 24.19.0
and the sibling Goose wtime build. The recorded x64 compiler executable
`wtime-aot.host.elf` had SHA-256
`f145a09b8c3a62e31d82141aa71e59c3bb615d61ae1246344dd380d091520774`.
This path uses the Squid compiler and wtime directly.

```sh
export WTIME_AOT_BIN="$PWD/../wtime/build/wtime-aot"
OUT=$(mktemp -d)
for rev in 71062e5c 799c848d HEAD; do
  mkdir "$OUT/$rev"
  git archive "$rev" std | tar -x -C "$OUT/$rev"
  compiler-goose/build/squidc-goose build-project "$PWD/benchmarks/iterators/bitmap.sq" \
    "$OUT/$rev.wasm" --std-root "$OUT/$rev/std" --prelude "$OUT/$rev/std/prelude.sq"
done
taskset -c 4 python3 benchmarks/iterators/uniform.py \
  "$OUT/71062e5c.wasm" "$OUT/799c848d.wasm" "$OUT/HEAD.wasm"
taskset -c 4 node --no-liftoff --no-wasm-lazy-compilation \
  benchmarks/iterators/bitmap.mjs "$OUT/HEAD.wasm" --directory "$OUT/799c848d.wasm"
```
