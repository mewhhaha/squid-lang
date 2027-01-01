# Finite views for nested membership

An executable alternative to [Squid Four, revision 2](https://github.com/mewhhaha/squid-lang/issues/333).
This experiment adds a small source language under this directory. It changes no Squid syntax,
compiler defaults, public types or ABI. The case study uses the real Squid-TS range parser,
precedence implementation and existing membership method in a temporary project. A public
equality fixture exercises the same control flow without needing that checkout.

## What changes in the program

A query over one retained range in today's Squid calls `first.contains candidate`.
The actual two-input control in [programs.py](programs.py) uses the existing stream library.

```squid
if left.is_empty and right.is_empty: return true
return iter.any (iter.all (accepts candidate)) (iter.chain left right)
```

The two files accepted by [views.py](views.py) contain these expressions, respectively.

```python
any_or_empty(all(test(c) for c in row) for row in left)
any_or_empty(all(test(c) for c in row) for row in chain(left, right))
```

Here `test` binds to the same Squid predicate partially applied to the candidate.
The second query concatenates **alternatives**, not the answers to two range queries.
For example, an empty left input followed by a rejecting row must reject. Calling
`contains` on each side and OR-ing would accept. A wildcard represented by one
empty row still accepts. An empty row and zero rows are different values.

**Representation.** A finite view of T is an ordered domain D and a read D → T
over stable, borrowed inputs. An array contributes its valid indices. A chain
contributes a tagged sum of domains, in source order. Never add two U32 lengths
or adjust a pointer. A row is itself a view with a domain determined by its
parent index. A pointwise map composes the read, leaving the domain alone.
In this fragment a comprehension supplies that map and its immediate observer.
No general lambdas, filters, escaping views, unknown calls or effects.

In concrete terms, scalar T has rank 0, a row rank 1 and a range rank 2.
A generator binding reduces the rank of its input by one. A chain leaves
rank unchanged and a Boolean observer returns a scalar. The outer generator
therefore combines a varying number of separately bounded inner traversals.
The elaborator resolves binders, checks ranks and retains ordered spans, including
duplicates. It uses Python's expression parser without evaluation. A scalar test
is the only leaf. A fold carries its seed until a decisive result. `all` stops on
false and `any` stops on true. `any_or_empty` additionally accepts an empty domain,
which can be decided from the span lengths. Nested folds have independent stop
targets. A row failure resumes the outer loop. A row success skips the remaining
rows and the entire right span. Induction over the consumed prefix gives the
same result and the same sequence of predicate calls, including any reached
trap. Duplicating the inner loop for each outer span costs code. The translator
limits input to 1,024 characters and expansion to 512 emitted lines. Rejection
only affects the experiment. No production optimizer silently falls back.

**When to store.** Keep a reusable parsed range owned. Build neither a combined
array nor a vector of row answers for this query. Validation of both texts and
both candidates precedes observation. In particular, a malformed suffix still
fails after a wildcard. The parser's work, including temporary comparator arrays
and the serial calculation of partial upper bounds, is unchanged. A future
one-shot parser would need to continue validation after a match. Skipping
that work changes errors. Removing an explicit copy can also change resource
failures. The allocating control below is a different program, never an automatic
rewrite. The proposal grants no permission to reorder strict effects, mutation,
cancellation, bounds checks or rollback, or to change observable budgets.

## The tree-and-time comparison

[tree.py](tree.py) builds a real graph with the API in [PR 336](https://github.com/mewhhaha/squid-lang/pull/336).
Encode a list as Ø or a pair of head and tail. Rows contain Boolean predicate
results in this reference test. The equations below use total projections with
Ø as the missing child. They describe the graph, not Squid syntax.

```text
started = delay(false, true)
rows    = if started then delay(Ø, next) else input
row     = head(rows)
next    = case(row, Ø, (x, xs) ⇒ if x then pair(xs, tail(rows)) else tail(rows))
done    = empty(rows) or empty(row)
hit     = if empty(rows) then not started else empty(row)
```

Stop at the first done tick. A false head drops a row, a true head advances
within it, and an empty row succeeds. The delay advances even on the first tick.
The Four, Three and Two evaluators check the exact stopping tick and result for
all 3,616 lists of up to three rows of up to three bits.

For comparable Wasm execution, [clock.sq](clock.sq) uses two U32 positions
as the remaining-list representation on resident arrays and evaluates only
the demanded predicate. One tick consumes one comparator or reports completion.
A segment returning false starts the next segment. This is a hand-written
specialization of the recurrence. The reference graph checks traversal only.
No Python evaluator time is compared with Wasm. Separately, `off` and `three`
build **the stock source** with PR 336 and toggle its mixed backend. That
compiler can leave ordinary code in place. Its timings include fallback.

## Reproduce

Use Linux, Python 3.12+, Node 24 and the repository's normal build prerequisites.
Run from the root of squid-lang. The first three commands need no private files.

```sh
python3 scripts/build_compiler.py --dev
python3 -m unittest discover -s benchmarks/semver-views
python3 benchmarks/semver-views/bench.py --builds 1
```

For the tree evaluators, mixed backend and logical heap meter, put WABT
(`wasm-objdump` and `wasm-validate`) on PATH. Use a separate pinned baseline
so later changes to main do not affect either comparison.
Omit `--ts ../squid-ts` for the public inputs. The optional local adapter checks
both Git blob IDs in [programs.py](programs.py) before use. It never fetches or
writes to the client checkout.

```sh
git clone --no-checkout https://github.com/mewhhaha/squid-lang ../base
git -C ../base checkout --detach 19e6a3ca0642c6fb25721c25529ba474e3871270
(cd ../base && python3 scripts/build_compiler.py --dev)
git clone --no-checkout https://github.com/mewhhaha/squid-lang ../four
git -C ../four fetch origin pull/336/head
git -C ../four checkout --detach 5e467f9ebdaec8c97568d7f6e1824d839c6af36e
(cd ../four && python3 scripts/build_compiler.py --dev)
python3 benchmarks/semver-views/bench.py --base ../base --four ../four --ts ../squid-ts \
  --builds 7 --rounds 35 --json /tmp/semver-views.json
```

To repeat the deletion test, use PR 336's existing ablation tool with a full
clone containing the base commit. The destination must be new.

```sh
python3 ../four/benchmarks/squid-four/ablate.py ../cut collections \
  --revision 19e6a3ca0642c6fb25721c25529ba474e3871270
(cd ../cut && python3 scripts/build_compiler.py --dev)
python3 benchmarks/semver-views/removal.py --base ../base --four ../four --cut ../cut --ts ../squid-ts
```

## Measurements on the Squid-TS modules

Squid `19e6a3c`, PR 336 `5e467f9`, Linux x86-64 on a shared AMD EPYC 9V74,
GCC 14 development compilers (nine C units, at most two built concurrently),
Python 3.12.16, Node 24.24.0, WABT 1.0.39. Both compilers used the same
main standard library, one frontend worker, runtime index checks, ABI 8,
a 64 MiB heap and allocation reporting. Builds are fresh compiler processes
with warm filesystem caches. Median wall time includes generating the source
in an already running Python process. RSS is the median per-child peak from
`wait4`. No retained sessions or compiler bootstrap times are included.

| Source and compiler | Build ms | RSS KiB | Core nodes | Wasm bytes |
|---|---:|---:|---:|---:|
| Stock contains and iter.chain | 1,302 | 87,216 | 43,240 | 55,676 |
| View | 1,331 | 87,200 | 43,319 | 55,235 |
| Clock recurrence | 1,312 | 86,800 | 43,289 | 54,153 |
| Direct nested loops | 1,344 | 86,952 | 43,268 | 57,486 |
| Explicit copy and extend | 1,444 | 87,524 | 43,234 | 66,617 |
| PR 336 off | 1,287 | 86,036 | 43,240 | 55,449 |
| PR 336 mixed | 1,335 | 88,576 | 43,240 | 55,515 |

Seven builds per variant, rotating and reversing order. Source and Wasm digests
were stable within each variant. Stock builds ranged from 1,271 to 1,397 ms and
views from 1,278 to 1,381 ms. Source generation medians were 0.16 and 0.43 ms.
There is no demonstrated compilation win. The mixed report had 44 residual
entries, one fast-forward and one whole body. The observer and predicate
remained residual. Strict mode rejected storage. Compare mixed to off to
isolate the flag, since the two compiler revisions differ.

Each time below is the median **milliseconds per invocation** for 35 measured
rounds after six warmups, rotating and reversing order. An invocation includes
packet transfer, parsing, 4,096 queries, a rolling checksum and cleanup.
The single case has twelve failing two-comparator rows and a final equality.
The joined cases split thirteen rows across two arrays. First always hits,
last alternates a final hit and a miss, and miss never hits. The copying
control only copies in the joined cases. Wasm compilation and instantiation
are outside the timer.

| Variant | Single | First | Last | Miss | Last peak B | Extra charged B |
|---|---:|---:|---:|---:|---:|---:|
| Stock | 1.082 | 0.100 | 1.075 | 1.209 | 3,392 | 0 |
| View | 1.075 | 0.096 | 0.999 | 1.165 | 3,392 | 0 |
| Clock | 1.342 | 0.121 | 1.287 | 1.495 | 3,392 | 0 |
| Direct | 1.345 | 0.100 | 1.088 | 1.268 | 3,392 | 0 |
| Copy | 1.131 | 5.319 | 3.939 | 4.605 | 3,648 | 1,048,576 |
| PR 336 off | 1.109 | 0.098 | 1.073 | 1.252 | 3,392 | 0 |
| PR 336 mixed | 1.175 | 0.097 | 1.073 | 1.272 | 3,392 | 0 |

Use PR 336's heap meter on separate untimed Wasm copies. Peak includes setup.
Extra charged bytes are cumulative positive logical heap increments above a
same-length packet with zero queries, for the last workload. They exclude
stack, transport, V8 and resident memory. Copying incurred 4,096 more allocations
but only 256 more peak bytes. Both stock and view charged 4,848 bytes total.
The stock stream library already avoids the extra collection.

The last-case interquartile intervals were 1.056–1.130 ms for stock and
0.991–1.072 ms for views. The 7% median reduction merits a larger workload.
Single-range times differed by less than 1%. These V8 results cannot establish
a general speedup or predict native performance.

Each of seven guests passed 823 checks with the real parser and 1,941 public
checks plus two required trap cases. These include all five comparison operators,
empty inputs and rows, duplicate rows, invalid suffixes, build metadata, long
numeric prereleases and the serial `<=21.34.x-0` boundary. The public tests
exercise every split of up to three rows of width zero to two, including
an unreached trap in a failing row and another in a skipped span. This is
a semver slice. Full Squid-TS, native execution, cancellation under load and
exhausted resource budgets were not tested.

## What can be removed

The view translator is 91 physical Python lines, plus the two expression
files. The full experiment adds 669 non-documentation lines including tests,
controls, instrumentation drivers and the adapter. The translator emits 11 and 21 Squid
body lines. It requires no clock solver,
feedback graph, instant-cycle checks, delay identities, queue, stream callback
or search for a fusible producer in this fragment. The underlying compiler
still processes ordinary loops and the rest of the client. A 14-line clock
helper can also implement the traversal. The two PR 336 modules
`three.goose` and `function_three.goose` total 10,891 lines at the pinned
revision. They cover many other operations, vectorization and fallback.
None of those lines can be credited as savings here.

Keep the production ownership, alias, type, effect, bounds, allocation,
cancellation and ABI machinery. Keep the stream library for producers that
cannot supply stable indices. In particular, this prototype has no replacement
for independent arrival clocks, unbounded streams, rollback or a returned
owned array. No general compiler pass is deleted by this PR.

**Deletion test.** Removing `tryCollectionReduction`, its helpers and the
dispatch path in a disposable compiler deleted 224 lines from
`function_control.goose` and five from `function_entry.goose`. Both stock
and view semver modules stayed byte-identical to their respective baselines.
The pass handles scalar count and sum patterns, so neither version relied on
it. At 65,536 inputs the repository's `filtered_count` and `mapped_sum`
controls still returned the correct values, but both regained a heap allocator
in the Wasm and peaked at 192 and 512 KiB respectively. Keep the pass.
The view removes the need to construct and then recognize a temporary
collection **at this call site**. Existing `iter.chain` also achieves that.
There is no demonstrated net reduction in production compiler code.
