# Proposal for checked iterator fusion

**Draft for review.** The proposed `@[fused]` annotation is new syntax.
The examples run on Squid [935c74b4](https://github.com/mewhhaha/squid-lang/commit/935c74b4)
when the annotation lines are removed.

## Decision

Add one optional assertion on a local `let` binding. It asks the compiler to
prove that the right-hand side reduces one array or view to a scalar in a
single forward pass without temporary collections or dynamic dispatch.
A failed or inconclusive check is a build error. Removing the annotation
restores ordinary compilation and leaves the expression's meaning unchanged.

Library authors use ordinary Squid functions. There is no registration,
privileged module or required producer annotation. Existing `@[inline]` can
help the compiler expose callback bodies. It never counts as proof.

## Syntax and scope

```text
checked_binding ::= "@[fused]" newline "let" identifier [":" type] "=" expression
```

The annotation covers the entire initializer, including calls inside it.
Setup in earlier bindings and later uses of the result are outside the check.
The first version accepts pure local bindings with a scalar result. Reject
other placements, including function declarations, destructuring and effectful
`use` bindings, at the annotation with a placement or type diagnostic.

Check each reachable concrete specialization independently during code
generation. Report the concrete type and instantiation site on failure. A
generic definition with no compiled uses has no verified instances. Type
checking alone may report the obligation as pending.

## Pass — a local combinator and two input types

```squid
import * as iter from "std/iter"

@[inline]
func evens
  (source: (own acc -> (U32 -> Step acc)) -> (own acc -> Step acc))
  -> (step: own acc -> (U32 -> Step acc))
  -> (init: own acc): Step acc =>
    return source (func (state: own acc) -> x =>
      if x % 2 == 0:
        return step state x
      return continue_with state) init

func square (x: U32): U32 => x * x

func score values: U32 =>
  @[fused]
  let result = iter.from_iterable values
    |> evens
    |> iter.map square
    |> iter.take 2
    |> iter.sum
  return result

io run (n: U32): U32 =>
  let xs = #[3u32, 2, 5, n, 8]
  return score xs + score (&xs[..])
```

For `run 4`, each invocation of `score` sees the even values 2 and 4,
returns 20, and stops before 8. The result is 40. The allocation of `xs`
is outside the assertion. Both instantiations must pass independently.
A direct call to `square` is fine because its body is available and the
compiler can verify it contains only scalar arithmetic.

## Fail — a temporary collection

```squid
io buffered (n: U32): U32 =>
  let xs = #[3u32, 2, 5, n, 8]
  @[fused]
  let result = iter.from_iterable xs
    |> evens
    |> iter.collect_array
    |> iter.from_iterable
    |> iter.sum
  return result
```

```text
error[F001] intermediate array in a checked traversal
  |> iter.collect_array
     ^^^^^^^^^^^^^^^^^^ builds an array that the next stage reads
  note: the second traversal starts at iter.from_iterable
  help: remove collect_array and the following from_iterable
```

The passing initializer is `iter.from_iterable xs |> evens |> iter.sum`.
If the buffer is intentional, remove the assertion or check a separate
reduction over the completed buffer.

## Fail — the same source is traversed twice

```squid
func twice xs: U32 =>
  let total = 0u32
  for x in xs:
    total := self + x
  for x in xs:
    total := self + x
  return total

io replay (n: U32): U32 =>
  let xs = #[3u32, 2, 5, n, 8]
  @[fused]
  let result = twice xs
  return result
```

```text
error[F004] second traversal of xs
  for x in xs:
  ^^^^^^^^^^^^ second loop in twice
  note: first loop in twice also reads xs
  note: required by @[fused] on result in replay
  help: sum xs once and double the result
```

The second example allocates no temporary array. Checking allocation alone
would miss the extra pass.

## Verification rule

After ordinary type, ownership and effect checks, preserve the binding's
source span through specialization. Check the lowered traversal before
emitting the final Wasm module. Verify the following properties from control
flow, value flow and known callee bodies.

1. There is one indexed array or view traversal, or a proven zero-trip
   version of that traversal. Its index moves forward once per visited
   item. No stage can restart it or read another element independently.
   Filtering may skip the consumer. Early termination may visit a prefix.
2. Stage state and the result are scalars or, for internal state, fixed
   tuples or records of scalars. No collection construction, growth,
   heap allocation or escaping closure occurs in the checked region.
3. All per-item calls have a known direct target with a verifiable body.
   Reject indirect calls, runtime selection between callback targets,
   opaque callees, recursion and additional loops in this first version.
   Existing compiler-generated bounds checks and traps remain allowed.
4. The assertion never authorizes reordering, duplicating or dropping
   evaluation. Preserve arithmetic, traps and the existing `Step.more`
   stop behavior. An eager expression keeps its eager semantics.

The implementation can start with conservative checks on the existing
indexed loop lowering and [lambda sets](LAMBDA_SETS.md). Record the
source of each violation as stages are lowered. Retain the origin of
inlined stages across modules. Verify the selected code path after any
optimization fallback. A favorable inline decision alone is insufficient.

### Diagnostic policy

| Code | Primary span | Example remedy |
|---|---|---|
| F001 | First temporary collection or allocation | Stream directly, or move intentional setup outside the binding |
| F002 | Closure escaping the traversal | Pass the step directly to the producer |
| F003 | Callback whose target is selected at runtime | Select between two checked bindings before traversing |
| F004 | Second source traversal | Combine accumulators in one pass |
| F007 | First operation the verifier cannot prove | Show the unavailable callee, unsupported source, extra loop or exhausted budget |

Report the earliest causal obstruction with a note at the requesting
binding. Prefer a specific cause over its consequence. For example, the
buffered pipeline gets F001 and a note about the second pass. An unknown
result gets F007 even if the generated code might be efficient. An
unannotated expression gets no new diagnostics. A failed build must leave
any previous successful output untouched.

## Acceptance checks

| Case | Expected outcome |
|---|---|
| Both `score` instances above, including after moving and renaming `evens` in another module | Pass with the same results |
| Empty input, no even values, or `take 0` | Pass and return zero without calling `square` |
| Map `12u32 / x`, take one and sum on `#[2u32, 0]` | Pass and return 6. The second item must never trap |
| Same pipeline on `#[0u32, 0]` | Pass verification and trap at runtime on the first item |
| `buffered` and `replay` | Fail with F001 and F004 respectively |
| A well-typed callback chosen at runtime with two remaining targets | Fail with F003 even if dispatch uses a branch |
| Generic call with an unsupported custom cursor | Fail with F007 at that instantiation, preserving cursor semantics without the annotation |
| Ordinary build with all assertions removed | Preserve current output and diagnostics |

For the examples above, the unannotated compiler passed 27 runtime checks
across nine inputs. Wasm inspection showed one loop per `score` instance,
two loops and array growth in `buffered`, and two loops in `replay`.
These observations establish the baseline for the proposed tests. The
diagnostics and verifier remain to be implemented.

## Rollout

Start with the binding assertion and conservative verifier. This is the
smaller change and should catch regressions in already-specialized pipelines.
Measure compile-time overhead against unannotated builds and check that
passing assertions leave the generated code unchanged. The expected benefit
is predictable code generation. There is no promised speedup, SIMD width
or machine instruction count.

A later traversal representation could carry proofs across separately
compiled helpers and support effectful steps, multiple sources and more
complex state. That requires more compiler and interface work. Use actual
F007 cases to prioritize it. Defer `@[fusible]`, automatic eager array
fusion and a new reporting flag until those cases justify them. Existing
[function receipts](RECEIPTS.md) remain useful for inspecting whole
functions.
