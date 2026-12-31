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

## Compiling unchanged Squid

The compiler has an independent Goose implementation. After `just build`,
compile the same source through either target.

```sh
fixture=benchmarks/squid-four/primitives.sq
build/squid run "$fixture" swap 8 --squid-three-only
build/squid build "$fixture" /tmp/packed.wasm --squid-three-only --report-alloc
build/squid build "$fixture" /tmp/bits.wasm --squid-three-only --squid-three-bits
wasm2wat /tmp/bits.wasm
```

Both produce `1973` for `swap 8`. The two loop variables exchange values
on each tick. Computing one new value and writing it before reading the
other would incorrectly make them equal.

| Option | Behavior |
| --- | --- |
| `--squid-three` | Try each checked function or worker as a packed graph (accepting profitable loops, SIMD, algebraic powering, collectors, and budget observations). On refusal, use ordinary lowering and try loop regions and fast-forward SIMD prefixes within the body. |
| `--squid-three-only` | Require graph emission at those body boundaries (including straight-line functions). Fail on the first refusal. |
| `--squid-three-bits` | Emit literal cases over bits for both bodies and nested expression/loop regions. This enables the experiment and can be combined with strict mode. |

These are compiler options, also accepted by `squid test` and the project
server. Every combination participates in the compiler identity. The
parser, type and ownership checks, runtime helpers, ABI wrappers, adapters,
storage driver and final Wasm passes remain shared in strict mode. A strict
build tests the checked bodies that reach this emitter. It does not certify
that every instruction in the module came from the graph.

### Reading the implementation

1. [The planner](../compiler-goose/src/direct/function_three.goose) translates
   typed Core. It uses wires for single-assignment bindings, known products
   for records, constructor tags for sums and presence plus payload for
   eligible two-way alternatives. It can expand saturated static calls.
   Branches mask the clock. A return carries a result on the terminating
   tick. Loop variables read the old vector until every successor has been
   computed. A later loop samples its seeds only once the earlier loop stops.
2. [The network](../compiler-goose/src/direct/three.goose) starts with
   `zero = past(zero)` and `one = pair(zero, zero)`. Integer values are
   low-bit-first products with 8, 16, 32 or 64 Boolean leaves. Static
   projections simply reuse wires. Shared cases implement arithmetic,
   comparisons, shifts, counts and divisions with a proven safe divisor.
   Each past cell retains its own identity. The validator checks all
   dependencies before following live outputs through the feedback edges.
3. The packed target uses whole-word instructions for groups of wires
   constructed by the planner. The literal target emits the Boolean
   equations and packs and unpacks at the boundary. Both retain the clock
   and failures as observations. Conditional reads can drop the load for
   an unused item while preserving its bounds failure and source location.
   A collection can send the driver one U32 per enabled tick. It uses
   Squid's ordinary array initialization, growth and failure protocol.
4. Unsupported shapes, recursive workers, nested loops, unresolved
   ownership obligations and unproved resource limits cause refusals.
   Each plan has limits of 1,024 Core visits, 1,024 word slots in bit mode
   (2,048 in packed mode) and 65,535 cells. These cap expansion per attempt.
   A failed whole-body attempt can still cost time in mixed mode.

Use `--report-alloc` with one frontend and one semantic worker for
an untimed census. A `three: body` record describes a successful body,
`three: residual` gives the first obstacle, `three: region` describes a
successful region inside ordinary lowering, and `three: fastforward`
describes a 16-byte SIMD prefix before a `for ever` / `while` loop. Definitions can be inlined,
specialized or pruned afterwards. The benchmark distinguishes those plans
from surviving definitions and measures entry counts on a separate guest.

## Independent length rule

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
