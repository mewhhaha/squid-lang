# Squid project survey, 21 December 2026

**Fix the Ink test command first.** From Ink's checkout, `squid test`
reported 102 failures. Supplying the runtime index policy and Pen import
directory already used by the project made all 576 tests pass. The
largest performance opportunity observed in this survey is in test
execution. Three modules contributed 64% of summed test time.

## Run Ink's tests today

From the Ink checkout with the adjacent Squid release build installed,
the verified command is

```sh
export SQUID_HOME="$(cd ../squid-lang && pwd)"
export SQUIDC_BIN="$SQUID_HOME/compiler-goose/build/squidc-goose"
"$SQUID_HOME/build/squid" test --jobs 4 --runtime-index-checks --alias "pen/=$PWD/tests/fixtures/pen" --json
```

| Ink CLI run | Modules passed | Failed | Tests passed | Assertions passed |
| --- | ---: | ---: | ---: | ---: |
| Default settings | 4 | 102 | 4 | 4 |
| Runtime checks and Pen alias | 106 | 0 | 576 | 8,894 |

The four baseline passes are intentional rejection tests. The
[first diagnostics](ink-default.csv) split into 97 missing index proofs,
one out-of-bounds diagnostic in `tests/numeric.sq` and four unresolved
imports. Runtime checks defer bounds validation to execution. Keep them
scoped to projects that request them. Ink's `pen.json` sets
`runtimeIndexChecks` and points `pen/` at `tests/fixtures/pen/`.
Its `squid.json` points at `tests/fixtures`, whose workspace exports
`./pen`. The [CLI](../../../../tools/squid-cli-goose/project.goose)
looks for a `lib` directory and otherwise uses the dependency root.

Align discovery and compiler options before diagnosing individual tests.
The [test runner](../../../../tools/squid-cli-goose/runner.goose)
defaults to walking `tests/`. It found three suites absent from Ink's
`squid.json` list, `pen-instances.sq`, `spatial_rays.sq` and
`spatial_spheres.sq`. The Pen list also includes `reflections.sq`,
which has exported probes. Two argument-handling problems were
reproducible. `squid test --inference-budget 4000000` tried to read a
file named `4000000`, and `squid test --help` attempted a test compile.

## Where iteration time goes

![Slowest individual Ink test modules](ink.svg)

The [module run](tests.csv) used four concurrent CLI processes. It sums
to 224.0 s of overlapping elapsed times. The independent single CLI
invocation with four jobs took 164.1 s. The three slow modules took
less than 0.4 s each to compile even in the instrumented build scan.
The difference warrants profiling guest execution separately from compilation.

A [case-by-case repeat](cases.csv) ran all 29 tests in the three
slowest files individually. Each invocation included compilation.

| Case | Elapsed |
| --- | ---: |
| Prepared worlds match full rebuilds | 72.8 s |
| Every corner of every slice lies inside its cascade window | 30.2 s |
| Three peers match the lockstep reference | 17.5 s |
| Two peers match the lockstep reference | 11.6 s |

Start by separating the 57 modes from the 0, 8, 256 and 2,048 body
workloads at `ink/tests/prepared-physics.sq:243`. Measure the reference
and prepared implementations independently before changing either.

## Build coverage

The [input record](inputs.json) covers all 2,678 Git-tracked `.sq`
sources in the three distinct sibling checkouts. The local
`bun-desktop` path resolves to Pen. Gdev currently has `main.blot`
and no tracked Squid entry. The 359 selected entry files include 352
[direct builds](survey.csv) and seven [Pen sessions](pen.csv). Of these,
347 emitted Wasm, four rejected as expected and eight failed. This is
a scan of source entry points, separate from the compiler's recorded
references, editor snippets and historical measurements. Library files
are compiled as imports.

| Source group | Emitted / attempted | Finding |
| --- | ---: | --- |
| Ink examples, test files and tools | 222 / 226 | All four rejections match the declared codes |
| Pen applications and tests | 7 / 7 | Required project sessions with native asset catalogs |
| Squid examples | 13 / 16 | Three emission failures |
| Squid benchmarks outside the evidence directory | 102 / 107 | Two external fixtures, two historical fragments and one type error |
| Squid website samples with entry points | 3 / 3 | All emitted |

- `examples/generic_effects.sq`, `host_capabilities.sq` and
  `host_io.sq` fail with `storage_unsupported` because the direct backend
  cannot emit `effect_reflection`. Reproduced through `squid build --no-cache`.
