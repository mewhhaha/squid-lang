# Checking emitted code

Run `squid build` with `--function` to check a plain project build.
The CLI stages the unmodified ABI 8 module and checks it before copying
it to the destination. A violation or unknown result for a required
property exits 1 and leaves a previous output untouched. Use `--json`
for one machine-readable receipt, including `success`, `failures`,
and `sourceHints`. Without a requested property or limit, `--function`
reports observations without rejecting unknown properties.

Checks require Python 3 and WABT. The checker is embedded in the CLI.
Ordinary builds do not launch it. WASI, AOT, Binaryen and dependency
bundle builds are outside this command's scope. Use
`scripts/check_optimizations.py` on an existing unmodified module with
its name section intact.

The receipt is about one concrete emitted function and the
application code it directly or transitively calls, excluding the export
wrapper. Give a source name such as `run` or an exact WAT symbol such as
`'$named.run#0'` to select an instance.

## Example

From the repository root, build a loop with a state handler and enforce
its dispatch and scratch budgets.

```sh
d=docs/compiler/receipts
squid build "$d/state.sq" build/receipts/state.wasm --function run \
  --require no-indirect --max-scratch 64 --max-journal 0 --json
```

To run the same check in two steps, keep the compiler's diagnostics.

```sh
mkdir -p build/receipts
compiler-goose/build/squidc-goose build-project "$d/state.sq" build/receipts/state.wasm \
  --std-root std --prelude std/prelude.sq --report-alloc 2>build/receipts/state.log
python3 scripts/check_optimizations.py build/receipts/state.wasm --function run \
  --report build/receipts/state.log --entry "$d/state.sq" \
  --require no-indirect --max-scratch 64 --max-journal 0
```

A limit of 63 fails with `scratch limit 63 B, upper bound 64 B`.
The source hints identify state operations on lines 6 and 7. The state
cell takes 16 bytes, the frame of the effect with its two operations 32,
and the table of the scope 16. Requiring `no-scratch` also fails and identifies a
`runtime.stack` request. When only the final value matters and there
are no other consumers of the state effect, the loop can use a scalar
accumulator.

```sq
io run (n: U32): U32 =>
  let total = 7u32
  for i in 0..n:
    total := self * 3 + i
  return total
```

Recompile this version and check `--require no-scratch --require no-indirect`.
The [measured cases](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-15-evidence/receipts.json)
also include an edit that adds an array push. The path for `no-growth`
leads from `run` into `apply` and ends at the slow growth helper.

## Scope of the claims

The policy names describe structural properties of the current Squid
emitter. Use the same compiler, runtime and options when rechecking.
The checker trusts the compiler's runtime helper names and their ABI.
It is unsuitable for arbitrary Wasm, stripped modules, linked or
postprocessed artifacts, or proving a time bound.

| Option after `--require` | What the checker excludes |
| --- | --- |
| `no-indirect` | Indirect calls, including tail dispatch |
| `no-growth` | Array push/growth helper calls and explicit memory growth in the region |
| `no-owner` | Owner creation, heap allocation, shared copies and persistence helpers |
| `no-scratch` | Temporary stack requests, including possible stack-backed array payloads |
| `no-bounds` | Index address helpers and explicit unsigned index trap guards |

A possible operation counts even on a cold branch. The growth policy
therefore rejects a versioned loop with a reachable slow path, even if a
particular input fits. Owner validation and the Wasm engine's implicit
load/store traps are outside the index policy. Unclassified explicit
traps prevent a positive index receipt. Calls into opaque code lose
all unverified guarantees. The current model handles pure application
instructions, context and fork bookkeeping, and a short list of runtime
primitives. It declines other runtime helpers and unmodeled global writes.

`--max-scratch` bounds additional live bytes charged to the runtime's
temporary stack. `--max-journal` bounds additional used undo bytes.
A stack request rounds up to 16. For a checked literal array allocation,
the entire aligned payload is charged even if the runtime chooses a heap
fallback. An undo record costs its payload rounded up to 4, plus 8 for
address and size. The journal's backing reservation, stack chunk capacity,
native call stack, persistent and heap bytes are separate. A zero journal
bound permits no undo records. The model takes the larger of two
`if` arms and sums sequential charges without credit for rewind.
It can overestimate peaks across early returns and nested rollback.
`--max-payload` bounds cumulative logical payload bytes requested by
stack and literal-array allocations. A stack-backed array counts once.
A fallback to heap uses the same payload charge. Allocator headers,
owner descriptors, undo storage and reserved chunks are outside it. A dynamic size, positive charge in a loop,
recursion or an unsupported operation can produce a null bound. These
checks do not infer a general allocation-volume bound.

### Input-dependent allocation

Version 2 receipts can also give `symbolicBytes` for checked array
allocations whose lengths are unmodified i32 arguments of the selected
Wasm function. The parameter number is zero-based in the emitted signature.
Interpret the argument as unsigned. Add the constant to the sum of each
parameter times its stride, rounding each product up to its alignment.
For example, the [two-branch case](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-15-qualification/dynamic.sq)
gives `16 + align16(4 * n)`. The 16-byte fixed branch and the variable
branch are mutually exclusive. Counting both is conservative.

The checker requires an explicit unsigned length guard before shifting
the size, with a product within the runtime's capacity mask. It declines
unknown size producers, repeated charges inside loops and symbolic
parameters that would need substitution from a callee. Only numeric
bounds can satisfy an unconditional command-line limit.

### Conditional capacity

For a recognized loop carrying one owner through a conditional append,
the `capacity` remark includes an upper bound in bytes. At stride four
a loop over 2..7 with three live elements needs at most 32 bytes.
The fast branch uses the widened comparison and makes no growth requests.
If space is insufficient the original checked path can still grow.
A second push or an unrecognized helper loses the formula.

`append_bound(stride, start, end, length, capacity)` evaluates this
formula with unbounded Python integers for U32 range limits and a
30-bit byte capacity. Its `fits` result applies only to the loop entry
state supplied. It cannot certify the module-wide `no-growth` policy.
The [measured cases](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-15-qualification/README.md)
exercise reversed ranges, exact fit, insufficient capacity and overflow.

## Dependencies and diagnostics

`RegionChecks.check(wasm, function, context)` retains one generation in
memory for repeated checks. Supply compiler identity and flags in
`context`. Keys include model version, runtime growth-helper selection,
exact emitted body with its concrete names, signatures and instructions,
and recursively validated direct dependency keys. Only local structural
facts are reused. The graph is rebuilt from the current module, including
the dispatch and layout decisions already made by the compiler. This
cache does not supply facts to code generation. A cycle, 128-function
limit or 50,000-instruction limit yields unknown and leaves the previous
generation untouched. Receipt construction still pays for disassembly.

A receipt lists dependency digests, reused and recomputed bodies, and
the status and call path for each property. Operation numbers are
one-based WABT instructions within a function. `--report` includes the
compiler's module-wide decision hints with source unit, byte offset
and instance. For an explicit `--entry` the checker also resolves that
file's offsets to one-based lines and Unicode columns. It only opens the
specified source file. Other units retain byte offsets. Source hints
filter by operation and instance and can include inlined calls. The
checker never uses the log as proof or assumes an exact source mapping
for a generated instruction.
