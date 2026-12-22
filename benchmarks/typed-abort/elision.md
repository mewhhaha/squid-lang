# Skipping handler installation

**Keep this as an experiment.** On default V8, removing installation
cut CPU time by 44% on a successful two-spend purchase and 55% on a
recovered abort. It also slowed unrelated arithmetic in the same module
by 6–7%. The prototype recognizes a narrow form of scalar handler and
duplicates part of the ordinary loop and abort lowering.

## What was eliminated

A handler can stay local and still be visible to a callback during the
call. Skipping installation also requires proving that every use of its
operation and abort receiver goes through code we control.

For [this handler](budget.sq), the compiler sees a known thunk calling
[one consumer](wallet.sq). It verifies the receiver, the forwarder to
the same abort operation, the captured scalar state, the arm's guard and
update, and every operation in the consumer. It accepts a single U32
argument, up to eight straight-line sites or simple ranges, and a scalar
return. The operation must return Unit. The guard can reject before the
update. Both the consumer result and the abort payload must fit in U32.

A private Wasm function takes the argument and balance and returns three
words for the result or payload, current balance and failure flag. This
keeps the original out-of-line call. The caller publishes the balance
before transferring control to the existing recovery and cleanup paths.
For example, after spending 3 from 10, rejecting 9 returns payload 9 and
balance 7. Recovery computes 97. No handler frame, cell, environment or
indirect operation call is needed.

This measures the **combined** effect of removing installation, using
scalar state, specializing operations and directly returning failure.
It cannot assign the whole gain to allocation. First-class operations,
unexamined calls, extra updates, shared cells, nested installations and
unsupported shapes keep the regular path. The prototype also declines
fork, batch-effect and replay modes. The 64-purchase case is a sequential
loop, independent of Squid's batch-effect support.

## Measurements

Median Linux thread CPU nanoseconds per purchase on default Node.
Changes are medians of paired ratios. The Result helper calls
[spend](explicit.sq) and the [manual control](manual_shop.sq) writes those
checks directly. The control columns use the candidate compiler.

| Workload | Baseline | Prototype | Change | Result helper | Manual Result |
|---|---:|---:|---:|---:|---:|
| Two spends, success | 75.28 | 44.13 | −43.6% | 45.17 | 45.01 |
| Two spends, abort | 89.70 | 41.73 | −54.5% | 46.42 | 47.36 |
| 32 spends, success | 88.74 | 59.57 | −33.3% | 77.31 | — |
| 32 spends, abort in loop | 92.86 | 56.11 | −46.2% | 65.01 | — |
| 33 spends, success | 86.37 | 60.01 | −33.3% | 80.88 | — |
| 33 spends, abort after loop | 99.66 | 63.04 | −42.2% | 87.98 | — |
| 64 purchases, success | 53.04 | 7.02 | −86.8% | 9.30 | 9.41 |
| 64 purchases, abort | 67.74 | 6.47 | −90.4% | 10.77 | 10.85 |

The last two rows are a separate matched run of [handlers](isolated.sq),
[Result helpers](batched.sq) and [manual Result](manual_batch.sq).
Each export makes 64 independent purchases. Dividing by 64 spreads the
export cost over the batch. In a separate run with Liftoff and V8 Wasm
inlining disabled, the prototype still saved 80% and 84% against baseline,
but took 15.05 and 15.12 ns versus **9.29 and 10.65 ns** for manual Result.
The prototype also trailed handwritten Result on the variable-length loop
rejecting at 225 on default V8, 159.38 versus 133.16 ns.

WABT counts below include the runtime. Steps count the second invocation
on one instance for costs 2 and 9.

| Program | Wasm bytes | Static instructions | Success steps | Abort steps |
|---|---:|---:|---:|---:|
| Two spends | 5,510 → 4,983 | 2,273 → 2,055 | 510 → 195 | 553 → 201 |
| Result helper | 5,151 | 2,148 | 247 | 245 |
| Manual Result | 4,925 | 2,036 | 172 | 173 |
| 32 spends | 5,537 → 4,948 | 2,301 → 2,047 | 1,095 → 783 | 998 → 646 |
| 33 spends | 5,568 → 4,973 | 2,316 → 2,062 | 1,191 → 793 | 1,234 → 799 |
| Nested recovery | 6,003 | 2,491 | 676 | 742 |
| Cleanup | 5,657 | 2,346 | 611 | 654 |

A warm two-spend abort went from one stack allocation, 17 i32 loads
and 19 i32 stores to zero of each. The two export stack rewinds remain.
Nested recovery, cleanup, ordinary calls and explicit Result emitted
identical Wasm. Across the original 13 modules, the median paired change
in compile wall time was −1.18%. Two spends took 103.81 → 97.06 ms
(−6.66% paired) over 40 alternating pairs with matching Wasm hashes.
These are development compiler timings on a busy machine.

## Why an unrelated export regressed

[Mixed](mixed.sq) exports an arithmetic function and an unused handler
probe. The arithmetic path still takes 192 WABT steps, with identical
function bodies in disassembly. It slowed 6.4% and then 7.4% in a longer
run. A third run using two instances per variant reproduced 7.3%.
The standalone [arithmetic control](ordinary.sq) changed by +0.2%,
−0.6% and less than 0.1% respectively. The separate stateful control
varied from +4.8% to −2.7%.

Node's `--trace-wasm-inlining` showed that the budget for the export
wrapper fell from 120 to 114. Inlining the second stack rewind required
118. The optimized wrapper shrank from 252 to 192 machine-code bytes
in all ten separate compilations per variant. With
`--wasm-inlining-factor=4` both wrappers inlined both rewinds and the
mixed difference fell to −0.7%. The two-spend gains remained at 44% and
53%. This flag was a diagnostic. The stateful control slowed 7.4% in
that run.

## Scope and reproducibility

Both development compilers started from [e1d8d592](https://github.com/mewhhaha/squid-lang/commit/e1d8d592ed84c81521e95d519c66d37806305133).
The patch is experimental and the production compiler remains unchanged.
The split of the manual control into a shared shop and two entry modules
preserved the single-purchase Wasm byte for byte with both compilers.

The prototype passed 179 fixture records, 37 code generation tests and
three handler project tests including edits and reversions. Sixteen
differential programs matched for 160,000 calls including 26 traps.
An additional test trapped in cleanup on both success and recovery and
then made a clean call on the same instance. Seven unsupported variants
retained byte-identical Wasm. The full release gate and application
integrations were outside this experiment.

Node 24.12.0, WABT 1.0.42, Linux x86-64, Ryzen 7 3800X. Six processes
each ran three warmups and six measured rounds, alternating compiler
order and checking every sum. Prices 1–7 succeed and 8–14 abort.
The main comparison used about 210,000 purchases per sample, fewer for
long variable loops. The separate batch run used 1.5 million. Compare
within a row because host load varied.

The [portable runner](install.mjs) checks the single and batched cases
with Node's thread timer. Pass the original and patched compiler paths.

```sh
node benchmarks/typed-abort/install.mjs "$BASE" "$CANDIDATE" > install.json
node --no-liftoff --no-wasm-inlining benchmarks/typed-abort/install.mjs "$BASE" "$CANDIDATE" > no-inline.json
```

A production implementation should pass scalar state through ordinary
specialized functions and reuse the compiler's existing control flow.
Whether that covers enough real handlers to justify the extra compiler
complexity remains unmeasured.
