# Squid compiler experiments, 15 December 2026

[Tracker #85](https://github.com/mewhhaha/squid-lang/issues/85) covers a larger research program.
The compiler changes here address specific cases. The five experiments below
are separate from the optimizations enabled in the compiler.

## What changed in the compiler

Compared with `808e4d0c`, `a4d991a9` removed **258** of
11,401 unsigned compare-and-trap sequences (2.26%) in the single-worker
Gdev build. The module shrank from
7,285,679 to 7,283,403 bytes. Both builds had 924 indirect calls. These
counts describe emitted code. Some comparisons enforce other invariants.
The first Pen hardware frame (640×480 PNG) and its trace matched byte for
byte. This check covers one frame only.

Three alternating eight-worker fresh build pairs gave median wall times
of 1,976 and 1,954 ms. The ranges overlapped (1,841–2,365 and 1,654–2,281 ms)
and median retired user instructions rose 0.31% (21.711 to 21.777 billion).
There is no clear build speedup. Parallel builds produced multiple Wasm
hashes on both revisions. The frame and static comparisons use the
single-worker builds. [Integration data](integration.json) includes the
input digest, compiler hashes, all six builds and the retained edit logs.

The second workload, `squid-1brc` at `cab0b32`, produced byte-identical
66,702-byte Wasm (SHA-256 `22924b34627ef0b50d8b8aa46a3d7ba70945a17f39c7ae1edaf728bf1e2eeb54`)
using the project's stack, heap and transport limits of 4, 16 and 32 MiB.
The x64 AOT executable matched its Python reference at one and 16 threads
on one million rows with 413 and 10,000 stations.

| Paired test | Baseline µs | Candidate µs | Wasm change |
| --- | ---: | ---: | --- |
| #87 Guarded read inside a helper | 20.77 | 15.59 | 1 fewer trap, −9 bytes |
| #89 16 borrowed singleton callback arguments | 0.339 | 0.277 | 16 indirect calls to 0, +147 bytes |
| #86 Loop calling a recursive scalar helper | 119.53 | 117.69 | 1 fewer trap, −33 bytes |

The guard ranges overlap. The recursive case shows little timing change.
The callback case has the clearest separation. Its size cost matters if
the helper is called many times. The three tests exercise local length
facts, call-site specialization and bounded storage summaries respectively.
The storage walk admits a subset of monomorphic Core, with conservative
fallback for possible resizing. It does not infer general escape or
resource contracts.

For #97, `--report-alloc` exposes lowering attempts and their reasons.
Use the final module to count checks, as speculative attempts can repeat.
For #93, the CLI suite executes all 256 selector byte values across 16 masks against a scalar
reference, including wrapping arithmetic. This validates a specific family
of integer SIMD rewrites.

## Five experiments

These are source controls, instrumented executions and an offline analysis.
Their timing differences include every change in the generated code. They
are estimates of opportunities for compiler work. Both original
and instrumented modules were checked against independent numeric results.
See [timing samples](results.json), [executed operations](counts.json)
and [callback analysis and edits](knowledge.json).

### #88 Keep target knowledge separate from dispatch

The offline scan follows a closed private Wasm table through one wrapper
to its arithmetic body. It recognizes only local operations, constants,
addition and multiplication with simple blocks. It accepted every target
at 9, 16 and 32 members. Replacing the last body with a division by an
argument invalidated the all-arithmetic property in every set, with one
indirect call site throughout. This is feasible for these closed tables.
Open tables, captures and arbitrary control flow remain untested.

| Targets | One array µs | Groups of up to eight µs | Wasm bytes, one → grouped |
| ---: | ---: | ---: | ---: |
| 9 | 159.28 | 75.61 | 5,762 → 6,087 |
| 16 | 277.25 | 121.65 | 6,397 → 6,914 |
| 32 | 549.34 | 226.78 | 7,885 → 9,187 |

Grouping preserves application order and replaces the indirect call with
known dispatch. The ungrouped eight-member control already has zero indirect
calls. Grouping adds 5.6–16.5% to total module size and changes loop structure.
Keep the dispatch limit until a real workload justifies the size cost.

### #90 Statically known effect provider

A lexical provider performing 32,768 steps executed 65,536 indirect calls
and took 212.21 µs. A direct call to the same non-inlined step executed zero
and took 14.23 µs. The direct loop also bypasses effect setup and lookup.
No explicit `@effect.provider` use turned up in the local Gdev source or
Ink Squid files. Defer general handler lowering until an application needs it.

### #91 Relationships between a loop index and a length

For a nonempty array of length L, iterating i below L − 1 proves
i + 1 < L without wrapping. The offset loop executed 32,767 checks at
L = 32,768 (20.35 µs). Shifting the induction variable to 1..L removed
those checks (6.32 µs) and also enabled different loop lowering, including
SIMD. The measured difference cannot be attributed solely to the checks.

Of 11,143 remaining Gdev compare-and-trap sequences, 1,097 immediately
follow a positive constant addition to the checked local, 451 of them +1.
These are candidates for analysis, with no evidence yet that their bounds
are provable. Start with guarded, nonwrapping offsets on stable owners.

### #95 Spare capacity across a conditional helper

The helper appends on even iterations only. Each invocation appends at
most once, so after i iterations the live length is at most i. Reserving
n slots therefore suffices for n iterations when the allocation succeeds.

| 32,768 iterations | µs | Capacity branches executed | Growth calls |
| --- | ---: | ---: | ---: |
| Grow as needed | 230.33 | 16,384 | 13 |
| Reserve n | 224.28 | 16,384 | 0 |
| Reserve n and inline helper | 34.90 | 16,384 | 0 |
| Fixed destination with explicit live length | 19.01 | 0 | 0 |

Inlining delivered the largest measured change even though every capacity
branch remained. The fixed version also changes initialization and storage.
Prioritize helper overhead before a general capacity solver. Gdev has 2,472
direct calls to the push routine and 679 instances of the measured inline
capacity-branch pattern. Their runtime frequency is unknown.

### #96 Reuse after edits

Two candidate lighting edits in Gdev took 50 and 79 ms retained versus
6,121 and 5,391 ms fresh. Each retained edit reused 338 of 339 modules and
lowered six bodies versus 9,932 fresh. The baseline reused the same counts.
Both compilers passed the invalid edit, recovery and revert comparisons
against their own fresh outputs. The sessions ran under varying host load.

A smaller callback sequence found a specific optimization loss. Both fresh
and retained builds executed correctly at every step (143, 144, 145, 143).
Redirecting the first callback kept zero indirect calls. Mixing two targets
gave one. On reverting to the original source, the retained build emitted
**16 indirect calls** while fresh emitted **zero**. A trace showed three
lambda-set analysis runs across four retained builds. The replay path
conservatively skips singleton facts. Investigate dependency-checked reuse
for this case before adding a broader cache.

## Reproduction

Run from the repository root with a saved release compiler from `808e4d0c`,
the candidate release compiler, Python 3, WABT and Node with
`process.threadCpuUsage`. The measurements used Node 24.19.0 on a Ryzen 7
7800X3D under competing load. V8 ran with `--no-liftoff`. Each module got
one warmup and nine alternating-order rounds. Times are median thread CPU
microseconds per exported invocation including finish. Each sample batches
multiple calls. The JSON gives input sizes, batches, checksums, module bytes,
whole-module instruction counts and raw samples. The timing harness checks
0, 1, 2, 7, 255 and the timed input. The separate counter run checks all
lengths 0 through 255 and 32,768 on temporary instrumented copies. Its WAT
patterns and growth function index are specific to this compiler.

```sh
d=benchmarks/evidence/measurements/2026-12-15-compiler
python3 "$d/probe.py" --baseline "$BASELINE" > results.json
python3 "$d/knowledge.py" > knowledge.json
python3 "$d/count.py" > counts.json
```

The integration inputs were the local Gdev (`1199a92`), Ink (`d8d436e`)
and Pen (`5b4a771`) checkouts, including local changes. Git revisions alone
cannot reproduce these exact inputs. The hardware run used the sibling
wtime AOT tool (`6946bfe6`) and NVIDIA Vulkan driver. For a comparable run,
use the existing integration runners on the same inputs for both binaries.
The fresh instruction comparison requires Linux x86-64 perf counters.

```sh
out=$(mktemp -d)
candidate=compiler-goose/build/squidc-goose
export PEN_WTIME_AOT_BIN="$PWD/../wtime/tools/wtime-aot/target/release/wtime-aot"
for name in old new; do
  if [ "$name" = old ]; then bin=$BASELINE; label=base; else bin=$candidate; label=new; fi
  python3 scripts/integration/build_gdev.py --frontend-workers 1 --no-cache \
    --timeout-ms 120000 --compiler "$bin" "$out/$name"
  wasm=$(find "$out/$name" -name main.wasm)
  python3 scripts/integration/run_pen.py --launch --hardware --output "$out/$name-pen" \
    --compiled-main "$wasm" --expected-wasm-sha256 "$(sha256sum "$wasm" | cut -d' ' -f1)"
  python3 scripts/integration/time_gdev_edits.py --compiler "$bin" --frontend-workers 1 \
    --repetitions 2 > "$out/gdev-$label.jsonl"
done
PYTHONPATH=. python3 benchmarks/evidence/measurements/2026-12-13-gdev-methods/instructions.py \
  "$BASELINE" "$candidate" --pairs 3 > "$out/pairs.jsonl"
python3 "$d/integration.py" "$out" > integration.json
```
