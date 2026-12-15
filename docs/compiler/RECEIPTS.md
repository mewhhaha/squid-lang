# Checking emitted code

Use `scripts/check_optimizations.py` as a build step on an unmodified
Squid ABI 8 module with its name section intact. It needs Python 3 and
WABT. No checks run on an ordinary build. The tool writes one JSON receipt
to stdout. A violated **or unknown** requirement exits 1 with the first
relevant call path on stderr. A missing or ambiguous function fails the
command. The receipt is about one concrete emitted function and the
application code it directly or transitively calls, excluding the export
wrapper. Give a source name such as `run` or an exact WAT symbol such as
`'$named.run#0'` to select an instance.

## Example

From the repository root, build a loop with a state handler and enforce
its dispatch and scratch budgets.

```sh
d=benchmarks/evidence/measurements/2026-12-15-evidence
mkdir -p build/receipts
compiler-goose/build/squidc-goose build-project "$d/state.sq" build/receipts/state.wasm \
  --std-root std --prelude std/prelude.sq --report-alloc 2>build/receipts/state.log
python3 scripts/check_optimizations.py build/receipts/state.wasm --function run \
  --report build/receipts/state.log --require no-indirect --max-scratch 48
```

A limit of 47 fails. One state cell and two frames each occupy a
16-byte slot. Requiring `no-scratch` also fails and identifies a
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
The [measured cases](../../benchmarks/evidence/measurements/2026-12-15-evidence/receipts.json)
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
bound permits no undo records. Both branches and all sequential charges
are summed without credit for rewind, which is conservative across early
exits and nested rollback. A dynamic size, positive charge in a loop,
recursion or an unsupported operation can produce a null bound. These
checks do not infer a general allocation-volume bound.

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
and instance. They are advisory and may include other functions. The
checker never uses the log as proof or assumes an exact source mapping
for a generated instruction.
