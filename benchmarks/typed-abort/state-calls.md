# Passing handler state through specialized functions

The compiler can pass one scalar state through a named consumer without
installing the handler. On default V8 the two-spend case used **45% less
CPU time on success and 54% less on abort**. A scoped handler without
recovery also benefited, saving 40%. The [prototype](elision.md) missed
that case. Two costs remain. The generalized implementation took more time
in batches than the prototype, and V8 still slowed down an unrelated export.

## What changes in Wasm

The [executed regression](../../compiler-goose/tests/fixtures/handler_state_call.sq)
uses the same function with two handlers. Its loop carries a sum, computes
an argument from the index, uses a result from the operation and returns
early. The operation reads the old counter and increments before a check.
A rejected second advance must publish that increment to recovery.

| Specialization of count | Physical inputs | Physical results |
|---|---|---|
| Bounded | step, U32 state | sum, U32 state, U32 abort payload |
| Wide | step, U64 state | sum, U64 state |

The private signature is attached to the named function's call
specialization. The key identifies the arm and scalar types. Each
invocation supplies its own state. The compiler emits the original
branches, loops and returns through its usual function emitter. The
existing lambda inliner binds the mutable capture to a promoted local.
Reading it takes a snapshot so an update cannot change an earlier read.

The abort transfer still sets the normal pending bit. Both exits go
through the function epilogue. The caller publishes the returned state
before testing the bit, then supplies the payload to the existing receiver.
The regular capture and cleanup code handles recovery and finalization.
No exported signature changes.

## Limits

The proof requires a known unary, monomorphic consumer with a scalar
argument, scalar or Unit result and at most eight direct uses of one
concrete operation. A bounded walk admits scalar expressions, conditionals,
assignments and range loops. An arm must be small, capture only one
unshared wide scalar and have no calls other than a verified abort
forwarder. Typed recovery additionally requires the generated receiver
and a simple success expression. First-class operations, unknown helpers,
owned captures, extra state, nested handlers, fork and batch effects keep
the general path.

The coordinator enforces the specialization budget. When a worker
requests a private signature after the budget runs out, the caller must
be re-emitted with normal dispatch. Local consumers with more than eight
references skip this optimization up front. A separate stress test with
68 installations **importing** one consumer hit 60 budget retries, plus
one other fallback. The output was byte-identical with one and four
workers and passed execution. The per-module reference count cannot
predict that imported fan-out.

## Measurements

Default Node, Linux thread CPU nanoseconds per purchase. Each row uses
36 samples per build. All six process orders compare the same baseline,
the prototype and the generalized implementation. Percentages are medians
of paired changes. The times are separate medians, so dividing them need
not give the same percentages on a busy machine.

| Workload | Baseline | Prototype | Generalized | vs baseline | vs prototype |
|---|---:|---:|---:|---:|---:|
| Scoped state, no abort | 78.82 | 78.49 | 45.08 | −39.7% | −40.1% |
| Two spends, success | 93.38 | 50.11 | 50.47 | −44.9% | +1.6% |
| Two spends, abort | 112.95 | 50.24 | 51.42 | −54.7% | +0.6% |
| 32 spends, success | 102.30 | 70.53 | 66.79 | −34.8% | +1.0% |
| 32 spends, abort | 114.62 | 62.34 | 63.38 | −47.6% | +0.7% |
| 33 spends, success | 108.83 | 71.96 | 75.06 | −33.7% | −0.7% |
| 33 spends, abort | 131.39 | 73.67 | 72.57 | −41.4% | +3.5% |
| 64 fresh purchases, success | 46.49 | 6.12 | 7.28 | −84.5% | +13.9% |
| 64 fresh purchases, abort | 59.38 | 5.69 | 6.26 | −89.5% | +6.1% |

The explicit [Result helper](result.sq) took 52.79 and 53.46 ns for the
two-spend success and rejection. [Manual Result](manual.sq) took 52.85
and 48.78 ns. The respective batch controls took 8.44 and 9.29 ns, and
8.21 and 8.98 ns. With Liftoff and Wasm inlining disabled, a separate
batch run favored manual Result at 6.89 and 6.94 ns versus 10.40 and
9.79 ns for the generalized handler.

A second comparison without the prototype measured −45.1% and −53.8%
for two spends. With Liftoff disabled it measured −43.5% and −48.5%.
Disabling Wasm inlining as well gave −47.1% and −56.2%. [Mixed](mixed.sq)
slowed 4.6% in the default two-build comparison and 7.2% with three builds.
V8 again declined the second stack rewind in the unrelated export at a
budget of 114 instead of 120. Standalone arithmetic emitted identical Wasm
and varied by 0.0% and +3.5% in those runs.
The [arithmetic investigation](arithmetic.md) reproduces the slowdown,
isolates the inlining decision and compares two proposed fixes.

| Module | Wasm bytes | Static instructions | Warm steps at 2 | Warm steps at 9 |
|---|---:|---:|---:|---:|
| Scoped state | 5,917 → 5,232 | 2,443 → 2,161 | 413 → 154 | 413 → 154 |
| Two spends | 5,510 → 5,032 | 2,273 → 2,084 | 510 → 204 | 553 → 207 |
| 32 spends | 5,537 → 4,985 | 2,301 → 2,069 | 1,095 → 822 | 998 → 675 |
| 33 spends | 5,568 → 5,030 | 2,316 → 2,095 | 1,191 → 897 | 1,234 → 900 |

The warm two-spend rejection eliminated one stack request, 17 i32 loads
and 19 i32 stores. The nested, cleanup and Result modules kept identical
bytes. The scoped-state module includes an additional checked export.

Across 40 alternating pairs per module, development compiler CPU time
changed by −1.22% at the median of 13 workloads and wall time by −4.84%.
Two spends took 107.33 → 102.06 ms CPU and 130.81 → 124.06 ms wall time.
These figures do not estimate release compilation latency.

Measurements used Linux x86-64 on a Ryzen 7 3800X, Node 24.12.0 and
WABT 1.0.42. The comparison used development compilers based on
`b4e02334`. The prototype's original baselines matched the compared
Wasm for the three-build cases. The final parallel budget fix preserved
all measured guest bytes. Three warmups preceded six checked rounds per
process, rotating order. Prices 1–7 succeed and 8–14 abort. The three-way
run used about 420,000 purchases per sample, the two-way run 210,000
and the separate batch run 1.5 million. WABT steps measure the second
call on the same instance. Use the [portable runner](install.mjs) to
repeat the single and batched comparisons with compiler paths.

## Verification

A release build from `a421ecc5` with these changes reproduced the measured
Wasm for all 21 cases. Across 27 variations, 270,000 calls including
9,839 traps matched the baseline. This includes state snapshots, multiple
writes, computed payloads, early returns, empty loops, first-class operations
and cleanup after success or recovery. The [project tests](../../tests/cli/test_projects.py)
also exercise retained edits and byte equality with one and four workers.

The Gdev integration run produced the same 6,649,154-byte module with
the baseline and candidate. Pen completed all six frame checks and the
inspected frame matched the reference PNG. This is a compatibility check.
The application did not exercise a measurable change in generated code.
