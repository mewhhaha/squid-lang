# Goose direct Wasm comparison

Run translated LangArena kernels against the sibling Goose compiler's direct
Wasm backend. Both artifacts execute in the same Node/V8, checking every
checksum. All seven adapted cases are attempted: six original-numeric pairs, an
explicit Mandelbrot F32 control, and the unchanged recursive merge-sort and
quicksort ports. Original F64 Mandelbrot and the other 43 catalog tasks remain
outside paired coverage. The custom eight-lane `Hash::SHA256` task is not
cryptographic SHA-256.

## November 30, 2026 runtime

Squid source `affe8601` and the local Goose `v2026.4-12` direct compiler ran
the same inputs in Node 24.12.0 / V8 on logical CPU 6. Each case used one
checked warmup process and six timed pairs with alternating order. The
table gives median time inside the guest clocks on the bounded profile.
The raw data also includes the official test inputs and their timings.
Every paired run checked the expected checksum and revision.

| Workload | Squid (ms) | Goose (ms) | Squid / Goose |
| --- | ---: | ---: | ---: |
| `fannkuch` | 10.18 | 21.21 | 0.480× |
| `crc32` | 112.20 | 81.33 | **1.380×** |
| `custom_hash` | 50.76 | 125.49 | 0.405× |
| `sieve` | 54.63 | 77.78 | 0.702× |
| `sort_merge` (expanded Goose memory) | 129.71 | 433.27 | 0.299× |
| `sort_quick` | 78.22 | 164.62 | 0.475× |
| `mandelbrot_f32` | 31.30 | 31.32 | 0.999× |

Goose merge sort hit its activation-stack limit with the default
256-page memory maximum on both profiles. The paired row uses
`--maximum-pages 4096` in the Goose build and default storage in Squid.
On the official test inputs, Squid also trailed on the F32 Mandelbrot
control, 0.312 ms vs 0.259 ms. The bounded Mandelbrot run was effectively
tied. [Raw outputs, build commands, hashes, and samples](../evidence/measurements/2026-11-30-goose-direct-wasm/results.json).

For this runtime rerun, build the Squid ports with `squidc-goose build`
using `--prelude std/prelude.sq --std-root std`. Build the matching Goose
ports with its `scripts/goose_wasm.py build --backend direct -O2 --no-cache`
and set `--goose` and `--stdlib` to the pinned binary and library. The
F32 Goose control is in `ports/mandelbrot_f32.goose`. Use the JSON
`input` object for each profile with `runtime.ts`.

```sh
taskset -c 6 node --experimental-transform-types benchmarks/goose/runtime.ts \
  squid /path/to/sieve-squid.wasm \
  '{"parameters":[1000],"iterations":3,"warmups":1,"expected":4660,"revision":0}'
```

For Goose, pass `goose`, its Wasm artifact, and the same input JSON.
Append `--goose-runner /absolute/path/to/goose-to-wasm/scripts/run_wasm.mjs`.

## November 4 historical compiler and runtime comparison

[Array engines and local encoding](results/2026-11-04-array-engines.md) records
fresh all-seven runtime and cold-build comparisons. Creation receipts, guarded
SIMD lanes and strided reduction improve merge/custom hash/Sieve another
**1.19/7.00/1.16x** against the preceding compiler. Local-index ordering shrinks
Main; the regressing wide-record prototype was removed.

[Preceding array-loop hills, 2026-11-04](results/2026-11-04-sort-hills.md)
records the sort/Sieve gains, custom-hash regression, newer Goose reference and
Main control. The [preceding checkpoint](results/2026-11-04-shared-hills.md)
records the CRC transform and allocation repairs.
[Recursive sort support](results/2026-11-04-recursive-calls.md) records the
seven supported adapted pairs. The
[expanded survey, 2026-11-03](results/2026-11-03-expanded.md) retains earlier
failed builds and diagnostic source controls. The
[fixed-span checkpoint](results/2026-11-03-fixed-spans.md) and
[original baseline](results/2026-11-03.md) retain preceding results. With
Matplotlib installed, `python3 benchmarks/goose/charts.py` regenerates the
README's SVG charts from pinned evidence without running benchmarks.

```sh
python3 benchmarks/goose/compare.py \
  --node /path/to/node-v24.22.1 \
  --output build/bench/goose-comparison
```

The historical driver expects a Zig-era `squidc` installation with its
`compiler-identity.bin`, plus the matching Goose compiler and adjacent
`stdlib`. Use `--squidc`, `--goose-root`, `--goose`, `--node` and `--deno`
to select those installations. Each output directory must be new or empty.
Reference scripts, catalogs and ports are frozen before measurement. Use
`--goose-revision REV` to read them from a Git revision matching the installed
binary while another checkout is under active development. The binary, reference
revision and current checkout are fingerprinted separately.

