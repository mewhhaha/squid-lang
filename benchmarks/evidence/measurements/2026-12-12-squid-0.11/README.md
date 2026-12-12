# Squid 0.11.1 release measurements

The [results and tables](../../../../BENCHMARK.md) compare published Linux x64
binaries on a shared AMD Ryzen 7 7800X3D, 8 cores and 16 hardware threads.
The [0.11.1 package](https://github.com/mewhhaha/squid-lang/releases/tag/v0.11.1)
comes from `3b705de3`. The [0.10.1 reference](https://github.com/mewhhaha/squid-lang/releases/tag/v0.10.1)
comes from `0283e2d7`. Both packages have the same standard library and
standalone wtime-aot. All four reports pin the same 0.11.1 compiler SHA-256.
The machine ran other applications throughout. The data include outliers.
Close finishes and single build samples are particularly sensitive to load.

## Gdev

![Elapsed times for the two releases](gdev.svg)

The [48 builds](gdev.jsonl) use the same snapshot of the sibling Gdev and
Ink checkouts as the [December 12 integration run](../2026-12-12-gdev-tables/README.md).
It contains local changes. The JSONL header and footer identify the input
by digest, including assets, bindings and the standard library. The source
and assets stay in the sibling repositories. A different digest means a
different workload.

Each of 24 pairs builds both releases, alternating which goes first.
The timer covers starting the compiler, opening the project and receiving
the complete Wasm, with eight frontend workers and a warm filesystem.
All 340 modules were fresh and all 4,252,916 source bytes were processed
without an artifact hit or syntax reuse. Two more builds in the same
session turn off the sun in `src/effects/lighting_look.sq` and undo the
change. Each checks one fresh module and reuses 339. These measurements
cover editing an open project, including the first rebuild's setup cost.
The session CPU field combines all three operations.

The chart marks medians for each version. The table in BENCHMARK.md also
shows the median of the 24 within-pair differences and the central 95%
percentile interval from 10,000 bootstrap resamples of those differences
(seed 20261212). These intervals describe variation during this run.

Parallel compilation produced multiple valid byte layouts on both releases.
The driver checks every edit and undo against outputs of independent cold
compiles of the same input. The footer records the matching sets. Every
distinct measured module passed `wasm-validate --enable-all`.

A separate [integration check](integration.json) used
`scripts/integration/build_gdev.py --frontend-workers 8 --no-cache --profile`
with the packaged compiler on the matching sibling checkouts. Both observed
0.11.1 cold Wasm variants ran via `scripts/integration/run_pen.py --launch
--hardware --compiled-main` with their expected hashes. Each produced the
same 640×480 PNG and trace as the earlier reference. The inspected frame
showed two lines of text on a dark grid. This covers one frame on an RTX
4080 SUPER with Vulkan.

The current Pen checkout invokes `wtime-aot build --cdylib`. Its frame
checks used `PEN_WTIME_AOT_BIN` from the sibling wtime checkout, recorded
by hash. The archive's wtime-aot 0.1.20 rejected that flag. Squid's own
`squid run --aot` smoke check passed with the bundled tool. All benchmark
timings above and below use the packaged compiler, with the bundled AOT
tool for Suite 1 and parallel kernels.

## Runtime comparisons

- [Suite 1](suite1/results.json) includes 16 medium programs and 93 implementations.
  After one warmup, eight rounds rotate the first implementation and reverse
  the order after each full rotation. The runner checks stdout on every invocation.
  It records the median child CPU time, the largest per-process peak RSS among
  timed rounds and a single build CPU time per implementation. Squid includes
  compiling to Wasm and native x64 AOT. The reusable host is built separately.
  The [summary](suite1/summary_overview.svg) uses the fastest Goose variant,
  the expert C++ variant and the last Rust variant where there are several.
  Ratios weight programs equally. Compiler versions are recorded in the JSON.
- [Parallel](parallel/results.json) compares both Squid tiers with native Rust
  and C++20 at 1, 4 and 8 threads. The [chart](parallel/par_macro_overview.svg)
  uses median elapsed times from nine in-process rounds after one warmup.
  Pool creation and loading are outside the timed calls. Each thread count
  and workload has equal weight. The best-tier comparison picks the faster
  median per case. The table also gives the fast tier on its own. Cold builds
  are single wall samples for all four kernels and exclude the shared host.
- [Idiomatic Wasm](idiomatic/results.json) uses the [paired programs](../../../idiomatic/README.md)
  with Deno 2.9.7 and Rust 1.99.0. The [chart](idiomatic/idiomatic_overview.svg)
  uses medians of 31 interleaved runtime samples and three fresh-process
  compilations per language and program. The size bars compare arithmetic
  means of raw Wasm sizes, with the full ranges printed underneath. Rust
  includes the sections emitted by rustc without a separate stripping step.

## Reproduction

Run from the root of a full clone. Set `OLD` and `NEW` to absolute paths
of the extracted Linux x64 package directories. Set `PROJECTS` to the
directory containing the Gdev and Ink trees. The reference toolchain is
Goose `d5ae5bb` with the archived precision patches. To populate an empty
`build/goose-port`, use the pinned builder with Clang, CMake and Ninja.

```sh
git archive e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337 compiler-goose/tools/upstream-32a4f44 | tar -x
sh compiler-goose/tools/upstream-32a4f44/build.sh
```

With the Rust 1.99.0 wasm32-unknown-unknown target, rustup proxies on
PATH, Clang 23.1.5, Deno, Python 3 and WABT installed, run the following
in a fresh results directory. CPU 5 was used for both single-core suites.

```sh
out=$(mktemp -d)
export RUSTUP_TOOLCHAIN=1.99.0 SQUIDC_BIN="$NEW/bin/squidc" WTIME_AOT_BIN="$NEW/bin/wtime-aot"
python3 benchmarks/tools/bench_gdev_releases.py "$OLD" "$NEW" --root "$PROJECTS" \
  --pairs 24 --artifacts "$out/guest" >"$out/gdev.jsonl"
for f in "$out"/guest/*.wasm; do wasm-validate --enable-all "$f"; done
taskset -c 5 benchmarks/idiomatic/run.sh --compiler "$SQUIDC_BIN" \
  --rounds 3 --samples 31 --out "$out/idiomatic"
python3 benchmarks/comparison/run_par_macro.py --rounds 9 --squidc "$SQUIDC_BIN" \
  --wtime-aot "$WTIME_AOT_BIN" --out "$out/parallel.json"
PATH="$(dirname "$(rustup which rustc)"):$PATH" taskset -c 5 \
  python3 benchmarks/goose-suite/run_suite.py --sizes medium --reps 8 --warmups 1 \
  --out "$out/suite1/results.json"
```

Regenerate all ten SVGs and the website data from the recorded measurements
with `python3 benchmarks/goose-suite/plot_charts.py` and
`python3 benchmarks/comparison/plot_readme_charts.py`.
