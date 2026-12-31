# Squid Four experiments

See the [three-operation evaluator](../../compiler-four) and [issue #333](https://github.com/mewhhaha/squid-lang/issues/333).
The central experiment compiles unchanged Squid through the Goose
[three-operation backend](../../compiler-four#compiling-unchanged-squid).
The earlier ports exercise the reference evaluator and manually chosen
rewrites. They answer different questions.

## Release builds

Run from the Squid repository root with Bash, Python 3.12+, Node 24, WABT,
the normal Squid build dependencies and a clean sibling Squid-TS checkout
at `8cee18e8d076d29192b02a1127c56c181f09da34`. Use a fresh directory
outside both trees. The archived compiler and deletion controls need the
same Goose and Clang versions. The small probes can run without the
projects, TypeScript-Go or the AOT toolchain.

```sh
B=$PWD/benchmarks/squid-four
TS=$(realpath ../squid-ts)
OUT=$(mktemp -d)
BASE=1aaab7528e80483ed9e837a59d35a21fa9e194f4
EARLY=7a1e4d7051a9667f8d077b4e77ec71cd13d46e1c
REBUILT=b389195cf48b47709733fc4065033ffb8bc6b5d2
BIN=compiler-goose/build/squidc-goose
for dir in base early; do
    mkdir "$OUT/$dir"
done
git archive "$BASE" | tar -xf - -C "$OUT/base"
git archive "$EARLY" | tar -xf - -C "$OUT/early"
python3 "$B/ablate.py" "$OUT/no-collections" collections
python3 "$B/ablate.py" "$OUT/no-cases" cases
python3 "$B/ablate.py" "$OUT/both" collections cases
python3 "$B/ablate.py" "$OUT/no-unroll" unroll
python3 "$B/ablate.py" "$OUT/trim" --revision "$REBUILT" unroll cases graph
python3 "$B/ablate.py" "$OUT/bodies" --revision "$REBUILT" regions
python3 "$B/ablate.py" "$OUT/regions" --revision "$REBUILT" bodies
for dir in base early no-collections no-cases both no-unroll trim bodies regions; do
    (cd "$OUT/$dir" && python3 scripts/build_compiler.py --release --stage-timeout 5300 --total-timeout 6000)
done
python3 scripts/build_compiler.py --release --stage-timeout 5300 --total-timeout 6000
just test
MAIN="$OUT/base/$BIN"
FOUR="$OUT/early/$BIN"
NEW="$PWD/$BIN"
CUT="$OUT/no-collections/$BIN"
CASES="$OUT/no-cases/$BIN"
BOTH="$OUT/both/$BIN"
UNROLL="$OUT/no-unroll/$BIN"
TRIM="$OUT/trim/$BIN"
BODIES="$OUT/bodies/$BIN"
REGIONS="$OUT/regions/$BIN"
python3 "$B/footprint.py" "$OUT/base" "$PWD" "$OUT"/{early,no-collections,no-cases,both,no-unroll,trim,bodies,regions} > "$OUT/footprint.jsonl"
```

| Tag | Compiler | Input |
| --- | --- | --- |
| `stock` | Base | Original |
| `bare` | Current, experiment off | Original |
| `bodies` | Current, only complete function plans enabled | Original |
| `regions` | Current, only region plans enabled | Original |
| `rebuild` | Current, `--squid-three` | Original |
| `literal` | Current, `--squid-three-bits` | Original |
| `trim` | Current with the selected passes deleted, experiment off | Original |
| `substitute` | Same deletion build, `--squid-three` | Original |
| `off` | Early experiment, flag off | Original |
| `four` | Early experiment, `--squid-four` | Original |
| `three` | Early experiment, `--squid-four` | Generated scanner, parser and binder |
| `full` | Early experiment, `--squid-four` | Generated buffered scanner, parser, binder and predicates |

Compare `rebuild` with `bare` to isolate the graph within one compiler.
In two separate builds, remove the region entry point to measure only
complete functions and remove the function entry point to measure only
regions. Both build the full Boolean equations. The `literal` control
emits the cases over bits. This measures the cost of giving up the packed
instructions, with the usual Squid drivers and fallback still present.
Compare `substitute` with `trim` to ask whether the graph helps after
deletion. Both trimmed configurations can use general lowering. Successful
compilation in both is evidence that the old shortcuts were optional.
Their line count cannot then be credited to the graph.

The combined cut removes the unrollers, the jump-table pass, selected
branchless return, logical, halving search and byte scan specializations
and the dedicated collection reducer emitter. It keeps the resource proof,
ordinary control flow and storage. The cuts also affect floating-point
and vector cases outside this graph's supported inputs. These are separate
experiments in disposable directories. The normal branch retains those
paths and corrects a parallel assignment error in the original unroller.

## Tests on checked Core

```sh
for suite in std lang; do
    for compiler in "$NEW" "$BODIES" "$REGIONS" "$TRIM"; do
        SQUIDC_BIN="$compiler" build/squid test "tests/$suite" --squid-three
    done
    SQUIDC_BIN="$NEW" build/squid test "tests/$suite" --squid-three-bits --jobs 1
    SQUIDC_BIN="$TRIM" build/squid test "tests/$suite"
done
python3 "$B/words.py" --compiler "$NEW" > "$OUT/words.jsonl"
python3 "$B/strict.py" "$TS" --compiler "$NEW" > "$OUT/strict.jsonl"
python3 "$B/predicates.py" "$TS" "$OUT/primitive-predicates" --compiler "$MAIN" --rebuilt "$NEW"
node "$B/predicates.mjs" "$OUT/primitive-predicates" > "$OUT/primitive-predicates/check.jsonl"
python3 "$B/validate.py" "$OUT/primitive-predicates" > "$OUT/primitive-predicates/proofs.jsonl"
node "$B/predicates.mjs" "$OUT/primitive-predicates" "$TS/lib" > "$OUT/primitive-predicates/time.jsonl"
python3 "$B/lookup.py" "$TS" "$OUT/lookup" --main "$MAIN" --rebuilt "$NEW"
python3 "$B/kernels.py" "$TS" "$OUT/kernels" --main "$MAIN" --rebuilt "$NEW" --trim "$TRIM" --no-unroll "$UNROLL"
for part in lookup kernels; do
    for action in check time; do
        node "$B/$part.mjs" "$action" "$TS/lib" "$OUT/$part" > "$OUT/$part/$action.jsonl"
    done
done
```

`words.py` checks 320 generated expressions over eight integer types
against a BigInt interpreter. Each function receives 775 boundary and
pseudorandom inputs. The stock emitter here is the current compiler with
graphs off. `strict.py` tries each client entry with fallback disabled.
Only an explicit refusal counts as unsupported. Crashes, invalid Wasm and
unrelated errors fail the check.

The strict predicate builds import the existing functions. The single
line lookup probes use the original client methods. The shuffled benchmark
uses an ordinary array driver with a separate non-inlined lookup worker.
`collect.sq` is a smaller scanner written in Squid. The `upstream`
collector calls the client's actual scanner. All use ABI 8. The recurrence
checks retain the original compiler's swap failure as a negative control
and omit that function from timing. Use `ns_per_call` for kernels because
batch sizes vary. A collector call here is one sweep of all 108 files.

## Evaluator and generated targets

```sh
mkdir "$OUT/core"
python3 "$B/graph_checks.py" > "$OUT/core/graphs.jsonl"
python3 "$B/graph_checks.py" --lib "$TS/lib" > "$OUT/core/lib.jsonl"
python3 "$B/scanner.py" "$TS" "$OUT/scanner" --compiler "$MAIN"
node "$B/scanner.mjs" check "$TS/lib" "$OUT/scanner" > "$OUT/scanner/check.jsonl"
python3 "$B/heap_meter.py" "$OUT"/scanner/{stock,words,bytes,three,two,bits,buffered,streaming}.wasm
node "$B/scanner.mjs" heap "$TS/lib" "$OUT/scanner" > "$OUT/scanner/heap.jsonl"
node "$B/scanner.mjs" time "$TS/lib" "$OUT/scanner" > "$OUT/scanner/time.jsonl"
python3 "$B/predicates.py" "$TS" "$OUT/predicates" --compiler "$MAIN"
node "$B/predicates.mjs" "$OUT/predicates" > "$OUT/predicates/check.jsonl"
node "$B/predicates.mjs" "$OUT/predicates" "$TS/lib" > "$OUT/predicates/time.jsonl"
python3 "$B/validate.py" "$OUT/predicates" > "$OUT/predicates/proofs.jsonl"
```

The scanner guests use the same array ABI. The count control reads the
length of the stock array. The erasure check builds each payload and the negative control
in separate modules for seven targets. The benchmark includes invocation and result consumption.
The predicate comparison packs each group into one bit per predicate. The
optional validator checks those forward-only scalar Wasm bodies, including
one level of direct scalar helpers, within its instruction set and node bound. It does not cover the ABI,
scanner, parser, binder or compiler.

## Squid-TS variants

```sh
python3 "$B/ports.py" "$TS" "$OUT/clients"
cp "$OUT/clients/ports.json" "$OUT/ports.json"
```

The driver verifies the source revision and hashes, then works on disposable
copies. All changes to the client are generated as ordinary Squid. Keep these
distinct from the automatic compiler experiment on the unchanged client.

| Variant | Manual substitutions |
| --- | --- |
| stock | None |
| slice | Parser diagnostic insertion, index relocation and modifier checks, binder probing and candidate tests |
| bytes | Slice and scalar line starts with delayed bytes |
| words | Slice and scalar line starts with delayed comparisons |
| three | Slice and scalar line starts expanded to pair, case and past before emitting bounded Squid |
| three-lines | Just the three-operation scanner |
| three-slice | Just the three-operation parser and binder |
| streaming | Slice and vector line starts carrying the previous block |
| buffered | Slice and vector line starts using shifted reads of resident text |
| full | Buffered plus separate word bodies for all 39 extracted predicates |

The evaluator defaults to three operations. In these tables `three` means
the **manual port through that evaluator's instruction set**. The build
label `four` is the compiler flag on unmodified sources. It never selects
the four-form reference evaluator.

The scanner replaces only construction of line starts. Later queries still
use the original index. The parser port compares each error with the retained
prefix on the first tick. Later ticks compare with the previous start because
a suppressed duplicate has the same start as the last retained error. Moving
an unclosed reference leaves an earlier index alone. The binder evaluates
an ordered sequence of masked slots, stopping at the first matching name or
empty slot. Guarded reads, current syntax handles, commit order and rollback
remain at the existing Squid boundary. These are manually chosen slices.

## Controls and measurements

Use a fresh output directory for each experiment. Run timed experiments sequentially.
Keep working copies and output directories outside the source trees.
The next commands reproduce the manual and direct comparisons on the
same shared syntax trees, errors and table lookups.

```sh
python3 "$B/collections_probe.py" "$OUT/collections" --main "$MAIN" --compiler "$FOUR" --cut "$CUT" --cases "$CASES"
node "$B/collections_probe.mjs" "$OUT/collections" > "$OUT/collections/time.jsonl"
compare="stock four slice buffered three full"
observer="stock bare bodies regions rebuild trim substitute literal"
for group in slices primitive-slices; do
    tags=$compare
    if [[ $group == primitive-slices ]]; then tags=$observer; fi
    dir="$OUT/$group"
    python3 "$B/verify_slices.py" "$TS" "$dir" --main "$MAIN" --compiler "$FOUR" --tags $tags \
        --rebuilt "$NEW" --trim "$TRIM" --bodies "$BODIES" --regions "$REGIONS"
    for tag in $tags; do
        python3 "$B/heap_meter.py" "$dir/$tag"/{slice,parser,bind}.wasm
    done
    node "$B/slice.mjs" "$dir" $tags --heap > "$dir/heap.jsonl"
    node "$B/slice.mjs" "$dir" $tags --time > "$dir/time.jsonl"
done
```

`no-collections` omits the scalar collection reducer. `no-cases` omits
the backend jump-table simplifier. The third deletion control removes both passes together.
The production compiler retains both. The positive controls use the existing
filtered count and mapped sum, the new length examples and a loop over the
shape definitions in the existing known-cases suite. The footprint uses the build's
generated-source manifest, physical lines and Git additions and deletions.
Counts of generated adapters and build-local fingerprints stay separate.

`four` adds `--squid-four` with the original client. All manual variants
also enable the flag. Inventory covers all tracked Squid files via the
union of independent entry closures. Every regular entry is a checked
project build using the client's budgets. Executable test roots also
enable `--test`. The two additional observers used in the scanner and
parser experiments stay outside the inventory.

```sh
measure_four() {
    kind=$1
    dest=$2
    shift 2
    python3 "$B/measure.py" "$kind" "$OUT/clients" "$OUT/$dest" --main "$MAIN" --compiler "$FOUR" \
        --rebuilt "$NEW" --trim "$TRIM" --bodies "$BODIES" --regions "$REGIONS" --no-unroll "$UNROLL" \
        --no-collections "$CUT" --no-cases "$CASES" --both-deleted "$BOTH" "$@"
}
measure_four audit audit-main --workers 1 --tags stock off four no-collections no-cases both-deleted no-unroll
measure_four audit audit-rebuild --workers 1 --tags rebuild bare
measure_four audit audit-trim --workers 1 --tags substitute trim
for tag in bodies regions literal; do
    measure_four audit "audit-$tag" --workers 1 --tags "$tag"
done
measure_four verify primitive-verify --tags stock bare rebuild
measure_four verify trim-verify --tags stock trim substitute
measure_four verify parts-verify --tags stock bodies regions
direct="stock bare bodies regions rebuild trim substitute three full"
runners="$direct no-unroll"
measure_four cold primitive-cold --runs 12 --tags $direct
measure_four suite primitive-suite --runs 6 --tags $direct
measure_four retained primitive-retained --runs 6 --tags $direct
measure_four cold primitive-memory --sample-memory --runs 3 --tags $direct no-unroll
measure_four cold primitive-single --sample-memory --workers 1 --memusage /usr/lib/x86_64-linux-gnu/libmemusage.so \
    --tags $direct no-unroll
measure_four cold literal-cold --runs 6 --tags stock rebuild literal
measure_four cold literal-single --sample-memory --workers 1 --memusage /usr/lib/x86_64-linux-gnu/libmemusage.so \
    --tags stock rebuild literal
measure_four cold cold --runs 12 --tags $compare
measure_four cold controls --runs 12 --tags stock off four no-collections no-cases both-deleted no-unroll
measure_four verify verify --tags $compare
measure_four cold memory --sample-memory --runs 3 --tags $compare off no-collections no-cases both-deleted
ports="stock four slice bytes words streaming buffered three full"
measure_four cold single --sample-memory --workers 1 --memusage /usr/lib/x86_64-linux-gnu/libmemusage.so --tags $ports
measure_four cold split --sample-memory --workers 1 --memusage /usr/lib/x86_64-linux-gnu/libmemusage.so \
    --tags stock three-lines three-slice
all_ports="$ports three-lines three-slice"
```

The audit requests allocation reports on a single worker. This allows
diagnostics from paths that would otherwise run on read-only workers.
Plans are deduplicated by definition, instance, unit and node. File
ordinals correspond to sorted source paths, so the union can count each
file once. Body and region file sets can overlap. A region can be as
small as one comparison. Surviving function classifications follow the
pruning maps. Runtime helpers, wrappers and specialized copies without
a direct plan stay separate. Counting calls into a function containing
a region gives no evidence that a specific branch ran.
`measure.py` stages copies under fixed paths so input file names, compiler
name and output directory are identical within a comparison. The staging
and copying happen outside the clock.
`cold` builds the CLI in a fresh process. `suite` builds the other 38
roots. `retained` starts a new server each round and sends a fresh build,
a repeat, whitespace, a changed literal, a change to an imported comparator
and a restoration. `verify` also compares both substantive edits with
separate new servers. These are overlays. The inputs on disk stay intact.

Elapsed times include process startup for fresh builds. Session times
start before sending each request and include return of the Wasm bytes.
Use the combined checking and lowering time when the compiler fuses the
two phases. Memory runs sample group PSS from Linux smaps separately from
timings. RSS is a high-water mark from wait4, never a sum over workers.
The optional single-worker glibc probe counts calls. Mapped virtual address
space is a reservation, so use RSS or PSS for physical memory.

## Native execution

Use the client's own AOT flags and profile-guided training. Put the release
`squid`, `wtime-aot` from `47afe32494665893ec676c0fc2d19ba48904875c` and
the system C compiler on PATH. The inputs script needs Git, Node and npm.
Use a sibling TypeScript-Go checkout at
`89d5d5b2849a0db0957065889ca58536fa6d2e4a` with its dependencies.

```sh
GO_TS=$(realpath ../typescript-go)
INPUTS="$OUT/inputs"
python3 "$TS/tools/bench_inputs.py" "$INPUTS" tiny unions channels zod rxjs preview --go "$GO_TS"
python3 "$TS/tools/bench_inputs.py" "$INPUTS"
python3 "$B/guest.py" build "$TS" "$OUT/guests" "$OUT/cold" --tags $compare --meter
python3 "$B/guest.py" build "$TS" "$OUT/guests" "$OUT/single" --tags $ports --meter
python3 "$B/guest.py" build "$TS" "$OUT/guests" "$OUT/split" --tags stock three-lines three-slice --meter
python3 "$B/guest.py" check "$TS" "$OUT/guests" "$OUT/guest-check" --tags $all_ports --meter
python3 "$B/predicate_calls.py" "$TS" "$OUT/guests" "$OUT/predicates" "$OUT/guest-check"
python3 "$B/guest.py" time "$TS" "$OUT/guests" "$OUT/runtime" --tags $compare --inputs "$INPUTS" --runs 12
python3 "$B/guest.py" time "$TS" "$OUT/guests" "$OUT/runtime-single" --tags $compare --inputs "$INPUTS" --runs 6 --single --meter
python3 "$B/guest.py" time "$TS" "$OUT/guests" "$OUT/runtime-paths" --tags $all_ports --inputs "$INPUTS" \
    --runs 22 --pss-runs 1
python3 "$B/guest.py" build "$TS" "$OUT/guests" "$OUT/primitive-cold" --tags $direct --meter
python3 "$B/guest.py" build "$TS" "$OUT/guests" "$OUT/primitive-single" --tags no-unroll --meter
python3 "$B/guest.py" check "$TS" "$OUT/guests" "$OUT/primitive-check" --tags $runners --meter
python3 "$B/predicate_calls.py" "$TS" "$OUT/guests" "$OUT/primitive-predicates" "$OUT/primitive-check" \
    --tags rebuild substitute bodies regions --inputs "$INPUTS" --graphs \
    "$OUT/audit-rebuild/rebuild-functions.json" "$OUT/audit-trim/substitute-functions.json" \
    "$OUT/audit-bodies/bodies-functions.json" "$OUT/audit-regions/regions-functions.json"
python3 "$B/guest.py" time "$TS" "$OUT/guests" "$OUT/primitive-runtime" --tags $runners --inputs "$INPUTS" --runs 12
python3 "$B/guest.py" time "$TS" "$OUT/guests" "$OUT/primitive-runtime-single" --tags $runners --inputs "$INPUTS" \
    --runs 6 --single --meter
native="stock rebuild trim substitute three full"
python3 "$B/guest.py" time "$TS" "$OUT/guests" "$OUT/extended" --tags $native --inputs "$INPUTS" \
    --projects excalidraw t3-shared t3-client-runtime t3-web t3-mobile t3-server sentry vscode \
    --runs 6 --pss-runs 1
```

The extra single-worker builds exercise the other scalar and SIMD choices.
The follow-up comparison splits the three-operation port into two disjoint
subsets after observing its runtime cost in the primary study. It uses the
same 15 projects. Each of the 11 configurations starts twice in 22 rounds.
In the summary, each `components` key gives the numerator and denominator
of a paired comparison. For example, `three/three-lines` measures what
adding the parser and binder costs with the three-operation scanner in place.
The guest builder checks Wasm hashes before reusing a matching image.
Use one guest root per experiment. Training, including profile generation,
uses a single working directory and clears the emitted files before each
invocation. The guest allocates strings containing absolute paths, so the
directory name can affect its heap figures. The check rejects different
allocation counts from guests with identical Wasm.
The client timing driver launches a fresh process for every observation.
Preflight compares the diagnostic bytes, file and input digests, configuration
and work counts within each scheduling mode. For emission, compare all files
on every run. Compare incremental and cold edits including syntax and type
errors. Keep separate fingerprints of both build-info files. The client can
retain different diagnostic cache entries after a syntax error. Its training
corpus has an additional TS2430 in threaded mode on the base version.
The extended set completes the eleven ts-rattle projects. This pin of
the client accepts the Sentry project with its own standard library, so
the preflight expects zero errors for it. It compares all diagnostics
against the baseline.

The heap probe adds counters in a separate Wasm copy at the two checked
increments of the runtime's live heap bytes. It reports allocations, growths,
total positive increments and peak live bytes. This excludes stack, transport,
host memory and allocator metadata. Use one process and one thread for the
CLI probe. The parser and binder probes dispatch locally through the guest.
Their clock covers input and output copies, execution, invocation cleanup and
a checksum of the entire answer. Run the independent comparison of complete
packets before timing. The predicate counters cover only verified, separate
function entries. Inlining can change the number of such entries.

## Separate literal comparison

The original x64 compiler refuses the 74 MB literal CLI before training.
Count this as a failed native build on the pinned toolchain. To measure
execution separately, use the bootstrap versions from wtime's pinned CI
(`goosew` v2026.6-31 and `wtime-aot` v0.18.56). Set `GOOSEW31` and
`PREVIOUS_AOT` to those executables. The on-PATH `wtime-aot` should
still be the pinned release built from the sibling checkout.

`capacity.py` works from a disposable Git archive. It measures the
original refusal and adds capacity in three steps, starting with the
module byte limit, then the instruction limit and finally the validation
work budget. It records the tool digest and result of each attempt at
profile generation. The last build retains Wasm validation, with limits
of 96 MiB, 60 million instructions and 60 million type checks. Even this
build failed to produce a profiling image here. Build all three variants
without profiles for the comparison. The subshell keeps the alternate
compiler away from the primary measurements.

```sh
python3 "$B/capacity.py" ../wtime "$OUT/capacity" "$OUT/audit-literal/literal/tsc.wasm" "$OUT/capacity.json" \
    --goosew "$GOOSEW31" --previous "$PREVIOUS_AOT"
(
    export PATH="$OUT/capacity/build:$PATH"
    alt="$OUT/probes"
    for tag in stock rebuild literal; do
        python3 "$B/guest.py" build "$TS" "$alt" "$OUT/literal-cold" --tags "$tag" --untrained --meter
    done
    python3 "$B/guest.py" check "$TS" "$alt" "$OUT/literal-check" --tags stock rebuild literal --meter
    python3 "$B/predicate_calls.py" "$TS" "$alt" "$OUT/primitive-predicates" "$OUT/literal-check" \
        --tags rebuild literal --inputs "$INPUTS" --graphs "$OUT/audit-rebuild/rebuild-functions.json" \
        "$OUT/audit-literal/literal-functions.json"
    python3 "$B/guest.py" time "$TS" "$alt" "$OUT/literal-runtime" --tags stock rebuild literal --inputs "$INPUTS" \
        --runs 6 --pss-runs 1 --single --meter
)
```

## Complete native builds and verification

`native_build.py` times the complete client build script on new copies with
empty CLI caches. Each sample includes all the test libraries, the C host,
both AOT passes, training and the standard library pack. Source generation
time is recorded separately. Check each main Wasm and library pack against
the runtime inputs. Native code can vary across training runs, even with
identical Wasm. Each measured round saves independent binaries for retesting.

```sh
python3 "$B/native_build.py" "$TS" "$OUT/native" --main "$MAIN" --compiler "$FOUR" \
    --rebuilt "$NEW" --trim "$TRIM" --guests "$OUT/guests" --tags $native --runs 6
# The original comparison suite needs the pinned Go checkout and a printer
# fallback from microsoft/TypeScript at 37bcb0e907ba5311a7f012e9d105a3fbe6da7922.
PRINTER=$(realpath ../TypeScript/tsc)
for tag in $native; do
    (cd "$OUT/native/$tag" && SQUIDC_BIN="$PWD/squidc" tools/test.sh "$GO_TS" "$PRINTER")
done
for n in 0 1 2 3 4 5; do
    python3 "$B/guest.py" time "$TS" "$OUT/native/rebuilds/$n" "$OUT/rebuild-$n" \
        --tags $native --inputs "$INPUTS" --projects tiny zod trpc-server preview rxjs typeorm playwright \
        --runs 3 --pss-runs 1
done
python3 "$B/check_results.py" "$OUT" > "$OUT/checks.json"
python3 "$B/summary.py" "$OUT" > "$OUT/summary.json"
python3 "$B/records.py" "$OUT" "$OUT/raw.tar.xz"
```

The summary combines paired rounds of the CLI and the other 38 roots for the
whole-client totals. It pairs samples by round and workload, drops warm-ups numbered
below zero and reports the median of the paired ratios. Lower is better for
elapsed time, memory and output size. Each interval uses the binomial sign
test at 95% or greater coverage for independent pairs. With fewer than six
pairs the interval is omitted. Shared hardware and successive samples can
be correlated. Totals add times and sizes and take the largest process RSS.
Ratios of per-round geometric means give projects equal weight.
The `_effects` groups pair configurations with the graph switched on and
off in the same compiler, and with the shortcuts present and removed.
For example, `substitute/trim` is the median of those paired ratios.
`independent_builds` first takes each trained image's median over repeated
rounds, then pairs images from the same build round.
The archive contains measurements and fingerprints. It excludes inputs,
programs, generated client sources, binaries and diagnostic text. Extract it
in a new directory, run `python3 "$B/check_results.py" DIRECTORY` to cross-check
the records and `python3 "$B/summary.py" DIRECTORY` to recompute the comparisons.
