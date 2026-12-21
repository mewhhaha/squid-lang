# Local length proofs through nested records

A guard on `state.table.left.xs.length` can now prove reads, indexed
writes and slices of that array. The compiler compares every field and
follows changes to the record only when they preserve the relevant
length. A write to `state.table.left.serial` or to an element of
`state.table.left.xs` preserves it. A replacement of `state.table.left`
requires new evidence.

The local proof uses existing projection nodes and update selectors
beyond the two inline fields. It has no additional field count limit.
The summaries that communicate length requirements and results across
function calls still describe at most two fields. The compiler declines
a deeper summary to avoid attributing a bound to a shorter prefix.

## Correctness

The [verifier](verify.py) builds a binary tree of four-field paths.
It varies the guarded leaf, accessed leaf, replacement path, read or
write, and unconditional or conditional replacement. Only the guarded
leaf starts with three elements. A replacement always contains
single-element arrays. Index 2 therefore witnesses every unsafe case.

The cross product covers 8 × 8 × 15 × 2 × 2 = 3,840 programs. A guard
works only on the same leaf, with a replacement outside its four
prefixes. The expected safe count is 8 × 11 × 2 × 2 = 352.
Each accepted module runs in Node with five inputs, including the
exclusive end and the maximum U32. The runner checks invocation cleanup
and requires `index_proof_required` on each unproved program.

The [CLI suite](../../../../tests/cli/test_index_proofs.py) checks
paths through 24 fields, stale indices, slices, loops, exits and
replacements with and without a fresh guard. It also checks two
counterexamples from development. A computed member can depend on
another field and a custom `copy` method can return a shorter array.
Both must retain runtime traps when strict checking is disabled.

All 352 safe programs ran correctly. The compiler rejected the other
3,488 with the expected diagnostic. The full compiler suite passed, including
the existing UTF-8 guard case where a repeated byte view uses the same
unchanged receiver. All 578 Ink tests passed.

## Runtime

[The benchmark](bench.py) builds the same source with each release
compiler under `--runtime-index-checks`, which allows the compiler to
remove checks it can prove redundant. Every loop runs 1,024 iterations.
The read loop sums elements, the update loop writes and reads back
each element, and the slice loop takes a guarded prefix and sums its
length. The benchmark checks a closed-form checksum for every call.
All six old nested loops fail strict checking. Each new strict build
must match its runtime-check build byte for byte.

The new three- and twelve-field builds are byte-identical to the
two-field control in all three loops. Each loses one redundant
comparison and conditional trap inside the loop. The disassembly
shows `i32.ge_u` for element bounds and `i32.gt_u` for the slice
endpoint. Each module shrinks by nine bytes.

| Loop | Previous Wasm bytes | Current Wasm bytes |
| --- | ---: | ---: |
| Read | 4,974 | 4,965 |
| Update | 5,042 | 5,033 |
| Slice | 5,066 | 5,057 |

[Measurements](runtime.csv) use the existing wtime and Node runners.
Each variant runs 64 times per round for 30 rounds after warmup.
The three variants rotate through all six orders. Compilation, loading
and instantiation are outside the timer. Times are median microseconds
per invocation. Change is the median paired percentage from previous
to current. Negative values mean faster. The two-field control runs
the same loop in a shallower record.

| Engine | Loop | Fields | Previous | Current | Two fields | Change | Median interval |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| wtime x64 | read | 3 | 3.247 | 3.176 | 3.109 | -2.12% | -4.39% to -0.19% |
| wtime x64 | read | 12 | 3.327 | 3.189 | 3.191 | -4.09% | -6.20% to +0.45% |
| wtime x64 | update | 3 | 7.407 | 7.191 | 7.191 | -2.95% | -3.77% to -1.87% |
| wtime x64 | update | 12 | 7.119 | 6.811 | 6.963 | -3.36% | -6.47% to -0.96% |
| wtime x64 | slice | 3 | 7.706 | 7.594 | 7.612 | -2.98% | -5.22% to +0.42% |
| wtime x64 | slice | 12 | 8.546 | 8.314 | 8.382 | -2.93% | -3.82% to -1.57% |
| Node 24, default | read | 3 | 1.832 | 1.887 | 1.832 | +0.78% | -1.24% to +3.29% |
| Node 24, default | read | 12 | 1.894 | 1.816 | 1.822 | -1.30% | -6.43% to +1.25% |
| Node 24, default | update | 3 | 5.117 | 4.992 | 5.021 | -3.17% | -7.71% to +2.91% |
| Node 24, default | update | 12 | 5.285 | 5.114 | 5.182 | -6.84% | -12.11% to +0.77% |
| Node 24, default | slice | 3 | 5.232 | 5.287 | 5.223 | -0.46% | -2.54% to +5.59% |
| Node 24, default | slice | 12 | 5.264 | 5.314 | 5.137 | +0.69% | -3.48% to +3.44% |
| Node 24, no Liftoff | read | 3 | 1.722 | 1.684 | 1.731 | -1.04% | -2.83% to +0.06% |
| Node 24, no Liftoff | read | 12 | 1.697 | 1.692 | 1.746 | -0.08% | -1.94% to +1.35% |
| Node 24, no Liftoff | update | 3 | 4.467 | 7.647 | 7.705 | +73.86% | +64.68% to +81.52% |
| Node 24, no Liftoff | update | 12 | 4.367 | 7.664 | 7.560 | +78.12% | +68.58% to +83.34% |
| Node 24, no Liftoff | slice | 3 | 9.455 | 9.438 | 9.431 | -0.59% | -1.77% to +0.58% |
| Node 24, no Liftoff | slice | 12 | 9.474 | 9.449 | 9.441 | -0.45% | -2.55% to +0.51% |

