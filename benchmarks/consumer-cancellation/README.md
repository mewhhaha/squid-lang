# Which consumer stop flags can be removed?

[consume.all](../../std/consume.sq)
and user-defined groups can share one loop. Each child may stop independently.
The [direct backend](../../compiler-goose/src/direct/function_spark.goose)
recognizes the callback body at each level, so flat and nested groups can
mix without changing the state or result type. See the [API comparison](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-22-consume-all/README.md),
[original x64 group comparison](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-22-groups/README.md)
and [original nested measurements](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-22-paired-steps/README.md).

## Compiler boundaries

The step must visit each child once in tuple order. It may unpack the
tuple directly or use a positional tuple builder as in `consume.all`.
For a builder, the state and callback must use the same field index.
The compiler checks the guard helper's body and requires demand to
start at false and accumulate the OR of the updated flags. Each guard must check that child's flag, apply the captured
callback to the child's payload and the unchanged item, and leave the
child unchanged on the false path. The result must return every updated
child in order and combine all updated flags with OR. Parentheses may
vary. An explicit continue/stop branch must forward the same tuple through
verified constructors on both exits. An unrecognized subgroup remains
a single guarded callback, preserving any extra work or cancellation rule.

The loop must have one private carry, scalar items and a flat state of at
most 16 words with no memory ownership. A transparent yield may forward
the item. Each internal group must start live. Unknown targets, unproven
internal gates and unsupported layouts keep ordinary lowering. This
includes zero-word payloads such as the Unit state of `consume.ignore`.

The size limit applies separately to the returned descriptor and the
loop state. For example, six U32 leaves use twelve words for the flags
and values plus four for the step and finish callbacks. A seventh makes
that descriptor indirect. A local step with no returned descriptor fits
seven leaves plus the root flag in fifteen words. Eight need seventeen.
The compiler reuses the captured values of wider callback tuples without
enlarging the inline four-capture arrays or changing closure layout in Wasm.

The [group fixture](../../compiler-goose/tests/fixtures/consumer_groups.sq)
exercises a five-way reducer, a disabled group, owned storage and a
runtime choice of callback. The [code generation tests](../../tests/cli/test_codegen.py)
also change guards, operands, OR terms and output positions independently.
A swapped stop result must still be visible on the final item.

The [executed fixture](../../compiler-goose/tests/fixtures/consumer_cancellation.sq)
checks unequal stops, visible intermediate flags, a caller-controlled
parent flag, a trapping map, owned storage and a pair using AND in place
of OR.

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
goes to the original finalizers. The [paired measurements](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-22-always-continue/README.md)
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
[stack store experiment](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-22-sum-count/README.md).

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
and [separate measurements](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-22-extrema/README.md)
for moving these checks and inlining the comparisons.

## Why the rule holds

The invariant at a group boundary is that a stopped group has no live
child. A live group may start with some or even all children disabled.

1. The proof requires each recognized group to start live. Keep the actual
   leaf flags and payloads, including caller-supplied values. With no
   input, the original seed reaches the finalizer unchanged.
2. On each item the group visits its live children in order. A false child
   flag means every leaf below it has stopped. Skipping that subtree and
   individually skipping all its leaves therefore have identical behavior.
   By induction the same live leaves receive the same input in the same
   order, each once. Retain the state returned on the stopping call.
3. After the updates, each group computes the OR of its children's new
   flags. That restores the invariant for any number of children. Compute
   this **after** the calls. Short-circuiting the calls themselves could
   starve a sibling. Keep every observable intermediate flag unless the
   proof shows it stays true.
4. Each child owns a disjoint slice of the private state with the exact
   input and output types of its callback. Updating one slice cannot
   replace another. Keep the original finalizers, including those for
   stopped leaves, so the result retains its exact nesting. Descriptor
   evaluation, ownership transfers, traps and [producer exit rules](../../docs/language/spec.md#L910)
   remain unchanged.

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

[check.py](check.py) generates at least three versions of each tree. The library
and hand-expanded versions use a mapped source that traps on an extra
pull after the last stop. A direct range lets the compiler specialize
the library version. Each checks an independent expected result for
each leaf and for root demand. Leaves trap on duplicate, skipped,
out-of-order or post-stop items. Each leaf stops on item 1, 2, 3, 4 or keeps
going. The input ranges from zero to four items. This covers every stop
schedule within the bound, including ties and exhaustion on a stop.

| Ordered shapes | Trees | Cases per runtime |
| --- | ---: | ---: |
| All binary shapes with 2–6 leaves | 64 | 3,517,000 |
| Left-heavy, right-heavy and balanced with 7 leaves | 3 | 1,171,875 |
| Flat groups of 3–8 leaves and mixed groups of 4–5 | 10 | 2,478,750 |
| All nonempty subsets of always-continuing leaves, 2–4 leaves | 144 | 28,260 |
| Total | 221 | 7,195,885 |

For the 144 trees with always-continuing leaves, the direct version uses
unconditional counters and a fourth version uses sums in the same
positions. The two references set those leaves' limits beyond the input.
Each sum must equal `size * (size + 1) / 2` for the range starting at one.
The runner checks the exact number of both kinds of updates in each
program. For seven and eight flat leaves, it also builds a local step
to check the separate descriptor and loop-state limits.

Run from the repository root with a release build, wtime-aot and Node 24.

```sh
python3 benchmarks/consumer-cancellation/check.py
build/squid test --no-cache benchmarks/consumer-cancellation/cases.sq
build/squid test --no-cache --interpreter benchmarks/consumer-cancellation/cases.sq
```
