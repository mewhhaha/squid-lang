# Proving a consumer always continues

The [nested benchmark](../../../../compiler-goose/tests/fixtures/consumer_nested.sq)
now takes **23.7% less time** on wtime 0.18.34 x64 for both ascending
and shuffled inputs. Median thread CPU time fell by 23.8% on both.
The specialized loop came within 0.3% of calling the same four callbacks
unconditionally.

![Native loop times](times.png)

## What changed

The [previous specialization](../2026-12-22-paired-steps/README.md)
already updated leaves in place. It still tested every leaf and computed
whether the source should continue. Now the compiler proves the initial
flag is true and every recognized result keeps it true. That removes
the guard and flag update. One permanently active leaf keeps every
ancestor active, even in a mixed tree. The other callbacks keep their
own cancellation rules. See the [proof and tests](../../../consumer-cancellation/README.md).

The benchmark proves all four leaves. Sum and count have a single
continuing result. Both arms of minimum and maximum continue. The
library, input and nested result stay unchanged. The module shrank
from 8,144 to 7,958 bytes.

## Results

Times are wall medians in milliseconds per 100,000 U32s. Percentages
use median within-round ratios. All four modules ran in the same process
each round. The [manual control](always.sq) explicitly ignores cancellation
for these four known consumers. The [scalar loop](loop.sq) uses plain
integers with a separate empty input check.

| Case | [Ascending](ascending.csv) | [Shuffled](shuffled.csv) | Instructions per item, ascending | Instructions per item, shuffled |
| --- | ---: | ---: | ---: | ---: |
| Nested before | 2.011 | 2.138 | 181 | 183 |
| Nested after | 1.531 | 1.506 | 133 | 135 |
| Manual, same callbacks | 1.532 | 1.556 | 133 | 135 |
| Direct scalar loop | 0.200 | 0.209 | 30 | 30 |

After beat before in 144 of 144 ascending and 138 of 144 shuffled
rounds. The direct loop is still about 7.6 times faster. It also
eliminates optional state and helper calls. This experiment does
not isolate their individual costs.

The same [modules](modules.sha256) took 20.3% less time on
[ascending](ascending-0.18.10.csv) and 20.2% less on
[shuffled](shuffled-0.18.10.csv) inputs on the PR's x64 runtime.
[Node 24.12](node.csv) measured a 53.3% reduction and a
[repeat](node-repeat.csv) measured 53.5%. Node includes transfer of
ascending inputs. Compare within each run because the host is shared.

## Reproduce

Run [run.sh](run.sh) in a fresh directory. Pass absolute paths to this
checkout, the release compiler from f4dc27b0, this release compiler and
optionally wtime-aot. The default is the checkout's wtime-aot. Compare
the resulting module hashes with [modules.sha256](modules.sha256).

The [native harness](../2026-12-22-pair-profile/measure.c) pins execution
to CPU 5 on a Ryzen 7 3800X. Each of three processes rotates and reverses
the order for 12 warmup and 48 measured rounds. Only the export is timed.
Input transfer and the fixed seed 142 shuffle run outside the timer.
Hardware counters cover the calling thread. The [Node runner](../2026-12-22-consumers/bench.mjs)
warms up for 12 rounds and measures 36 rounds of three invocations per
case per process. Every timed call checks the checksum. The native
modules also passed 107 empty, boundary, duplicate and seeded random
cases per runtime. [Editable chart](times.svg).
