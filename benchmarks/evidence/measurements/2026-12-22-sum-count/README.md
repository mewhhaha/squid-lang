# Where the sum and count stores come from

**Twelve of the thirteen native stack stores disappear when both callbacks
update their integer accumulators directly.** The experiment cut thread CPU
time by 52.5% for both ascending and shuffled input on wtime 0.18.34 x64.
It finished within 1% of the hand-written loop in both orders.

![Stores and CPU time](stores.png)

The experiment uses the [nested fixture](../../../../compiler-goose/tests/fixtures/consumer_nested.sq)
at `4edfcdd4`. Its baseline Wasm matches the [previous result](../2026-12-22-extrema/modules.sha256)
byte for byte. All compiler and library changes here are temporary controls.
[Editable chart](stores.svg).

## What the compiler emits

[Sum and count](../../../../std/consume.sq#L46) call
[continue_with](../../../../std/prelude.sq#L50) on the updated value.
[emitPairedStep](../../../../compiler-goose/src/direct/function_spark.goose#L6235)
already proves that the two leaves stay live. It calls
`applyEvaluatedChain` before it discards the returned flag, so the callback
and helper still produce a full two-word result. Inlining removes both
calls. It leaves the helper's explicit return branch and the result
locals that [inlineSmall](../../../../compiler-goose/src/direct/function_calls.goose#L4957)
and [deliver](../../../../compiler-goose/src/direct/function_control.goose#L4705)
use to join exits.

In the baseline Wasm, sum reads locals 89 and 97, adds them and writes
199. The helper writes true and the sum into 200 and 201, branches out,
then the values pass through 202–205. Only 205 is copied back to 89.
Count follows the same pattern with locals 206–212 and accumulator 90.
These are Wasm locals. The native backend decides which ones need memory.

The [x64 trace](trace.csv) has seven stack stores around sum and six
around count. Each includes two writes of the constant one. Bypassing
either callback's result construction removes six stores and one jump.
Bypassing both leaves a single read and write of the carried sum at
`[rbp-0x30]`. The traces count executed `mov` instructions using the native
frame pointer on the second ascending iteration. There are no calls in
any loop. The counters over 100,000 items agree with the instruction counts.

## Controlled comparisons

Median thread CPU milliseconds per call on 100,000 U32s follow. Each
pair of times gives ascending then shuffled input. Percentages use
median within-round ratios. Host load varied between runs.

| Change | 0.18.34 [ascending](ascending.csv) / [shuffled](shuffled.csv) | [Instructions / stores](trace.csv) | 0.18.10 [ascending](ascending-0.18.10.csv) / [shuffled](shuffled-0.18.10.csv) | [Instructions / stores](trace-0.18.10.csv) |
| --- | ---: | ---: | ---: | ---: |
| Baseline | 0.622 / 0.640 | 45 / 13 | 0.675 / 0.679 | 52 / 13 |
| Implicit return in helper | 0.365 / 0.376 | 35 / 7 | 0.492 / 0.495 | 42 / 9 |
| Construct Step directly in both leaves | 0.336 / 0.342 | 33 / 5 | 0.346 / 0.359 | 36 / 5 |
| Direct sum only | 0.366 / 0.375 | 36 / 7 | 0.408 / 0.416 | 41 / 7 |
| Direct count only | 0.396 / 0.407 | 36 / 7 | 0.445 / 0.444 | 41 / 7 |
| Both updates direct | 0.296 / 0.302 | 28 / 1 | 0.304 / 0.310 | 30 / 1 |
| [Hand-written loop](../2026-12-22-always-continue/loop.sq) | 0.296 / 0.301 | 30 / 1 | 0.349 / 0.356 | 36 / 3 |
| [Use array length](length.sq) with direct sum | 0.279 / 0.282 | 25 / 0 | 0.281 / 0.285 | 27 / 0 |

Removing only the explicit `return` in the helper saved 41.6% on ascending
input. Constructing the records in the two leaves saved 46.2%. Direct
updates saved a further 11.7% relative to those literal records. These
changes also alter branches, local lifetimes and register allocation.
The timings cannot isolate the cost of a single store.

Both direct updates beat baseline in every paired native CPU round on
both runtimes. Paired wall time fell by 52.4% and 52.5% on 0.18.34,
and 54.1% and 54.2% on 0.18.10. [Node 24.12](node.csv) and a
[repeat](node-repeat.csv) showed small median gains of 3.3% and 1.5%.
The middle half of paired Node results included slowdowns in both runs.

## Why one store survives

Across [all 24 balanced leaf orders](orders.csv), exactly one store
survived on 0.18.34. It followed whichever of sum and count appeared
first. The instruction before it adds the item in 12 orders and one
in the other 12. Min and max always stayed in registers.

This is consistent with [wtime's weighted register allocation](https://github.com/mewhhaha/wtime/blob/2d9c4bdbc5f46ac35841c64487cf5dcbef3fd982/src/aot/x64_vreg.goose#L4601).
In the original order, the item, index, min, max and count use EBX,
R8D, R10D, R9D and ESI. Sum is the sixth live value. The allocator
[favors higher local numbers on ties](https://github.com/mewhhaha/wtime/blob/2d9c4bdbc5f46ac35841c64487cf5dcbef3fd982/src/aot/x64_vreg.goose#L2863).
The experiment did not instrument its internal weights.

Using the array length eliminated the count recurrence and the last
store. It saved a further 5.9% and 6.1% over both direct updates.
This control changes the tree and removes an addition too. It is valid
here because the counter starts at zero and sees every array element.
Filtered streams, supplied seeds and independent stops require separate
proofs.

## From experiment to implementation

The [prototype](experiment.py) only recognized uncaptured named U32
additions of the item or one through a verified forwarding helper.
The [production rule](../../../consumer-cancellation/README.md#when-an-accumulator-can-update-in-place)
also handles capture-free lambdas, direct step records and same-type
integer sums across all widths. On this fixture it emits the exact
[Wasm measured as `both.wasm`](modules.sha256). It still increments the
counter on each visit. Deriving count from length requires a separate proof.

## Reproduce

Use the release compiler at `4edfcdd4` as the baseline. In three fresh
source snapshots of that revision, run `python3 "$here/experiment.py" sum`,
`count` or `both` respectively, then `python3 scripts/build_compiler.py --dev`.
Use the absolute paths of the resulting executables. Run the following in
an empty directory for each wtime-aot runtime.

```sh
here=$root/benchmarks/evidence/measurements/2026-12-22-sum-count
bash "$here/run.sh" "$root" "$base" "$sum" "$count" "$both" "$aot"
sha256sum -c "$here/modules.sha256"
python3 "$here/summarize.py" .
```

[run.sh](run.sh) uses the [native harness](../2026-12-22-pair-profile/measure.c)
on CPU 5 of a Ryzen 7 3800X. Three processes each rotate and reverse
the eight cases over 12 warmup and 48 measured rounds per input order.
Only the export is timed. Transfer and the seed 142 shuffle run outside
the timer. The [Node runner](../2026-12-22-consumers/bench.mjs) measures the
first six cases with transfer, 108 rounds per run. All timed checksums
passed. Each of the eight modules also passed [107 input checks](../2026-12-22-pair-profile/verify.py)
on each native runtime. Both runtimes used [identical Wasm](modules.sha256).
Run `python3 "$here/order.py" "$root" "$both" "$aot" >orders.csv` in
a separate scratch directory with 0.18.34 to repeat the order test.
