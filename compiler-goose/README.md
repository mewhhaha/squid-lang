# The Squid compiler

This is Squid's compiler, written in Goose. It parses, type-checks, lowers to
Core, serves projects, and emits WebAssembly directly.

## Layout

- `src/` is the compiler: the parser, the checker, Core lowering, the
  direct backend (`src/direct/`), the project pipeline, the project server
  and the command line (`src/driver/`).
- `native/` contains the entry point, file and process calls, the shared
  Linux checker queue in `check_queue.c`, and the pool allocation observer.
- `tools/` has the generators for the generated modules in `src/support/`
  and `src/reuse/`, the two models they read, the build of the patched
  Goose, and the test runners.
- `tests/` has the recorded references and the laws.

## Source builds

Serial and parallel projects can reuse the embedded prelude when its
installed source matches exactly. A load that encounters diagnostics
retries with the ordinary loader. The prelude still counts toward the
project's inference budget.

For `build-project`, the compiler also embeds checked interfaces and
lowered bodies for the standard library. It compares each imported
standard source and its resolved imports with the embedded graph. If
the entire set matches, it links the embedded names and module numbers
to the current project and charges the saved work against the inference
budget. Editing a standard module or changing its import targets sends
the set through ordinary checking. Application modules, including the
entry, always go through checking. Each module is stored as one LZ4 block
and unpacked when a program imports it.

A build with one remaining module skips checker workers. Larger parallel
builds share verified modules with the workers and prioritize ready
imports by the longest chain they can unblock, using syntax node counts
to estimate the work. Wasm emission selects its workers separately.
A worker cannot add a name to the shared table: names the checker makes
up belong in `prepareFixedNames`, or the whole check starts over in one
process.

With runtime index checks, large projects also prove their array bounds
on workers, one module at a time. A proof can use what is already proven
in the modules it calls, so a module waits for those. The result is the
same for any number of workers.

