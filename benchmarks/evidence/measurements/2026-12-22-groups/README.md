# Flat and nested consumer groups

[Flat four](../../../../compiler-goose/tests/fixtures/consumer_four.sq)
and [nested pairs](../../../../compiler-goose/tests/fixtures/consumer_nested.sq)
compute the sum, count, minimum and maximum of 100,000 U32s. Both now
execute 28 instructions per item on wtime 0.18.34 x64. The previous
flat version executed 353 on ascending input and 355 on shuffled input.
The [trace](trace.csv) of the second ascending item shows 139 stack
stores and two calls dropping to one store and zero calls. The nested
module is byte-for-byte unchanged. The library source is unchanged too.

## Measurements

The flat reduction used **95.6% less CPU time on ascending input and
95.3% less on shuffled input**. On Node it took **74.2% less wall time**.

| Implementation | Ascending x64 (ms) | Shuffled x64 (ms) | Node (ms) |
| --- | ---: | ---: | ---: |
| `consume.four` at `3eb5f519` | 7.065 | 7.139 | 0.844 |
| `consume.four` with group recognition | 0.316 | 0.332 | 0.209 |
| Nested pairs | 0.332 | 0.348 | 0.204 |
| Handwritten loop | 0.327 | 0.343 | 0.212 |

The small difference between the optimized forms varied across runs.
In an earlier run with the same Wasm the flat and nested versions
were within 0.1% of one another in both orders. The traces and timing
data support comparable performance for this example.

The CPU figures are medians of [ascending](ascending.csv) and
[shuffled](shuffled.csv) native rounds. The [Node](node.csv) column gives
wall time including input transfer on ascending data. Percentages use
within-round ratios. Host load varied. These measurements apply to the
four integer reductions in this fixture. Other groups can keep their
callback calls and cancellation branches.

## Reproduce

Use the release compiler from `3eb5f519` for `before` and the compiler
with [group recognition](../../../consumer-cancellation/README.md) for
`after`. Pass absolute paths and run in an empty directory on Linux x64
with wtime 0.18.34, Node 24, GDB and hardware counter access.

```sh
here=$root/benchmarks/evidence/measurements/2026-12-22-groups
bash "$here/run.sh" "$root" "$before" "$after" "$root/build/wtime-aot"
sha256sum -c "$here/modules.sha256"
python3 "$here/summary.py" .
```

The [native harness](../2026-12-22-pair-profile/measure.c) rotates and
reverses execution order on CPU 5. Each of three processes warms up for
12 rounds and measures 48. Only the export is timed. The [Node harness](../2026-12-22-consumers/bench.mjs)
measures 36 rounds per process after warmup. All four [modules](modules.sha256)
also pass [107 checks](../2026-12-22-pair-profile/verify.py) per runtime,
including empty input, repeats and wrapping sums.
