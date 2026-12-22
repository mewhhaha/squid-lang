# Which consumer stop flags can be removed?

A private tree built from [consume.both](../../std/consume.sq#L102) can
drop the intermediate `Step` records while keeping independent cancellation.
Keep one flag and one owned state per leaf, plus the outer `Step` returned
to the source. Keep every unknown consumer, including a wrapper around a
pair, as a leaf. The result retains the original tree shape.

The [direct backend](../../compiler-goose/src/direct/function_spark.goose)
now specializes a bounded subset of these trees. On the [profiled
workload](../evidence/measurements/2026-12-22-paired-steps/README.md)
this cut native x64 time by 66.1% with the same library and nested result.

## Compiler boundaries

The compiler follows known callbacks and checks the actual pair body,
including both guards, unchanged stopped states, update order and the
returned OR. It requires a canonical reduction loop with one private
carry, scalar items and a flat state of at most 16 words with no memory
ownership. A transparent yield may forward the item. Unknown targets,
unproven internal gates and unsupported layouts keep ordinary lowering.

Each recognized internal flag must start true. Later it can be false
only if every descendant is stopped. The loop can therefore update the
live leaves directly in their own locals. It still writes each internal
OR that can change so callers can inspect the complete final state. A wrapper with its
own behavior retains its guard. The original seed and finalizers keep
their ownership and result types. No descriptor escapes with a changed
layout.

The [executed fixture](../../compiler-goose/tests/fixtures/consumer_cancellation.sq)
checks unequal stops, visible intermediate flags, a caller-controlled
parent flag, a trapping map, owned storage and a pair using AND in place
of OR. The [code generation
test](../../tests/cli/test_codegen.py) checks for specialization and
executes the results.

## When a leaf always continues

A step that always returns `more = true` still needs its guard if a caller
can supply a stopped initial state. The compiler checks both the seed
and the callback. It accepts a literal true field or a verified forwarding
constructor on every recognized return path, including every arm of a
case. Unknown paths and early exits keep their guards. This proof uses
the callback bodies, so it also works for user-defined consumers.

One such leaf keeps its ancestors live through the last item. Their
flags stay true and the source can skip its cancellation check. Other
leaves still check their own flags. On empty input the untouched seed
goes to the original finalizers. The [paired measurements](../evidence/measurements/2026-12-22-always-continue/README.md)
show what this second optimization saves.

## When an accumulator can update in place

An always-continuing callback can still do observable work. To replace it
with one addition, the compiler requires a known, capture-free callback
whose entire result is a continuing step with payload `s + x` or `s + 1`.
It matches parameter bindings and resolves the operation to primitive
integer addition. For the first form, the item and state must have the
same integer type. The second requires a U32 state and the literal one.
A helper must return its actual argument unchanged with a true flag.
A helper that ignores the argument and returns a constant fails this test.
The compiler tracks the definitions and constants used by the proof so
an incremental build cannot silently change them under the optimized loop.

The invariant is that after any prefix of delivered items, the private
accumulator equals the original step payload and the flag is true.

1. The original seed supplies both facts, even for a nonzero accumulator.
   With no input, the finalizer sees that seed unchanged. An unknown or
   disabled initial flag disqualifies the update.
2. On the next visit, read the old accumulator and the same item or one.
   The ordinary scalar addition emitter preserves signedness, width and
   wraparound. The callback has no other work, and its result flag is
   true, so storing the sum in the same local restores the invariant.
   Count increases once per visit, independently of the source length.
3. Only this leaf's integer local changes. It owns no storage and shares
   no carry words with siblings. The traversal still visits siblings in
   order, including their stopping calls. The same payloads and flags
   reach the original finalizers in the same nested result type.

The [fixture](../../compiler-goose/tests/fixtures/consumer_accumulators.sq)
also checks captured values, other arithmetic, a trapping operand and
custom finalizers. The [code generation tests](../../tests/cli/test_codegen.py)
check wrapping for all eight integer types and inspect the actual updates.
The nested stats loop emits the same Wasm as the two direct updates in the
[stack store experiment](../evidence/measurements/2026-12-22-sum-count/README.md).

## When an optional integer becomes a scalar

A proven live leaf can drop its per-item presence check if its empty arm
takes the input and its present arm keeps the smaller or larger value.
The compiler follows the actual selector and the resolved comparison
implementation. It checks the integer operands, the three result tags
and which argument each arm returns. Unknown orderings, floats and
possibly disabled leaves keep their ordinary callbacks.

For a nonempty input only, an absent minimum starts at the greatest
integer and an absent maximum at the least. The first comparison then
gives exactly the first item, even if it equals that limit. The result
stays present by induction. A supplied value remains the initial value.
An empty input skips initialization entirely. The optional tag remains
available to the original finalizer and the nested result is unchanged.

See the [executed cases](../../compiler-goose/tests/fixtures/consumer_extrema.sq)
and [separate measurements](../evidence/measurements/2026-12-22-extrema/README.md)
for moving these checks and inlining the comparisons.

## Why the rule holds

For each internal pair, its flag equals the OR of the live flags below it.

1. The original seed starts every child with `continue_with`. All flags
   are true, including for a source that never yields.
2. On each item the pair visits its live children in order. A false child
   flag means every leaf below it has stopped. Skipping that subtree and
   individually skipping all its leaves therefore have identical behavior.
   By induction the same live leaves receive the same input in the same
   order, each once. Retain the state returned on the stopping call.
3. After the updates, each pair computes the OR of its children's new
   flags. Associativity gives the same answer at the root using only the
   leaf flags. Compute this **after** the calls. Short-circuiting the calls
   themselves could starve a sibling.
4. Each pair finalizer consumes both child states in order and returns a
   pair of their results. Rebuild that nesting and finalize stopped leaves
   too. Keep descriptor evaluation, transfers of ownership, traps and
   [producer exit rules](../../docs/language/spec.md#L910) unchanged.

This reasoning applies at any finite depth when the implementation can
prove the pair construction and that the state flows only from those seeds
and step results to the matching reduction. It does not justify changing
an observable descriptor type or rewriting an arbitrary step function.

## Boundaries tested

[cases.sq](cases.sq) includes a heterogeneous three-leaf expansion,
owned arrays with different stopping points, an effectful source, an
empty scoped source, a filtered leaf and three limits on the rule.

- A custom consumer with the state type of two counters returns stop while
  both internal flags are true. For input `#[3, 5, 7]`, its guarded result
  is `(3, 1)`. Discarding its stop gives `(15, 3)`.
- A map around a stopped pair can trap before it reaches either leaf.
  Guard the whole map while a sibling continues to receive items.
- Even an actual pair can be given a replacement state by its caller.
  A stopped parent with live descendants must stay stopped. Require
  private state or preserve that supplied flag.

## Execution

[check.py](check.py) generates three versions of each tree. The library
and hand-expanded versions use a mapped source that traps on an extra
pull after the last stop. A direct range lets the compiler specialize
the library version. Each checks an independent expected result for
each leaf and for root demand. Leaves trap on duplicate, skipped,
out-of-order or post-stop items. Each leaf stops on item 1, 2, 3, 4 or keeps
going. The input ranges from zero to four items. This covers every stop
schedule within the bound, including ties and exhaustion on a stop.

| Ordered shapes | Trees | Cases per runtime |
| --- | ---: | ---: |
| All shapes with 2–6 leaves | 64 | 3,517,000 |
| Left-heavy, right-heavy and balanced with 7 leaves | 3 | 1,171,875 |
| Dynamic stop schedules | 67 | 4,688,875 |
| All nonempty subsets of always-continuing leaves, 3–4 leaves | 89 | 17,685 |
| Total | 156 | 4,706,560 |

At `9323e7b8` both implementations passed all dynamic cases on Linux x64
wtime 0.18.34 and Node 24.12.0, using the same Wasm per tree. The matrix
took 20.5 seconds including compilation. The five focused cases passed
18 assertions each on the native runner and Goose interpreter. As a
negative check, removing one leaf guard, omitting one leaf from the OR
or forcing the root to continue each failed on both matrix runners.

For the 89 trees with always-continuing leaves, the direct version uses
unconditional counters and a fourth version uses sums in the same
positions. The two references set those leaves' limits beyond the input.
Each sum must equal `size * (size + 1) / 2` for the range starting at one.
The runner checks the exact number of both kinds of updates in each
program. The seven original three- and four-leaf trees specialize with
zero such proofs. The other 60 shapes exercise the fallback.

Run from the repository root with a release build, wtime-aot and Node 24.

```sh
python3 benchmarks/consumer-cancellation/check.py
build/squid test --no-cache benchmarks/consumer-cancellation/cases.sq
build/squid test --no-cache --interpreter benchmarks/consumer-cancellation/cases.sq
```
