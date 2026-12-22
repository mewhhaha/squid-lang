# One consumer API for flat and nested tuples

The [flat](../../../../compiler-goose/tests/fixtures/consumer_four.sq)
and [nested](../../../../compiler-goose/tests/fixtures/consumer_nested.sq)
fixtures compute the sum, count, minimum and maximum of 100,000 U32s.
The previous version used `consume.four` or nested `consume.both` calls.
Both now use `consume.all`. All four [x64 traces](trace.csv) show
28 instructions, two stack loads, one stack store and no calls for
the second element. Hardware counters averaged about 28 instructions
per element over the full reduction.

| Shape and runtime | Previous (ms) | All (ms) | Paired change |
| --- | ---: | ---: | ---: |
| Flat x64, ascending | 0.3246 | 0.3250 | +0.09% |
| Nested x64, ascending | 0.3308 | 0.3260 | −1.29% |
| Flat x64, shuffled | 0.3244 | 0.3286 | +0.53% |
| Nested x64, shuffled | 0.3327 | 0.3285 | −0.82% |
| Flat Node, ascending | 0.1636 | 0.1656 | +2.19% |
| Nested Node, ascending | 0.1649 | 0.1647 | −0.15% |

The new nested reduction took 0.13% more CPU time than flat on ascending
input and 0.28% less on shuffled input. Host load varied. In a separate
run of the same modules it took 2.60% and 1.20% more respectively.
A third run after the suite finished measured −0.01% and +0.08%.
These comparisons show no consistent speed advantage for either shape.
The Wasm files shrank from 6,840 to 6,297 bytes for flat groups and
from 7,256 to 6,801 for nested groups. Other layouts can still take
the [ordinary callback path](../../../consumer-cancellation/README.md).

## Method

The table gives medians. Changes are medians of ratios within a round.
The [native harness](../2026-12-22-pair-profile/measure.c) measures thread
CPU time inside the export on [ascending](ascending.csv) and
[shuffled](shuffled.csv) input. Three processes each warm up for 12 rounds
and measure 48, rotating and reversing the execution order. [Node](node.csv)
measures wall time including input transfer over 36 rounds after 12 warmups
in each of three processes. Both runtimes check 107 additional vectors per
module, including empty input, repeated extrema and wrapping sums.

Run in an empty directory on Linux with absolute paths to a release
build of `c070431c` in `before` and this revision in `after`. The recorded
run used CPU 5 of a Ryzen 7 3800X, wtime 0.18.34 x64 and Node 24.12.0.
The native measurements require hardware counter access and GDB.

```sh
here=$after/benchmarks/evidence/measurements/2026-12-22-consume-all
bash "$here/run.sh" "$before" "$after" "$after/build/wtime-aot"
sha256sum -c "$here/modules.sha256"
python3 "$here/summary.py"
```
