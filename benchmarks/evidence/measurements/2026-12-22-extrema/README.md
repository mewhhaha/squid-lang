# Integer extrema in nested reductions

The [unchanged nested reduction](../../../../compiler-goose/tests/fixtures/consumer_nested.sq)
used **72.6% and 72.7% less thread CPU time** on wtime 0.18.34 x64
for ascending and shuffled input respectively. The same [Wasm modules](modules.sha256)
used **78.2% and 77.5% less** on the PR runtime, wtime 0.18.10.
The nested module shrank from 7,958 to 7,366 bytes.

![Median time for 100,000 U32s](times.png)

## What each change saves

* **Seed only** moves the two optional checks before the loop and calls
  the original min and max helpers. This saved 48.8% and 46.7% on 0.18.34.
* **Inline only** emits integer comparisons and selects, keeping a
  presence check for each accumulator on each iteration. This saved
  70.6% and 70.7%.
* **Both changes** removed another 7.0% and 7.1% relative to
  inlining alone. The gains overlap. Each change lets the compiler
  avoid reconstructing the original callbacks' intermediate results.

Median thread CPU milliseconds per call on 100,000 U32s follow.
Percentages use median within-round ratios. All six cases share one
process in each round. The combined version beat the nested baseline
in all 144 CPU-time comparisons for each order on both x64 runtimes.

| Implementation | 0.18.34 [ascending](ascending.csv) | [Shuffled](shuffled.csv) | 0.18.10 [ascending](ascending-0.18.10.csv) | [Shuffled](shuffled-0.18.10.csv) | 0.18.34 instructions per item, ascending / shuffled |
| --- | ---: | ---: | ---: | ---: | ---: |
| Nested before | 1.650 | 1.382 | 1.751 | 2.317 | 133 / 135 |
| Seed only | 0.834 | 0.736 | 1.012 | 1.286 | 89 / 91 |
| Inline only | 0.478 | 0.405 | 0.410 | 0.639 | 51 / 51 |
| Both changes | 0.426 | 0.376 | 0.381 | 0.593 | 45 / 45 |
| Flat four | 4.655 | 4.158 | 4.643 | 6.582 | 353 / 355 |
| Direct loop | 0.202 | 0.180 | 0.206 | 0.295 | 30 / 30 |

The host was shared. Thread time excludes time spent descheduled.
Paired wall time fell by 72.6% and 72.8% on 0.18.34 and
78.2% and 77.4% on 0.18.10. On 0.18.34 median wall times
were 1.663 / 1.393 ms before and 0.437 / 0.380 ms after
(ascending / shuffled). [Node 24.12](node.csv) measured a 44.3%
reduction and a [repeat](node-repeat.csv) measured 39.4%.
Node measures ascending inputs including transfer. Both Node runs use V8.

## What remains

The 0.18.34 [native trace](trace.csv) shows two calls and 133 executed
instructions in the second ascending iteration before, zero calls and
45 instructions after. The [PR runtime trace](trace-0.18.10.csv)
shows 164 and 52. The hardware counters agree with both traces.

The combined loop used 2.10 times
the thread CPU time of the [direct loop](../2026-12-22-always-continue/loop.sq)
on ascending input. The [flat four](../../../../compiler-goose/tests/fixtures/consumer_four.sq)
control took 11.03 times as long as
the combined loop. This optimization applies to proven pair trees.
Flat four keeps its original lowering.

Both the direct and combined loops compare integers and conditionally
move the winners. The combined loop executes 13 stack stores per
iteration versus one in the direct loop. These stores occur around the
sum and count callbacks. Removing their remaining result copies is
a candidate for a separate experiment. The trace alone cannot assign
the time difference to those stores.

## Reproduce

Use the release compiler from `2e3740ed` for the baseline and this
release compiler for the combined case. The baseline emits the same
nested module as [the previous optimization](../2026-12-22-always-continue/README.md).
Build two development compilers in separate source snapshots with just
[seed-only.patch](seed-only.patch) or [inline-only.patch](inline-only.patch)
applied via `patch -p1`. The patches isolate the two changes for this
benchmark. They are experimental controls, unsuitable for general use.
Each rebuilt control matched its measured Wasm byte for byte.
Check all module hashes against [modules.sha256](modules.sha256).

In an empty directory run the following with absolute paths, once per
runtime. Run the trace after the measurements.

```sh
here=$root/benchmarks/evidence/measurements/2026-12-22-extrema
bash "$here/run.sh" "$root" "$before" "$seed" "$inline" "$after" "$aot"
bash "$here/trace.sh" >trace.csv
```

The [native harness](../2026-12-22-pair-profile/measure.c) pins execution
to CPU 5 on a Ryzen 7 3800X. Each of three processes rotates and reverses
the order over 12 warmup and 48 measured rounds. Only the export is timed.
Input transfer and the fixed seed 142 shuffle run outside the timer.
Hardware counters cover the calling thread. The [Node runner](../2026-12-22-consumers/bench.mjs)
warms up for 12 rounds and measures 36 rounds of three invocations per
case per process. Every timed call checks the checksum. All six modules
also passed [107 cases](../2026-12-22-pair-profile/verify.py) per runtime,
including empty input, endpoints, duplicates and seeded random arrays.
The [regression fixture](../../../../compiler-goose/tests/fixtures/consumer_extrema.sq)
checks the positions of minimum and maximum separately because the
benchmark sum cannot distinguish a swap. [Editable chart](times.svg).
