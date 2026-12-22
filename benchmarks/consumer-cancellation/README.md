# Which consumer stop flags can be removed?

A private tree built from [consume.both](../../std/consume.sq#L102) can
drop the intermediate `Step` records while keeping independent cancellation.
Keep one flag and one owned state per leaf, plus the outer `Step` returned
to the source. Keep every unknown consumer, including a wrapper around a
pair, as a leaf. The result retains the original tree shape.

This is a source-level experiment following the [native profile](../evidence/measurements/2026-12-22-pair-profile/README.md).
The compiler and library are unchanged.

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

[check.py](check.py) generates real Squid for the library tree and an
expansion with just leaf guards. Each runs against an independent expected
result for each leaf and for root demand. A leaf traps on a duplicate,
skipped, out-of-order or post-stop item. The source traps on an extra
pull after the last stop. Each leaf stops on item 1, 2, 3, 4 or keeps
going. The input ranges from zero to four items. This covers every stop
schedule within the bound, including ties and exhaustion on a stop.

| Ordered shapes | Trees | Cases per runtime |
| --- | ---: | ---: |
| All shapes with 2–6 leaves | 64 | 3,517,000 |
| Left-heavy, right-heavy and balanced with 7 leaves | 3 | 1,171,875 |
| Total | 67 | 4,688,875 |

At `9323e7b8` both implementations passed all cases on Linux x64
wtime 0.18.34 and Node 24.12.0, using the same Wasm per tree. The matrix
took 20.5 seconds including compilation. The five focused cases passed
18 assertions each on the native runner and Goose interpreter. As a
negative check, removing one leaf guard, omitting one leaf from the OR
or forcing the root to continue each failed on both matrix runners.
These tests cover the source transformation. A future compiler pass
still needs its own eligibility, ownership, code generation and timing
checks.

Run from the repository root with a release build, wtime-aot and Node 24.

```sh
python3 benchmarks/consumer-cancellation/check.py
build/squid test --no-cache benchmarks/consumer-cancellation/cases.sq
build/squid test --no-cache --interpreter benchmarks/consumer-cancellation/cases.sq
```