- `benchmarks/comparison/ink_ecs_bench.sq` reports a type mismatch with
  the current Ink library. `case-studies/gdev-seeds.sq` and
  `language/spark_routes.sq` expect Gdev sources absent from this checkout.
  The historical HTTP catalog and trie fragments have unresolved names.
  These context-dependent entries do not establish compiler regressions.
- Four benchmarks emitted with runtime index checks after the default
  proof requirement failed. They are `csv311`, `pack`, `json_serde` and
  `scan_borrowed`. The table records the successful retry.
- The separate Squid standard and language suites passed 140 and 427
  tests respectively. No graphics frame or Pen gameplay was run.

For each Pen entry, the fresh, unchanged and comment-only results were
byte-identical across seven measured sessions. Median milliseconds for
the application entries are below. Fresh includes compiler startup and
opening the project. Each following request uses the same process.

| Application | Fresh | Unchanged | Comment edit |
| --- | ---: | ---: | ---: |
| Bounce | 120.0 | 2.6 | 2.6 |
| Citadel | 347.7 | 5.3 | 7.1 |
| Showcase | 250.3 | 4.6 | 4.9 |

## Compilation hotspots

The 181 parallel Ink builds recorded [3,638 module jobs](units.csv).
Across those jobs, `math.sq` used 9.8% of worker CPU and `codec.sq`
used 6.5%. They appeared 162 and 117 times. This makes them candidates
for reuse across builds. The percentages describe this collection of
entries, with one run per entry.

In the [declaration waits](edges.csv), consumers waited for
`physics/scene.sq` in 32 builds for a summed 3.06 seconds. Workers
can wait simultaneously, so this sum overstates potential elapsed time
savings. The biggest recurring waits were character requesting
`scene.query_cast`, scene requesting `shapes.pack` and physics
requesting `scene.empty_bodies`.

A [separate experiment](physics.csv) moved `empty_bodies` earlier in
a private library copy. The next request for `clear_bodies` then blocked.
A second variant moved related storage declarations in both scene and
shapes. Every variant produced the original Wasm. Neither change
reliably reduced elapsed time. The table shows fresh median ms over
18 rounds per project, with all six possible orders evenly represented.

| Project | Baseline | Earlier empty_bodies | Earlier storage declarations |
| --- | ---: | ---: | ---: |
| Physics | 341.9 | 371.5 | 346.0 |
| Steps | 356.7 | 345.6 | 348.6 |
| Joints | 327.3 | 330.7 | 337.7 |

All six paired 95% intervals for differences of medians included zero.
Resample whole rounds 20,000 times with replacement using NumPy
`default_rng(42)`, advancing in table order. Six extra traced rounds
per project show where the waits moved. Timings on this shared Linux
Ryzen 7 3800X host varied under load. Compare variants within runs.

## Repeat the scan

Use the adjacent checkouts and binaries identified in `inputs.json`.
The source hash covers Git-tracked paths in `git ls-files -z '*.sq'`
order. Hash the concatenation of each repository-relative path, a NUL
byte, the lowercase hexadecimal SHA-256 of its bytes and a newline.
The trace executable requires the matching release objects and linker
stage log. It adds timing overhead and records declaration binding IDs.
Pen timings and the first 18 physics rounds use the uninstrumented binary.

```sh
study=benchmarks/evidence/measurements/2026-12-21-survey
out=build/survey
mkdir -p "$out"
export SQUID_HOME="$PWD" SQUIDC_BIN="$PWD/compiler-goose/build/squidc-goose"
python3 "$study/../2026-12-20-parallel/trace.py" --link "$out/trace"
taskset -c 4-11 python3 "$study/survey.py" "$out/trace" "$out"
taskset -c 4-11 python3 "$study/pen_sessions.py" "$SQUIDC_BIN" "$out/pen.csv"
taskset -c 4-11 python3 "$study/physics.py" "$SQUIDC_BIN" "$out/trace" "$out/physics.csv"
taskset -c 0-3,12-15 python3 "$study/ink_tests.py" "$out/tests.csv"
taskset -c 0-3,12-15 python3 "$study/ink_tests.py" "$out/cases.csv" --cases
build/squid test --jobs 4 --json tests/std
build/squid test --jobs 4 --json tests/lang
```
