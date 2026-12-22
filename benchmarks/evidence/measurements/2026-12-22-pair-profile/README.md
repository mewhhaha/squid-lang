# Where nested pairs spend the extra time

At [5666ccf4](https://github.com/mewhhaha/squid-lang/commit/5666ccf400918270c31ef584cacf63ba0a5e5f98)
nested pairs took **28.1% more wall time** than `consume.four` on wtime
0.18.34 x64. Each item executed 92 extra instructions. Of those, 75
moved values into or out of native stack slots. A benchmark-only step
that updated all four leaves together kept the nested state and result
and took **6.4% less time than `four`**.

![Instructions and cycles per item](profile.png)

## What the loop does

[Each call to both](../../../../std/consume.sq#L102) wraps both children
in a `Step`, which pairs the child's state with a flag saying whether
it wants more items. With two pairs under a third, the loop tracks
four leaf flags and two pair flags. It tests the pair flags, updates
each active pair, constructs intermediate results and carries both pair
flags into the next iteration. [four](../../../../std/consume.sq#L121)
only carries the four leaf flags. Both versions inline the consumer
callbacks and call the same two min/max helpers in a steady iteration.

The [native traces](trace.csv) count the actual second iteration, including
the helpers. The [hardware counters](0.18.34.csv) independently measured
445.01 and 353.01 instructions per item over the full calls. The extra
92 consist of 32 stack loads, 43 stack stores, four conditional branches,
six jumps, four tests and three other moves. Median branch misses were
28 and 24 **per 100,000 items** despite a million extra branches.
Misprediction explains little here. The stack moves are 82% of the
instruction difference. This does not assign 82% of the elapsed time
to memory traffic. They access the native stack frame.

## Controlled variants

[controls.py](controls.py) builds temporary library variants and leaves
the checkout unchanged. Times are medians in milliseconds per call.
Instructions and cycles are per item on 0.18.34. The last column uses
the [original PR runner](0.18.10.csv) on the same Wasm.

| Case | Change | Instructions | Cycles | Current ms | PR runner ms |
| --- | --- | ---: | ---: | ---: | ---: |
| candidate | Production nested pairs | 445 | 259.1 | 7.655 | 8.525 |
| unchecked | Skip the two outer checks, still return pair flags | 413 | 240.0 | 7.098 | 8.105 |
| compact | Also stop carrying the two flags between iterations | 385 | 220.2 | 6.511 | 7.498 |
| packed | Update all leaves in one step with nested state and result | 329 | 190.0 | 5.621 | 6.453 |
| direct | Same single step with flat state and nested result | 329 | 190.0 | 5.619 | 6.467 |
| flat | Production four | 353 | 202.8 | 5.994 | 6.872 |
| grouped | Only change four to return a nested result | 353 | 202.7 | 5.994 | 6.872 |
| tree | Build the nested seed inside the single-step factory | 1,018 | 429.9 | 12.697 | 14.842 |

- Skipping outer checks saved 7.5% wall time. Dropping the flags then
  saved a further 8.3%. The two inner pairs still check each leaf.
  Calling an arbitrary stopped consumer again would be incorrect.
- Combining the two inner updates saved another 13.8% over compact.
  This changes both intermediate values and control flow. These are
  successive comparisons. Their effects can interact.
- Grouped and flat produced byte-identical Wasm. Packed and direct had
  identical traced instructions after removing addresses. Direct builds
  one `Step` with the OR of the four flags. Production four branches
  between two constructors. Direct saved 24 instructions over flat.
  That same saving explains the advantage of packed over flat here.
- The tree experiment shows a constraint on any proposed optimization.
  [returnedTupleRoot](../../../../compiler-goose/src/direct/function_calls.goose#L3393)
  accepts a local or simple one-argument call in each seed field.
  A nested tuple literal fails that check. Tree emitted nine indirect
  call sites. Passing prepared seed halves as locals in packed kept
  the callbacks known. Both compute the same checksum.

**Next experiment.** Preserve the public nested result and the four
independent stop checks. Teach the compiler to forward intermediate
aggregate fields and remove redundant parent state only where it can
prove that exhausted children cannot be called again. Use the packed
loop as a target. The experiment is specific to sum, count, min and max
over ascending U32s. It establishes no general speedup or ownership and
cancellation proof for arbitrary trees.

## Measurement and reproduction

The two production modules match the [previous benchmark](../2026-12-22-consumers/README.md)
byte for byte. Here the C driver measures only the exported `stats` call,
including export dispatch and the small timer and counter overhead.
Reset, input transfer, allocation and finish are outside the timing.
The previous benchmark included transfer. Absolute times vary with
load on this shared Ryzen 7 3800X.

Each runtime ran three fresh processes on logical CPU 5, each with
12 warmup and 48 measured rounds. Case order rotates and reverses.
Each call checks the wrapping checksum on 100,000 ascending U32s.
All modules also passed 107 short, empty, overflow, repeated and seeded
random cases on each runner. The driver reads grouped user-space hardware
counters for the calling thread and rejects multiplexed samples.
GDB separately single-steps from loop header to loop header with four
items, counting explicit MOVs to and from frame slots based on RBP.

Percentages use median within-round ratios. On 0.18.34 the middle half
of the 144 nested penalties ranged from 27.5% to 29.1%. Packed beat
flat in all 144 rounds. On 0.18.10 nested took 26.8% longer and packed
took 5.9% less time than flat. A second full run reproduced all trace
counts and measured nested penalties of 29.6% and 27.8%, with packed
5.8% and 6.0% below flat respectively. The CSVs contain the first run.

Run from a fresh directory on Linux x64 with a release compiler,
Python 3, GCC, binutils, GDB with Python, taskset and access to
per-thread user hardware counters. Set ROOT to the absolute checkout
path. Use the two [runner hashes](../2026-12-22-consumers/README.md#reproduction).
The script checks [all module hashes](modules.sha256) before timing.

```sh
profile="$ROOT/benchmarks/evidence/measurements/2026-12-22-pair-profile"
bash "$profile/run.sh" "$ROOT" "$ROOT/build/wtime-aot" "$ROOT/build/target20/wtime-aot"
```

To review the saved measurements without running the guests, run
`python3 summarize.py` in this directory. The [editable chart](profile.svg)
uses the saved trace counts and median cycles.
