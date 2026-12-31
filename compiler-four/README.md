# Squid Four

An opt-in implementation of [#333, revision 2](https://github.com/mewhhaha/squid-lang/issues/333).
Run from the repository root with Python 3.12 or newer. No packages are required.

```sh
printf 'a\r\nb\n' | python3 compiler-four/four.py
python3 compiler-four/four.py --observe count --stats
python3 compiler-four/four.py --observe count --stats --no-history
python3 -m unittest discover -s compiler-four
```

The example emits starts `[0, 3, 5]`, count `3`, rank `[0, 0, 0, 1, 1, 2]`,
everyOther `[0, 5]` and breaks `[3, 5]`. Repeat `--observe` to select a subset.
The driver supplies a sentinel tick even on empty input.

## Execution

* The default `--target three` runs **pair, case and past**. A past cell returns
  a leaf at tick zero. A shared, self-fed past supplies zero and a delayed pair
  marks later ticks. A case selects each nonempty seed exactly once. Child
  references are case arms that return the bound left or right child.
* `--target four` runs the reference equations with literal leaves and seeded
  delays. `--target two` uses only D and past. D constructs on a leaf and
  projects on a pair. It may allocate temporary pairs.
* `graph.py` validates the entire network before pruning, including unused
  arms. Case binders are lexical. A delay successor must be closed over those
  binders. Every tick reads one register vector, observes outputs and replaces
  the vector simultaneously. Stack depth and FIFO skew can consume unbounded
  memory in this model. Host limits still apply.
* `streams.py` separates Boolean presence from payload. Pointwise zip needs
  the same clock, coincidence drops unmatched ticks and ordinal zip queues
  unmatched items until both fronts are ready. Feed an explicit end per lane
  and keep ticking until done. Finite folds supply their seed as the default
  on an empty trace. A missing last value with no default is an error.
* `lower.py` follows live feedback edges, shares pure combinational nodes and
  optionally moves literal comparisons across zero or nonzero byte histories
  rooted at input ports. It can expand fixed words to low-bit-first trees.
  The count example retains 42 logical bits with this rewrite and 57 without.
  These numbers describe the word graph before reduction. They exclude Python
  object storage and the reset protocol.

## Scope

Build graphs in Python or pass `--equations path.txt` to read the restricted
byte equations shown in `equations.PROGRAM`. Names must be defined once in
dependency order. The reader accepts Boolean expressions, equality with
unsigned literals, previous values and the sample's stream observations.
It reads syntax trees without evaluating Python. This is a separate research
driver. `equations.scanner` and `slices.py` are manual ports.
`emit.py` emits ordinary Squid for bounded graphs. The D representation
`1 + 2a + 4b` only encodes pairs of bits in that backend. Buffered vectors
use a complete immutable input. Streaming vectors carry history across blocks.
Both process the partial tail and EOF once and decline running rank and
alternating feedback. These use the scalar implementation.

The experiment adds no grammar. Existing Squid still owns storage, checked
accesses, host effects, rollback, error delivery and the ABI. Tree evaluation
does not model these boundaries or replace general Squid inference.

## Squid integration

After `just build`, try the opt-in rule with existing syntax.

```sh
build/squid run benchmarks/squid-four/clock.sq exact 37 --squid-four
build/squid build benchmarks/squid-four/clock.sq /tmp/clock.wasm --heap-mb 32 --squid-four
wasm-objdump -x -j Code /tmp/clock.wasm
```

`--squid-four` also works with `squid test` and the compiler's
`build`, `build-project` and `serve-project` commands. It enables one
automatic observation rule at a proven single-use U32 entry. An exact
zero-based range contributes once per tick, including after a total map.
Its length needs only the end and a check for the heap limit the original
arrays would have reached. The two-array case needs both allocations live.
The existing filtered count keeps its predicate. Trapping or unresolved
expressions, escaping owners, unproved budgets and additional consumers
retain ordinary lowering. The flag participates in the compiler identity.

The [experiment harness](../benchmarks/squid-four) measures this rule
independently of the manual translations.
