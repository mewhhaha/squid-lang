# Updating nested pairs in place

On wtime 0.18.34 x64 the [nested fixture](../../../../compiler-goose/tests/fixtures/consumer_nested.sq)
took **66.1% less time** after specialization and **56.3% less time**
than [consume.four](../../../../compiler-goose/tests/fixtures/consumer_four.sq).
It kept the result `((sum, count), (min, max))`. The library is unchanged.
The [cancellation tests](../../../consumer-cancellation/README.md) cover
the safety conditions and the cases where ordinary lowering remains.

![Native x64 time and stack moves](times.png)

## Measurements

Wall medians in milliseconds per call include transfer of 100,000 ascending
U32s. Percentages use median within-round ratios. Each column has 108
rounds across three fresh processes on logical CPU 5 of a shared Ryzen
7 3800X. Each process warmed up for 12 rounds, then measured 36 rounds of
three calls per case in rotating and reversed order.

| Module | Wasm bytes | [PR x64 0.18.10](0.18.10.csv) | [x64 0.18.34](0.18.34.csv) | [Node 24.12](node.csv) |
| --- | ---: | ---: | ---: | ---: |
| Historical main 705291d7, folds | 7,866 | 8.303 | 5.636 | 6.162 |
| PR 940119d9, nested | 11,982 | 17.369 | 14.216 | 7.655 |
| PR 940119d9, four | 9,856 | 6.473 | 5.595 | 2.811 |
| Before, candidate | 9,336 | 5.003 | 4.627 | 0.485 |
| After, paired | 8,144 | 1.863 | 1.568 | 0.310 |
| Current four, flat | 8,834 | 3.888 | 3.583 | 0.310 |

Paired beat flat in 108 of 108 rounds on each x64 runtime. On the PR
runtime it took 52.1% less time than flat and 77.5% less than historical
main. The two Node runs were effectively tied against flat, 0.1% below
and [0.1% above](node-repeat.csv). Every call checked the wrapping
checksum. All six modules also passed 107 empty, boundary, repeated and
seeded random cases on each engine.

## Why this loop changed

Both versions already resolved the returned callbacks. The [earlier
profile](../2026-12-22-pair-profile/README.md) found that building and
forwarding intermediate pair results added many stack moves. The new
loop checks each leaf directly and recomputes demand from its children.
The finalizers and the visible nested flags stay intact.

[Tracing](trace.csv) the second iteration on x64 0.18.34 counted 445
instructions before and 181 after, including the two helper calls in
each version. Stack loads plus stores fell from 329 to 92, accounting
for 237 of the 264 fewer instructions. This explains the instruction
difference. The timing does not isolate the cost of each instruction,
or predict performance for other consumer trees or processors.

## Reproduction

Use the [previous benchmark instructions](../2026-12-22-consumers/README.md)
to obtain folds, nested, four, candidate and flat, using 5666ccf4 for
the candidate and flat compiler and library. Their hashes are unchanged.
From a fresh directory containing those files, set ROOT to this built
checkout and AOT to either wtime-aot executable. Keep each run's CSVs
separately. Run [trace.sh](../2026-12-22-pair-profile/trace.sh) with
the same measure driver and shared library names as the prior profile
for candidate, paired and flat. [Editable chart](times.svg).

```sh
e="$ROOT/benchmarks/evidence/measurements"
"$ROOT/compiler-goose/build/squidc-goose" build-project \
  "$ROOT/compiler-goose/tests/fixtures/consumer_nested.sq" paired.wasm \
  --std-root "$ROOT/std" --prelude "$ROOT/std/prelude.sq"
sha256sum -c "$e/2026-12-22-paired-steps/modules.sha256"
taskset -c 5 python3 "$e/2026-12-22-consumers/bench.py" "$AOT" --paired
```