For unchanged projects, the [CLI build cache](../tools/squid-cli-goose/README.md#running-from-source)
can skip the frontend entirely. Use `--no-cache` to [measure a fresh build](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-20-fresh/README.md)
with the shipped standard library and no previously compiled application.

## Building collections

A spread literal binds each input in order and constructs one destination.
The prefix seeds the chosen layout. Each later item lowers to a push or an
extend. This keeps copying, view offsets and rollback in the storage operations.

When an extend takes a nonempty scalar array literal, the direct backend can
keep the elements in Wasm locals. It evaluates them against the old state,
reserves space once, reloads the destination after growth and writes the new
length last. Direct calls and methods qualify only when their bodies forward
both operands unchanged. Nested owners and functions that can fork follow
the ordinary literal path. See the [game replays](../benchmarks/array-extend/).

A scalar U32 entry can sum one or two consecutive maps over `0u32..n`
or count the matches of a filtered comprehension with `.length`. The
checker already gives eager comprehensions a private empty owner and a
loop. The typed Core view of its backedge distinguishes an unconditional
push from a conditional push whose other arm keeps the owner. Index proofs
and exact fills require the unconditional form.

The direct backend recognizes a complete entry with one use per temporary,
including explicit push loops and resolved push forwarders. It checks every
element and predicate for total primitive dispatch, even if a count discards
the element. Views, copies, callbacks, fork, early exits and reused results
keep their original lowering. The scalar path checks the heap size class
of the original builds, using the number of matches for a filter. Small
or non-power-of-two budgets keep the stored path. `--report-alloc` lists
the destination and checks by source offset. See the
[collection benchmarks](../benchmarks/collection-fusion/).

## Scheduling scalar lets

Core lowering can move an independent definition next to its first
operand use. In this example the compiler emits `b`, then `a`, then `c`.

```squid
io chain (n: U32): U32 =>
  let a = n + 4
  let b = n * 3
  let c = a * 11
  return c - b
```

The Wasm emitter can leave `a` on the operand stack for the multiply.
The existing read count still decides whether the local can disappear.

The scheduler walks each statement list backwards after resolving names.
It moves only primitive scalar operations across independent scalar lets.
A dependency, strict `use`, rebind, call, possible trap or control-flow
boundary stops the search. Suites containing `<~` keep their batch plan.
Each search inspects at most 24 expression nodes and rotates statement IDs
in place. A failed search leaves the order unchanged. These are compiler
choices under [the language's placement rule](../docs/language/spec.md#91-let-always-new-names).

## Deferred batches

For `use x <~ expr` in an adapted block, the Core builder binds the raw
value of `expr` inside `use_batch`. It emits the adapter calls in source
order after the batch, then unpacks any patterns. This order also applies
to discarded results. A later operand can trap before an earlier `$Nothing`
exits a `do try:` block.

Worker dispatch, host `OP_BATCH` and sequential execution all evaluate the
same raw operands. An ordinary one-argument call inside an operand stays
there. The backend does not need to infer which calls are adapters.

## Build

From the repository root:

- `just build-compiler` (or `python3 scripts/build_compiler.py --release`) writes the optimized compiler,
  `compiler-goose/build/squidc-goose`, using `goosew`.
  Pen, the sibling checkouts and the tests' default path run this file.
- `just dev` (or `python3 scripts/build_compiler.py --dev`) writes a debug compiler,
  `compiler-goose/build/squidc-goose-dev`, in under a minute.
- `just build-compiler-pgo` (or `python3 scripts/build_compiler.py --pgo`) writes
  `compiler-goose/build/squidc-goose-pgo`.
  This release target needs Clang's profile runtime and matching
  `llvm-profdata`. It runs five small Squid programs through an instrumented
  compiler, then uses their execution counts to optimize the native compiler.
  The merged profile's SHA-256 is part of the compiler identity. To build
  Gdev with it, run `python3 scripts/integration/build_gdev.py
  --compiler compiler-goose/build/squidc-goose-pgo --frontend-workers 8`.

The regular builds run `compiler-goose/build.sh`, which takes `--release`,
`--output FILE` and `--cflag=FLAG`. It needs `clang` and Python 3. A rebuilt
compiler has a new identity, so dependency bundles made by the previous build
are declined as stale.

- All builds use `goosew` (`mewhhaha/goose-to-wasm`), resolved from
  `$GOOSEW_BIN`, a sibling checkout at `../goose-to-wasm/build/bin/goosew`,
  `goosew` on `PATH`, or an auto-fetched pinned release cached under
  `compiler-goose/build/goosew/`.
- Then `build.py` has `goosew` emit C and compiles it with `clang`. It
  regenerates `src/source_identity.goose`. Standard development and release
  builds reuse object files by C content, native headers, compiler digest,
  compiler flags and platform. They still refresh the embedded prelude and
  link the executable. Development builds split the C into one unit per CPU
  and compile the units side by side. `--units N` picks the count for any
  build, `--pgo` included. Release builds keep one unit, which takes longer
  to compile and lets Clang inline across the whole program. Custom `--cflag` builds use temporary objects because
  their options can reference external inputs such as a training profile.

For a local profile-guided build, use `sh compiler-goose/build.sh --pgo`.
The `--ink-root DIR` option adds seven Ink test projects to the five
standalone training programs. They run through `serve-project` with test
exports and runtime index checks. Training uses one worker so the compiler
can save all execution counts on exit. The resulting executable can use
multiple workers. Gdev stays outside the training set.

`--target-cpu CPU` passes a Clang architecture target to both builds.
Choose a CPU supported by the machine that will run the compiler. To
reproduce the local build on the Gdev benchmark's Zen 4 host, run

```bash
sh compiler-goose/build.sh --pgo --ink-root ../ink --target-cpu znver4
```

The artifact is `compiler-goose/build/squidc-goose-pgo`. For the pinned
training inputs and end-to-end timing command, see the
[Gdev build measurements](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-30-gdev-sub500/README.md).

Builds generate the adapters from the current declarations and models.
The generation stamp tracks declarations, hook signatures, tool and model
inputs, and output hashes. Edits confined to ordinary function bodies can
reuse verified adapters. The compiler fingerprint still covers the full
source. Missing or modified outputs trigger staged regeneration.
Use this command to materialize the adapters before invoking goosew directly.

```bash
python3 compiler-goose/build.py --generate-only
```

The adapter generators also read two hand-maintained models.

- `tools/dependency-wire-model.json` declares the format of dependency
  bundles: each type on the wire, its fields in wire order, and the fields
  of the Goose type that stay off the wire (`unwired`). When a Goose type
  on the wire gains or loses a field or a variant, `write_dependency_codecs.py`
  stops and names it; add it to the model.
- `tools/json-union-model.json` gives, for 15 enums, the JSON payload shape
  of each variant (bare value vs object). An enum that is not listed writes
  objects.

## Running with Goose wtime

For a scalar export, the Goose compiler and Goose wtime can run the
entire example without building the CLI. From the repository root,
with the release compiler and sibling wtime tools built, run

```sh
compiler-goose/build/squidc-goose build-project "$PWD/examples/scalar.sq" \
  compiler-goose/build/scalar.wasm --std-root "$PWD/std" --prelude "$PWD/std/prelude.sq"
../wtime/build/wtime-cli run compiler-goose/build/scalar.wasm answer i32:0
```

The result is `I32(42)`. The exported ABI wrapper takes one input word
even though the source function takes `()`. The Squid CLI normally supplies
that zero. For host-backed inputs, a caller also has to bind guest memory
and follow the invocation protocol. The [bitmap benchmark](../benchmarks/iterators/uniform.py)
shows how to do that with the Goose `wtime-aot` x64 shared library backend.

## Timing project builds

Run these from the repository root with the release compiler. Each command
starts a new process and measures session open through receipt of the full
Wasm. The first run measures compilation without disk reuse. The next two
use the same empty-then-populated directory.

```sh
cache=$(mktemp -d)
python3 scripts/integration/build_gdev.py --frontend-workers 8 --no-cache
SQUID_CACHE_DIR="$cache" python3 scripts/integration/build_gdev.py --frontend-workers 8
SQUID_CACHE_DIR="$cache" python3 scripts/integration/build_gdev.py --frontend-workers 8
```

Compare `totalCompileMs`. Check `stats.freshModules` and `stats.artifactHit`
before comparing runs. The last two Wasm files should match byte for byte.
Use `--profile` for phase counters. The [project protocol](../docs/compiler/PROJECT_PROTOCOL.md)
describes invalidation and the first edit after a hit.

For a retained edit on the bundled Drive game, run
`python3 scripts/integration/time_drive_edits.py --cycles 3`. It changes
a grille dimension in memory, undoes the edit, and checks both Wasm images
against fresh builds. Each build reports the backend path, patched operand
count, proven sites, proof reuse, retained analysis bytes, backend time
(including validation), and wall time from request through response.
The summary includes median validation time across edits and undos.
Use `--require-restored` to check strict proof reuse on every edit and undo. The script uses one frontend worker by default and stops
if the frontend cannot provide a retained literal edit. Compare binaries with
`--compiler PATH` using the same build flags and `--frontend-workers` count.

## Tests

- `just test` (or `python3 scripts/test_compiler.py`) runs the Python tooling
  tests, release build, verifiers, three reference suites, Goose CLI and host tests and the native Squid suites.
- The full gate retries up to eight recently failing guest files before the
  CLI tests, including compilation failures and unmet rejection expectations.
  Use `python3 scripts/test_compiler.py --preflight tests/std/array.sq` to
  include a specific file. Repeat the option for more files. A successful
  preflight continues through every normal check, including the full suites.
  The retry list lives in `recent-failures.json` under the timings directory.
- `python3 scripts/test_compiler.py --dev [FILES...]` builds the debug compiler
  and runs the specified `.sq` files, defaulting to `tests/std`. Use
  `squid test tests/std` and `squid test tests/lang` to run the native suites
  against the current toolchain, and `just test-cli` for CLI tests.
- The reference suites check recorded baselines and reviewed output changes:
  - `python3 compiler-goose/tools/test_fixtures.py` builds each program in
    `tests/fixtures/` and checks its exit code, Wasm and result records.
  - `python3 compiler-goose/tools/test_uniqueness.py` checks the recorded
    lowering diagnostics for `tests/uniqueness/` (`own` parameters, moves at
    last read, borrows, projections, views, and control-flow arms).
  - `python3 compiler-goose/tools/test_direct.py` runs each law of
    `tests/direct/` and requires the recorded bytes.

  After a deliberate change of behavior, `--record EXE` rewrites the first
  two from that compiler.

The retired patched C++ Goose bootstrap, its patches, and their tests are
available in [the archived compiler tree](https://github.com/mewhhaha/squid-lang/tree/9be4210ab286141b31a23e4e6b2f4cf147efcc4b/compiler-goose).

## Opt-in optimization checks

From the repository root, run
`uv run --no-project compiler-goose/tools/validation/check.py` to validate
six integer and SIMD rewrites against their emitted Wasm. This uses
WABT, Node and the pinned Z3 dependency in the script.

Use [emitted-code receipts](../docs/compiler/RECEIPTS.md) to enforce a
scratch or journal budget and check dispatch, growth and index guards.
The [measurements and reproduction commands](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-15-evidence/README.md)
include fresh and retained builds, negative tests and instrumented runs.

## Checking published types

`build/squidc-goose check-exports FILE...` checks public value signatures from
source declarations. Add `--all` before the file paths to check
every module-level value. Each file produces a JSON summary with the number of
checked declarations and missing signatures. A missing signature exits with
status 1. Run the normal project build to check bodies and imported types.

## Measuring retained project memory

Run the same sequence against two release compilers with `--compiler PATH`.
The default workload adds and removes a callee to force fresh emission.
`--nested-types` rechecks 160 calls returning nested records and tuples
with callbacks. This exercises opening and closing inferred effects.
`--json-asset` reorders two meshes in a catalog with 4,096 metadata records.
The metadata stresses the asset reader while keeping generated code small.
Drive can change a float literal, replace an operator or add a helper.

```sh
python3 scripts/integration/measure_project_memory.py --cycles 100
python3 scripts/integration/measure_project_memory.py --nested-types --cycles 10
python3 scripts/integration/measure_project_memory.py --json-asset --cycles 10
python3 scripts/integration/measure_project_memory.py --drive literal --frontend-workers 4
python3 scripts/integration/measure_project_memory.py --drive operator --frontend-workers 4
python3 scripts/integration/measure_project_memory.py --drive helper --frontend-workers 4
```

Each cycle builds unchanged, edits and undoes the edit. The driver checks
every Wasm digest against the corresponding clean build. It reports elapsed
time through the complete reply with profiling off, module counts and
the selected backend path. On Linux it also samples coordinator RSS,
anonymous RSS and peak RSS in KiB. These exclude child processes. Compare
the same point after each undo, allowing for allocator warmup.

The native Goose runtime can retain captured local functions until process
exit, independently of the compiler's pools. In recursive walks, pass the
shared traversal state explicitly to a module-level function. This keeps
the state local to one invocation even on a long-running project server.

## Finding a pooled owner that is not released

The `memory` field of a compilation record counts the compiler's pooled
owners; `live_bytes` must be 0. When it is not, build with debug
information (`sh compiler-goose/build.sh --cflag=-g`) and trace the pool
events under gdb: break on `event` in native/allocation_observer.c, sum
allocated minus freed bytes for each `owner` after
`squid_allocation_observer_mark`, and match the owner that keeps bytes
against the `base` of each `gs_rhdr` field of `gs_globals_main`. The field
name is the pool; the callers of its allocations name the site.
