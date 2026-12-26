# Lambda set specialization in Squid

Status: implemented and verified (December 2026).

Reference: William Brandon, Benjamin Driscoll, Frank Dai, Wilson Berkow and
Mae Milano, *Better Defunctionalization through Lambda Set Specialization*,
PLDI 2023 (<https://www.languagesforsyste.ms/publication/lss/>).

## The idea

LSS annotates every function type with a *lambda set*: the finite set of
lambdas (closure literals, named functions and their partial applications)
that values of that type may be. Lambda sets are inferred by unification and
generalized like type variables, so a polymorphic higher-order function is
polymorphic in the lambda sets of its function-typed parameters. Specializing
a higher-order function with respect to its arguments then becomes ordinary
monomorphization over lambda sets: every call to a function value whose
lambda set is `{f}` is a direct call to `f`, and a set `{f, g}` is a `match`
over the two. Unlike earlier specializing defunctionalization, LSS puts no
restrictions on how function values are used: they may be stored in data,
returned, joined and passed through polymorphic code.

## Where Squid stands

Squid's callable model (spec §6.4) already avoids most indirect calls by
restricting closures:

- downward closures and partial applications are templated into their
  callee (`KnownClosure` facts plus `CallSpec` instances in `direct/`);
- storable values are `A -> B` table indices and `*(A -> B)` fat pointers,
  called with `call_indirect`.

The templating only works while the closure's identity is visible as a
local fact in the emitting function. It is lost as soon as a function value
flows through a module `const`, a record field, an array element, a function
result, or an `if`/`case` join. The reviewed Gdev build (`main.wasm` of
4 December 2026) still has **1,606 `call_indirect` sites**. The largest
group is a single idiom: `const plot_center = polar.plot_center grid`,
where `polar.plot_center grid = func plot => ...` returns a closure literal.
Each of its 262 call sites performs `call_indirect` although only one lambda
can ever reach them.

## Design

LSS in Squid has two halves.

### 1. Lambda-set inference (`direct/lambda_sets.goose`)

A whole-program pass over the typed Core of every unit runs once before
emission, next to `squid_check_wire_schema::analyze`.

- **Abstract values.** A union-find graph of value classes. Each class has
  a lambda set, a `top` flag (unknown lambdas may be present) and lazily
  created structural children keyed by selector: record field symbol,
  product index, array element, and function parameter / result.
  Constructors are transparent: a nominal value's class is its payload's.
- **Lambdas.** A member is a closure literal `(unit, node)`, a named
  function partially applied to `k` arguments `(unit, binding, k)`, a
  primitive alias, or a constructor function. Adding member `L` to class `C`
  unifies `C.param` / `C.result` with `L`'s parameter and result classes.
- **Flow.** Each Core form unifies the classes it connects: `bind` and
  references, `apply` (callee `param` with the argument, callee `result`
  with the node), `call` (instantiated callee summary), records, products,
  projections (including statically resolved UFCS methods via `dispatchTarget`),
  `update`, patterns in `case` / `let` / loops, array literals, indexing and
  element-preserving `array_op` and `storage` operations (including `@freeze`,
  `@copy`, `@storage.push`, `@storage.read`, `@storage.length`, views and
  `with_indices`), `if` / `case` joins, block `return` values, loop
  carries and branch merges.
- **Type filter.** Only values whose type may hold a function (functions,
  type variables, and nominals or structures that contain them) get
  classes. Everything else is skipped, which keeps the pass linear and
  cheap. All temporary union-find and Tarjan state lives in a local
  `root struct Analyzer` freed when `analyze` returns; compact extracted
  tables (`ls_nodes`, `ls_globals`, `ls_global_results`, `ls_node_fields`,
  `ls_canonical_closures`, `ls_sets`, `ls_lam_*`) live read-only on
  `squid_direct_emit::State` (inherited by parallel `fork()` workers and
  invalidated on Track 5 replay cache resets).
- **Polymorphism (the LSS part).** Named functions are solved in
  strongly connected components of the call graph. A solved function's
  parameter and result classes, with everything reachable from them, form
  its summary. Each `call` or reference instantiates a fresh copy of the
  summary, exactly like HM instantiation of generalized lambda-set
  variables; calls inside one component unify monomorphically. Classes
  reachable from module constants are shared (not generalized), like the
  value restriction.
- **Escapes.** Values that reach forms the pass does not model (host
  calls, exports, effect handlers, staging, unmodeled storage ops,
  unresolved method arguments) are marked `top`. A lambda in a `top` class
  has unknown callers, so its parameters become `top` as well. An unresolved
  method can invoke its receiver with arbitrary arguments. The receiver
  retains its own identity, and all its children (parameters, results and
  fields) become `top`. Exported, test, kernel/process, and unresolved
  dispatch targets start `top`.
  A field step is not a method call, although the checker can leave a dispatch
  signature on it: in `one.size`, where the type of `one` is known only after
  the step was seen, or inside `site.code.length`. The pass looks for the field
  first, like the backend. Otherwise every method with the name of such a field
  would start `top`.
- **Result.** For each node, global constant, function return, and
  function-bearing composite field, the union of its class's set over every
  instantiation (copies are merged across `unify` via a circular ring), or
  *unknown* when any contributing class is `top`, cyclic, empty, or larger
  than `FACT_LIMIT` (32). `--report-alloc` separates empty, opaque,
  cyclic and budget losses from closed sets by size. Sets of 9–32
  members are available to the storage analysis. Code generation
  still caps dispatch at `DISPATCH_LIMIT` (8), keeping dynamic calls
  and their original evaluation order beyond that limit.

The result is sound for every backend instance, because a node's set is the
union over all of its contexts.

### 2. Specialization in the direct backend (`direct/function_lambda_sets.goose`)

The backend keeps its 2-word closure representation `(table index, env)`.
Lambda sets supply facts the backend could not derive locally:

- **Type-context filtering.** When resolving a lambda set at a concrete
  monomorphized call site of type `ty`, members whose declared type is
  provably incompatible with `ty` (up to `Tag.domain` refinements) are
  filtered out. A polymorphic higher-order function called at distinct
  concrete types (`U32 -> U32` vs `U64 -> U64`) narrows to a singleton at
  each monomorphization.
- **Singleton sets (lazy `KnownClosure`).** When a function value — or an
  unboxed record/tuple/single-constructor nominal such as `Codec` — resolves
  to a singleton `{L}` (directly or after type filtering), `noteLambdaSet`
  records a lazy `KnownClosure` (`caps_from_env = true`) with **zero Wasm
  instructions emitted** at the producer. Captures are loaded from `env`
  only when a call site actually consumes the `KnownClosure`, and `CallSpec`
  passes `cap_tys` straight through to specialize callees per lambda.
  Inlining (`tryInlineKnownLambda`, extended to wildcard/`Unit` parameters)
  runs first, with a direct-call fallback (`call` to a canonical
  `parent = 0xffffffff` lambda instance) when a closure body declines to
  inline.
- **Small sets (`2..=8`).** A function value carries a compiler-local offset
  into the inferred sets through aliases and captured locals. For example,
  a driver selected between an array and a range keeps those two choices
  inside an inlined consumer. Fresh locals at a join use the merged facts.
  `tryDispatchLambdaSet` in `applyChain` /
  `applyEvaluatedChain` (and `callTarget` for function-valued module
  constants and over-applied calls) emits a defunctionalized `if / else if
  / else` chain comparing `fn_local` against each member's deterministic
  adapter or canonical `parent = 0xffffffff` lambda table slot, calling or
  inlining each arm directly (with up to one non-canonical closure placed
  in the unconditional `else` arm).
- **Fallback & controls.** Anything else keeps `call_indirect`, so
  imprecision costs performance, never correctness. `SQUID_NO_LSS=1`
  disables the pass; `SQUID_LSS_TRACE=1` prints summary counts to stderr.

A member is only used when the backend can rebuild it without the context
that created it: its concrete type matches the call site's type, it needs
no trait evidence context, and none of its captures is a `with` handler
cell, a host-RO `view`, a recursive nominal, or a deferred polymorphic
local closure.

### Returning a closure directly or through a generic adapter

When a function returns a single closure, the inliner can keep the concrete
values it captured. This covers both a bare `produce:` and an application
such as `produce iter.stream:`. For an adapter, applying it to the closure
must still leave another parameter unsupplied. Neither body runs at the
point where the source is built.

In `func pair x => produce:`, the parser returns the source as a value.
This separates the generated consumer and owned seed from the parameters of
`pair`. Flattening all three parameters into one curried function can lose
the concrete consumer at calls made deep inside a pipeline.

Normally an inlined function's result slot materializes the closure and
drops its capture information when the return block closes. For a single
exit, `returnedClosureRoot` lets `inlineSmall` keep the original locals
and carry their closure facts into the caller. A subsequent call can then
specialize the lambda and any partial adapter. A use requiring a stored
function still materializes the closure through the ordinary path.

This optimization accepts up to four plain captures from the factory's
parameters. It excludes dynamic adapter selection, multiple exits, and
calls needing contract evidence. It leaves the global lambda-set rules for
reconstructing an environment from a function type unchanged.

## Verified evidence

- **Language tests (`tests/lang/batch_d/lambda_set_specialization.sq`):**
  20/20 assertions passing across module-const returned closures, partial
  constants, `Codec`-style records + UFCS methods, named/closure/mixed
  control-flow joins, literal and `@storage.push` function arrays, `@freeze`
  closures, type-filtered polymorphic HOFs, multi-arg curried joins, `with`
  handler cells, and loop-carried function rebindings.
- **Executed-Wasm & disassembly laws
  ([archived test suite](https://github.com/mewhhaha/squid-lang/blob/41f92b9846d882ed71e0759b1171fcbd88778f3b/tools/squid-cli/tests/lambda_set_specialization.rs)):** 3/3 passing,
  verifying exact results, **zero `call_indirect`** in `wasm2wat` output,
  and sound Track 5 incremental session replay after editing closure bodies.
- **Full `just test` release gate (`squidc-goose` release SHA-256 `d8abc5251daa227e38606855b4b8f173d10f026c11467366633bc1df04466db9`):**
  - `harness`, `release-build`, `verify_{goosehash_constants,lexer_pow10,bytes_pow10}`: all exit 0.
  - `test_direct.py`: `runtime` 9,231 B, `writer` 354 B.
  - `test_uniqueness.py`: 206/206.
  - `test_fixtures.py`: 114/114 (recording 12 reviewed improvements: 4 unit-param closure inlinings dropping 1 function each; 10 fixtures strictly reducing `call_indirect` `28 → 17`, 4 down to 0, with 19/19 export runtime parity checks passing).
  - `cli-test` + `cli-build` (`tools/squid-cli`, Rust 1.99.1): all unit and integration suites passing.
  - `guests-std`: 53/53 modules, 126/126 tests, 2,021/2,021 assertions.
  - `guests-lang`: 207/207 modules, 274/274 tests, 8,326/8,326 assertions.
  - Note: sibling `../gdev` currently has an unrelated WIP frontend error in `src/world/colony_paths.sq` (`unknown value: Some`) from another session; Gdev full-frame re-qualification awaits that session landing.

## Borrowed callback arrays across inline calls

An inlined loop over a borrowed array parameter can use the singleton
lambda set of the element in the caller's one-element array literal.
This preserves the exact target when many calls use different functions
with the same signature. The emitter checks the named callee, arity,
parameter binding and ownership before reusing the existing closure
lowering. The call site is saved and restored around each expansion.

During retained replay the emitter has no current whole-program lambda
sets. It can still resolve a single named global function directly from
the current literal. The target must be capture-free, have a matching
concrete closure type and need no evidence. Replay still checks the
instance dependencies. An edit that mixes targets restores the general
call, and reverting to the singleton restores the direct call.

Owned parameters, mixed arrays and unresolved targets keep the general
path. This leaves the eight-target dispatch limit unchanged.

## Specialization of flat arguments

A concrete call context can carry eight callable pairs within the
16-word flat argument limit. The key distinguishes closure instances
in each slot. Captured values still travel in the environment at run
time. The existing per-callee context budget and depth limit apply.
When a further context exceeds the budget, the shared body handles it
and `--report-alloc` reports a `callback-context` decline.

### Named visitors

A helper can retain up to 24 contexts when its only specialization is
a known, capture-free named function passed as a whole argument. The
function must take at least three parameters and own the first. A full
application can then pass the updated state directly and avoid two or
more intermediate closures. This also applies to a helper that only
forwards the visitor.

The extra contexts are available to monomorphic helpers with no
obligations and a body cost of at most 256 syntax nodes. They share the
existing per-callee count. Other calls keep their existing limits, and
the compiler still stops propagating callback identities at depth three.
A dynamic set of nine targets still exceeds the eight-arm dispatch limit.

## Lexically available handlers

During emission of a handler body the compiler tracks up to 16 live
operation frames. An explicit application can use the innermost matching
frame local, even if its handler slot is dynamic. A known slot additionally
allows a direct adapter call. This includes state get and set adapters.
The argument runs in the caller's context. The handler runs in the
saved outer context of its frame, allowing forwarding to a shadowed
handler. The caller's context is restored before continuing.

At a direct call, a named helper can inherit the caller's handler
information even with `@[noinline]`. Its effect row must name an installed
operation. The specialization key records the frames from the oldest
match through the top of the stack, including intervening handlers.
The helper loads their addresses from the current invocation once on
entry and checks the full operation type at each use. A literal handler
can have a known call target even when it captures mutable state. The
captured values still come from the live frame.

This uses the existing per-function specialization budget, with at most
four levels of specialization and 256 syntax nodes per helper. Larger
bodies can be costly to duplicate when a first-class use also needs the
shared body. First-class operation values, deeper stacks and calls
without sufficient handler information keep the usual runtime lookup.
`--report-alloc` identifies `lexical-frame` and `lexical-target` decisions
by unit, byte offset and emitting instance.

## Checking decisions after edits

The [retained project tests](../../tests/cli/test_projects.py) edit callback targets,
constants and captures. They check the reuse decisions in the build reply,
inspect the generated calls and execute the changed exports. The
[instruction tests](../../tests/cli/test_codegen.py) also cover polymorphic
callbacks, records and frozen closures.

For large sets, `--report-alloc` reports the number of members, the
decision to keep an indirect call and the result of the storage and
division checks separately. An open ambient effect row can occur on a
pure arithmetic body. The compiler keeps that row open and scans the
actual operations of every member to establish the narrower properties.
A call outside the analyzed set or an unsupported operation prevents
a positive conclusion. `SQUID_LSS_TRACE=1` logs the seven phase durations
in microseconds, and `membership_bytes` counts the retained set entries
alone. The [edit study](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-15-qualification/README.md)
compares fresh, retained and disabled-specialization execution.

Handler diagnostics now distinguish a missing lexical context, a depth
limit and a missing matching frame. A dynamic handler can still avoid
the frame search while keeping an indirect call. Inspect the final
module with [optimization checks](RECEIPTS.md) to enforce a requirement.
