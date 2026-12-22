# Typed aborts and stateful handlers

[PR 142](https://github.com/mewhhaha/squid-lang/pull/142) measured stream
consumers. This benchmark measures calls in the presence of typed aborts,
including the cost of crossing a handler, recovering and running cleanup.

[Passing state through specialized functions](state-calls.md) compares
ordinary compiler lowering with the installation prototype, including
conditional operations, early returns and wide state.
[Skipping handler installation](elision.md) measures a closed scalar
consumer against two explicit `Result` controls and explains a V8 slowdown
in an unrelated export.
[Handler installation and export cleanup](install.md) compares six
prototypes on single purchases and batches of 64, including a prior trap
and recovery check.
[Keeping state in a Wasm local](locals.md) compares handler and explicit
`Result` loops from zero iterations through recovery on the 225th spend.
[Loop-only inlining](loops.md) measures success and abort inside the loop,
including the cost of checking for abort after each operation.
[Inlining small handler operations](inlining.md) compares two compiler
prototypes against direct calls and explicit `Result` with three V8 settings.
See [passing handler cells directly](cells.md) for the comparison with
explicit `Result` at two and 33 operations per installation, including
the default V8 tiering regressions on short calls.
[Combining stack allocations](storage.md) measures installation cost.
[Handler dispatch measurements](dispatch.md) isolate specialization.
The measurements below isolate the earlier change to pending-bit checks.

## What the compiler can prove

One explicit abort causes the module to allocate a pending bit. Previously
even an unrelated arithmetic call in that module tested the bit. The emitter
now counts potential aborts while lowering each expression. The count is
compiler state and adds no instructions to the guest. Inlined bodies and all
arms of a specialized callback dispatch contribute to the same count.

* For a direct call, check the finalized effect row of each applied argument.
  A closed empty row is safe. For a closed row of concrete operations,
  check the nearest installed implementation of each operation. In particular,
  `shop` declares only `Wallet`, but its `spend` implementation can abort.
* For a specialized closure, consult the source lambda's effect row or a
  built-in state accessor. The Wasm signature has lost this information.
  Indirect calls, open rows, unknown targets and ambiguous instantiations
  retain checks.
* A capture consumes signals from its protected body. A rethrow in `catch`
  contributes to the outer scope. Cleanup still runs once. It saves, clears
  and restores the pending bit only when the body can propagate an abort.
  The payload stays with the receiver. The existing branches still go through
  state writeback and restoration of the previous effect context.

The patch keeps the module global and the existing call ABI. A change to
the module-wide reachability analysis would need a separate proof covering
indirect calls and separately emitted functions.

## Workloads

| Entry | Work performed |
| --- | --- |
| [ordinary](ordinary.sq) and [mixed](mixed.sq) | Identical arithmetic, two named calls and a two-target callback. Only mixed exports a second function that can abort. |
| [stateful](stateful.sq) | A local handler subtracts two amounts. The other export calls the same shop under an aborting implementation. |
| [checked](checked.sq) and [result](result.sq) | Start with 10, spend 3, then spend the input. Return 42 plus the remaining balance on success, or ten times the rejected amount plus the unchanged balance on failure. |
| [repeated](repeated.sq) and [repeated_result](repeated_result.sq) | Start with 39 and spend 1 in each of 32 iterations before the final spend. Both versions have the same balance and outcomes as checked. |
| [in_loop](in_loop.sq) and [in_loop_result](in_loop_result.sq) | Start with 224 and spend the input up to 32 times. Inputs 1–7 succeed. Inputs 8–14 fail inside the loop and preserve the balance at rejection. |
| [nested](nested.sq) and [nested_result](nested_result.sq) | Inner recovery transforms the error and rethrows. Outer recovery adds 1000. |
| [cleanup](../../compiler-goose/tests/fixtures/handler_lifecycle.sq) and [cleanup_result](cleanup_result.sq) | The last two digits record the balance after either outcome. The handler emits an audit effect in `finally`. The control reads the balance carried in its result. |

The controls use [explicit Result values](explicit.sq) and pass state as data.
They match observable results, including the state at failure. Differences
also include representation, dispatch and state management. Only the
before/after comparison of the same source isolates this compiler change.

## Reproduce

Save a copy of the baseline release compiler, then build the candidate with
the same toolchain. From the repository root with Node 24 and WABT on PATH,
run the following on Linux. Choose an available core for `taskset`.

```sh
python3 scripts/build_compiler.py --release
taskset -c 3 python3 benchmarks/typed-abort/run.py \
  --baseline /path/to/baseline/squidc-goose --rounds 30 \
  --repetitions 100000 --json /tmp/typed-abort.json
```

The runner alternates which compiler goes first. Each sample starts a fresh
`build-project` process and writes Wasm to a temporary directory. The first
two builds per version warm the filesystem. The JSON includes process wall
time, compiler and emission time, binary hashes and per-round runtime samples.

Static counts cover the entire module, including the runtime and all exports.
Guards count adjacent `global.get` and `br_if` instructions, a pattern specific
to the pending bit in these workloads. Steps count WABT interpreter trace
lines for a single call with input 2 or 9. They include the export wrapper
and interpreter bookkeeping and do not measure native CPU instructions.

Node runs V8 with `--no-liftoff`. Each instance first checks 1,024 varying
inputs against an independent oracle. The mixed and stateful modules also
alternate exports after recovery. Timed calls cycle through 1–7 for success
and 8–14 for failure, with a checksum per sample. Four warm-up rounds precede
measurement. Each round reverses case order and swaps baseline and candidate.
Runtime is main-thread CPU time per call, including the JS loop and Wasm
boundary. Compilation and instantiation are outside that timer.

## Pending-bit check measurements on December 22, 2026

Both the baseline at `f3cf9df0` and the patched compiler used Goose v2026.6-11
and Clang 23 with `-O2`. The benchmark ran on logical CPU 3 of a shared Linux
Ryzen 7 3800X host with Node 24.12.0 and WABT 1.0.42. Each of 30 rounds timed
700,000 calls per path per version. A second run swapped the two compiler
arguments to reverse module instantiation order and which version ran first.
The tables combine the 60 pairs with the baseline always on the left.

Arrows show baseline → candidate. Single counts stayed unchanged.
Times are medians. Percentage changes are medians of the 60 paired
ratios, so they can differ from the ratio of the two medians. Brackets
show the 25th and 75th percentiles of those changes. Negative is faster.

| Module | Wasm bytes | Wasm instructions | Guards | Build ms | Paired build change [middle 50%] |
| --- | ---: | ---: | ---: | ---: | ---: |
| ordinary | 5004 | 2027 | 0 | 13.74 → 13.78 | -0.5% [-3.6, +1.5] |
| mixed | 6207 → 6171 | 2543 → 2525 | 16 → 9 | 17.68 → 17.57 | -0.3% [-2.4, +2.1] |
| stateful | 6269 → 6237 | 2595 → 2579 | 15 → 9 | 18.03 → 17.99 | -1.4% [-4.2, +1.3] |
| checked | 5824 → 5808 | 2407 → 2399 | 11 → 9 | 16.50 → 16.68 | 0.0% [-2.0, +3.1] |
| result | 5151 | 2148 | 0 | 14.51 → 14.28 | -1.2% [-2.8, +0.7] |
| nested | 6699 → 6687 | 2798 → 2792 | 20 → 18 | 18.75 → 18.70 | -0.8% [-2.4, +2.5] |
| nested_result | 5277 | 2206 | 0 | 15.72 → 15.60 | -0.4% [-2.1, +1.8] |
| cleanup | 6078 → 6054 | 2532 → 2520 | 13 → 11 | 17.10 → 17.04 | -0.4% [-2.8, +3.4] |
| cleanup_result | 5207 | 2180 | 0 | 14.94 → 14.87 | 0.0% [-1.8, +1.6] |

| Path | Interpreter steps | CPU ns/call | Paired runtime change [middle 50%] |
| --- | ---: | ---: | ---: |
| ordinary | 192 | 31.32 → 31.29 | 0.0% [-4.0, +0.9] |
| mixed | 202 → 192 | 32.56 → 31.31 | -3.9% [-5.6, +0.1] |
| stateful | 566 → 558 | 67.82 → 66.84 | -1.7% [-2.9, 0.0] |
| checked success | 972 → 964 | 125.92 → 126.45 | +0.1% [-1.1, +2.9] |
| checked failure | 1021 → 1017 | 138.60 → 140.78 | -0.2% [-4.5, +2.1] |
| result success | 247 | 36.91 → 35.54 | 0.0% [-5.4, +3.6] |
| result failure | 245 | 36.97 → 36.96 | 0.0% [-3.7, +4.2] |
| nested success | 1441 → 1437 | 162.42 → 166.34 | -0.1% [-2.6, +1.2] |
| nested failure | 1554 → 1552 | 188.71 → 188.56 | +0.2% [-5.3, +2.2] |
| nested_result success | 278 | 34.57 → 36.93 | 0.0% [-3.4, +3.7] |
| nested_result failure | 283 | 36.96 → 36.92 | 0.0% [-3.7, +3.7] |
| cleanup success | 1195 → 1183 | 150.05 → 150.51 | 0.0% [-4.2, +2.9] |
| cleanup failure | 1244 → 1236 | 163.06 → 165.78 | +1.2% [-2.0, +2.8] |
| cleanup_result success | 261 | 39.66 → 39.75 | 0.0% [-3.2, +3.6] |
| cleanup_result failure | 264 | 41.23 → 41.26 | +0.1% [-1.6, +3.3] |

### Reading the results

Across the five modules with aborts, guards fell from 75 to 56, total Wasm
from 31,077 to 30,957 bytes and static instructions from 12,875 to 12,815.
The ordinary and three Result controls were byte-identical across compilers.
Every build-time interquartile range included zero.

* The mixed arithmetic path returned to the ordinary control's 192 steps.
  The candidate ran faster in 42 of 60 pairs. Paired medians were 3.5% and
  4.0% faster in the two runs. The stateful path won 44 pairs, with medians
  0.9% and 2.0% faster.
* The checked and nested paths saved just two to eight steps. Their paired
  runtime changes were within 0.2% of zero across the combined sample.
  The explicit Result controls were substantially cheaper. For instance,
  checked failure took 1,017 steps versus 245 for the control. Removing
  redundant guards explains little of that gap.
* Cleanup after an abort saved eight steps but ran slower in 39 of 60
  pairs. Paired medians were 1.4% and 0.8% slower. Treat this as a possible
  regression. The middle half of changes spans both signs on this shared
  host. Cleanup on success changed direction between runs, from 2.3% slower
  to 2.6% faster.

The release compiler passed the full compiler gate and Ink's 578 tests.
Gdev emitted identical Wasm with both compilers on open, lighting edit
and revert. This comparison checks compilation only.