Defaults: five fresh builds per case/backend for each of cold source and a
revision edit; one process warmup and five measured runtime samples; official
`test` and explicitly bounded runtime profiles. All children have a hard
30-second cap. A failing runtime cell is stopped after its first failure, while
other cells finish. Failed/timed-out cells never receive a performance score.
Use `--cases sort_merge sort_quick` (or other selected cases) for a smaller
survey. Build diagnostics are retained as structured data, not missing or zero
timings.

Use `--profiles run` to request unchanged official production iteration counts.
The first production pilot hit the cap on all three Squid programs. That evidence
is retained separately; bounded results do not replace it.

| Bounded case   | Production problem size | Measured iterations | Kernel warmups |
| -------------- | ----------------------: | ------------------: | -------------: |
| Fannkuch       |                   n = 8 |                   8 |              2 |
| CRC32          |         1,000,000 bytes |                   4 |              1 |
| Custom hash    |         1,000,000 bytes |                  64 |             13 |
| Sieve          |         limit 3,000,000 |                   4 |              1 |
| Merge sort     |        400,000 elements |                   4 |              1 |
| Quicksort      |        400,000 elements |                   4 |              1 |
| Mandelbrot F32 |               400 × 400 |                   4 |              1 |

Only the repetition counts change. The kernels, production input sizes, fixed
buffer capacities and cumulative checksum state across warmup remain intact.
`reference.py` independently checks official small and production checksums,
then generates bounded expectations. CRC uses Python's zlib; the other oracles
use independent implementations. Run it separately with:

```sh
python3 benchmarks/goose/reference.py
```

Cold compilation measures complete fresh driver process wall time with artifact
caches disabled; OS and installed-library caches remain warm. Squid uses the
optimized codegen tier, with compilation profiling disabled. Pass
`--profile-backend` only for a diagnostic run; allocation counting and detailed
clocks change compile costs. Goose uses
`--backend direct
-O2 --no-cache --offline`. Driver/native phase measurements
are retained separately. The revision edit changes an observable export/exit
value from 0 to 1 and must change the Wasm bytes while preserving the kernel
checksum. It also uses a fresh uncached process; this does not measure
retained-session edits.

Runtime clocks surround the guest's measured loop. Preparation, kernel warmup,
engine compilation, instantiation, output and checksum validation stay outside.
There are no host calls per element. Squid crosses its Array U32 capability ABI
twice for the clock; Goose crosses two scalar imports. The measured Squid region
includes the start reply and stop request packet costs. These are translated
program comparisons including their ABI costs, not isolated instruction tests.
Both processes parse the common TypeScript host; process wall is not the
standalone Goose runner's startup score. Engine compile/instantiate and entry
times have separate fields. V8 is the only engine measured here.

Squid uses nonnegative U32 indices and wrapping checksum arithmetic instead of
Goose's wider scalar plumbing. Hash inputs retain identical byte values, but use
U32 elements instead of Goose's U8 elements. Owner metadata, checks and language
ABI also differ. Sieve flags and retained Mandelbrot bytes also use U32 versus
U8. Both Mandelbrot sources explicitly use F32, with per-operation rounding
checked by the independent oracle; the original F64 result differs. Sorting
ports accept only the official 100,000/400,000 sizes, where their exact integer
RNG conversion matches every Goose F64 RNG state. They preserve the recursive
algorithms. No algorithm shortcut removes unused digest lanes: all eight lanes
and the complete 32-byte digest remain in both sources. These differences must
accompany runtime and output-size comparisons. The tiny source fixtures do not
establish Gdev performance or large-source compiler throughput.

Builds finish before runtime measurements. Runtime samples pair both backends
with seeded shuffled order. Reports include individual observations, median,
MAD, quartiles, sizes and paired ratios. Ratios require at least five valid
pairs and median kernel regions of at least 10ms in both programs. Small-input
rows are correctness evidence only. Measurements run on a shared host; inspect
dispersion before interpreting close results.

The runner freezes both installed compiler binaries, Goose's standard library,
reference scripts/catalog/ports and original JavaScript runtime. It records
compiler SHA-256, source/host/std hashes, tool versions, CPU affinity and
checkout state. An installed binary is not assumed to match a dirty checkout.
Inputs are checked again at completion. Only private staged sources are edited.
Sibling source and generated outputs are untouched.

Outputs:

- `report.json`: full raw observations, driver profiles, commands and logs.
- `summary.json`: portable evidence with timing observations and fingerprints.
- `report.md`: readable tables and coverage/failure notes.
- `frozen/`, `sources/`, `builds/`, `qualification/`, `runtime/`: exact local
  artifacts and per-child command/stdout/stderr evidence.

The ports preserve the upstream MIT attribution in
[ports/LICENSE](ports/LICENSE). The original F64 workload is not replaced by the
separately labelled F32 control.

Independent checksum and precision regression tests:

```sh
python3 -m unittest discover -s benchmarks/goose -p test_reference.py
```