On wtime, the update loop took 2.95% less time at three fields and
3.36% less at twelve. The default Node intervals include zero for
every workload. With Liftoff disabled, the update loop took 74–78%
more time. The effect of that setting is examined below.

![Time for 1,024 nested array updates](updates.png)

### Why the Node settings matter

The [inlining probe](inlining.py) repeats the three-field update on
the same binaries with four V8 configurations. Inlining lets V8
execute a helper directly inside the loop instead of making a call
on each iteration. In the [trace](inlining.txt), function 9 is
`runtime.check` and function 12 is `runtime.rewind_stack`. The storage
handle still needs validation when an array index is proven in range.

| V8 configuration | Previous µs | Current µs | Paired change |
| --- | ---: | ---: | ---: |
| Default tiering | 5.091 | 4.913 | -3.09% |
| No Liftoff | 4.306 | 7.591 | +75.03% |
| No Liftoff, inlining factor 6 | 4.613 | 4.412 | -3.22% |
| No Liftoff, inlining disabled | 8.267 | 8.120 | -2.06% |

With normal Node tiering, the optimizing compiler uses execution
feedback and inlines the first storage check in both modules. With
`--no-liftoff`, the optimizing compiler runs from the start. In this
configuration it inlined the storage check in the previous module
and the stack cleanup instead in the smaller module. The update loop
then incurred a helper call on every iteration. The same effect occurs
for the byte-identical two-field control.

With a larger inlining budget both modules inline the same calls.
Disabling inlining also removes the large gap. These [additional
measurements](inlining.csv) explain this particular loop. Squid does
not change engine settings.

## Fresh compilation

| Application | Previous ms | Current ms | Change | Median interval |
| --- | ---: | ---: | ---: | ---: |
| Ink 2D lighting | 357.48 | 360.36 | +1.19% | -3.44% to +4.35% |
| Pen Citadel | 434.34 | 423.70 | -0.48% | -3.25% to +4.63% |

[Fresh measurements](fresh.csv) cover startup and the first build
of each compiler session with four frontend and four semantic workers.
Each application runs four batches of 16 alternating pairs, discarding
one warmup pair per batch. Round numbers run consecutively across
batches. The change column uses within-pair differences in percent.
Intervals use sorted changes 10 and 21 of 30 for runtime and 24 and 41
of 64 for compilation. These give approximately 96% coverage for the
median assuming independent pairs. Other builds shared the machine.

The compiler emitted identical Wasm in all 128 fresh pairs.
Both compilation intervals include zero. The [survey](../2026-12-21-survey/survey.py)
also matched the previous compiler on 222 Ink modules, seven
[Pen sessions](../2026-12-21-survey/pen_sessions.py) and the four
expected Ink diagnostic codes.

## Reproduction

Use release compilers from Squid `7d844ce5` and this change, alongside
Ink `d7067321` and Pen `0ecca492`. Both compilers used goosew v2026.6-11
and Clang 23.1.7 at -O2 on Linux x64, Ryzen 7 3800X. Node 24.12.0 ran both with
normal tiering and with `--no-liftoff`.

```sh
b=benchmarks/evidence/measurements/2026-12-21-nested-bounds
python3 "$b/verify.py" "$new"
taskset -c 6 python3 "$b/bench.py" "$old" "$new"
taskset -c 6 python3 "$b/inlining.py" "$old" "$new"
for batch in 1 2 3 4
do
  taskset -c 1-4 python3 "$b/../2026-12-21-disjoint/bench.py" "$old" "$new" --fresh
done
```

| Binary | SHA-256 |
| --- | --- |
| Previous | `1a21c0415c9ffe3e534a961fc4433c697d3fd68edea5f56fee9282eb69245e2e` |
| Current | `af9eea34a45247aab77ede13fe55e21a279c108db5ac1b4945cfb69f93fa5067` |
| wtime-aot | `b331beffd0241b2e2a083c932b4e6b13e1301065c8c32457bbfdb65d33085492` |
