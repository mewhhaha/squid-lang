# Nested consumer specialization

The nested sum, count, minimum and maximum from [PR 142](https://github.com/mewhhaha/squid-lang/pull/142)
took **69.9% less time** on the PR's x64 runner after specialization.
It beat the old nested implementation in 108 of 108 paired rounds on each
engine. The result is still `((sum, count), (min, max))`.

![Median paired time relative to the historical folds implementation](times.png)

## Measured times

These are wall medians in milliseconds per call, including transfer of
100,000 U32s. Ratios in the chart and text are medians of within-round
ratios. Dividing the two column medians gives a different statistic.

| Implementation | Wasm bytes | Indirect sites | x64 0.18.10 | x64 0.18.34 | Node 24 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Historical main `folds` | 7,866 | 14 | 14.979 | 9.698 | 9.018 |
| PR nested `both` | 11,982 | 18 | 29.370 | 23.567 | 11.735 |
| PR `four` | 9,856 | 4 | 11.912 | 10.036 | 4.382 |
| New compiler, previous library, nested | 10,812 | 4 | 18.186 | 15.462 | 5.197 |
| New nested `both` | 9,336 | 0 | **8.647** | **7.828** | **0.819** |
| New `four` | 8,834 | 0 | 7.221 | 6.272 | 0.512 |

On the PR runtime this rerun measured a 96.4% nested penalty against
historical main and a 21.1% reduction for the original flat version.
The PR reported 101% and 21%. The new nested version took 39.9% less
time than historical main on that runtime, 17.5% less on the current
runtime and 91.6% less in Node. Flat results still cost less on this
workload. Host load varied between experiments. Compare within rounds
and avoid attributing differences between columns to runtime revisions.

## What changed

The earlier `returnedTupleRoot` fast path preserved the outer functions.
Its input here is a tuple of 8 and 10 words. Above 16 words Squid stores
a tuple in memory. Loading the two descriptors back into fresh locals
lost the compiler's association between each function and its captured
values. In the PR Wasm, the two inner steps each dispatch twice per
item. Their partial applications write 32 and 40 temporary bytes.
This is reusable stack storage. The 18 sites in the table are static
module counts, including finalizers.

The inliner now feeds a wide literal's fields directly to the factory's
single unconditional unpack. The existing pattern binder transfers
ownership. The compiler declines before evaluating arguments if it
cannot prove the shape, if the input has another use or if a field
requires a storage snapshot. The library still checks each child's
`more` flag independently and now constructs one `Step` with their OR.

The four remaining indirect sites were the curried min and max steps.
Their factories now return tuples of capture-free lambdas and an empty
seed. A second general rule keeps those lambdas and the caller's choice
of ordering together. The reversed ordering test checks this with a
user-defined type. Neither optimization recognizes library names or
rewrites the tree as a flat tuple.

A separate controlled run on x64 0.18.10 varied the compiler and library
independently. Relative to the original nested pair, the library alone
saved 10.8%, the compiler alone 38.2%, and the two together 70.4%.
The corresponding Node reductions were 0.7%, 58.2% and 93.2%.
These changes interact. The measurements do not separate the costs of
indirect dispatch, temporary writes, branching and later machine-code
optimization. No timings here establish a benefit for arbitrary trees,
dynamic callbacks, owned arrays or other processors.

## Reproduction

The saved main and PR modules came from 705291d7 and 940119d9. The
pre-change compiler also reproduced both PR modules byte for byte.
Use Linux x64 and a fresh output directory. Set `MAIN` to a built source
snapshot of 705291d7, `BEFORE` to the parent of this change, and `AFTER`
to this revision. Use absolute paths. The original guest is
[folds.sq](folds.sq). The two current sources are the tracked compiler
fixtures. Verify [all seven hashes](modules.sha256) before timing.

```sh
set -eu
bench="$AFTER/benchmarks/evidence/measurements/2026-12-22-consumers"
fixtures="$AFTER/compiler-goose/tests/fixtures"
build_consumer() {
  "$1/compiler-goose/build/squidc-goose" build-project "$3" "$4.wasm" \
    --std-root "$2/std" --prelude "$2/std/prelude.sq"
}
build_consumer "$MAIN" "$MAIN" "$bench/folds.sq" folds
build_consumer "$BEFORE" "$BEFORE" "$fixtures/consumer_nested.sq" nested
build_consumer "$BEFORE" "$BEFORE" "$fixtures/consumer_four.sq" four
build_consumer "$BEFORE" "$AFTER" "$fixtures/consumer_nested.sq" stdlib
build_consumer "$AFTER" "$BEFORE" "$fixtures/consumer_nested.sq" split
build_consumer "$AFTER" "$AFTER" "$fixtures/consumer_nested.sq" candidate
build_consumer "$AFTER" "$AFTER" "$fixtures/consumer_four.sq" flat
sha256sum -c "$bench/modules.sha256"
taskset -c 5 python3 "$bench/bench.py" "$AFTER/build/wtime-aot"
```

The runner writes x64.csv and node.csv to the current directory. Use
a separate directory for each run. Pass `--isolate` to substitute the
library-only control for the new flat version. Each runtime launches
three fresh processes. Each warms up for 12 rounds and measures 36
rounds of three calls per case, rotating and reversing the order.
Every call checks the wrapping checksum. Node also checks 107 short,
empty, repeated, overflow and seeded random arrays per module.

The machine was a shared Ryzen 7 3800X pinned to logical CPU 5 with
Node 24.12.0. [x64.csv](x64.csv) and [node.csv](node.csv) are the PR
runner comparison. [x64-0.18.34.csv](x64-0.18.34.csv) and
[node-repeat.csv](node-repeat.csv) are the current runner comparison.
[isolate-x64.csv](isolate-x64.csv) and [isolate-node.csv](isolate-node.csv)
are the separate compiler and library controls with the PR runner.

| wtime-aot | SHA-256 |
| --- | --- |
| PR 0.18.10 | `b331beffd0241b2e2a083c932b4e6b13e1301065c8c32457bbfdb65d33085492` |
| 0.18.34 | `3926b79f7d7cc98f082c8684b628b18b8c5a39f12f720b1b0d75bdc2d083098e` |
