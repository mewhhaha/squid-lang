# Squid Benchmarks

> [!NOTE]
> Historical measurements and charts include Rust comparisons. The [archived benchmark sources and runners](https://github.com/mewhhaha/squid-lang/tree/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks) preserve the original setup. New runs omit Rust.

Unless otherwise stated, Squid benchmarks ran on **AMD Ryzen 7 7800X3D (8C / 16T, Linux `x86_64`)**. Each suite gives its toolchains, input sizes, and output checks.

**[Goose bulk memory](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-20-bulk/README.md)** shows a 10.3× improvement duplicating 1 MiB with the same Wasm. [Rolling windows](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-20-rolling/queues.md) benefit from changing the standard library, with a 2.9× improvement for `group` and 1.7× for `monoid`.

**[Rolling windows and summary updates, December 20](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-20-rolling/README.md)** compares three Goose interpreter revisions and the default engine on Squid 0.17 using a Ryzen 7 3800X. The optional Linux x64 host ran 11.64× faster than early Goose and 2.50× faster than the default engine on this test file.

**[Generic iterator specialization, December 16](benchmarks/iterators/README.md)** compares array and view pipelines with user-defined generic functions and direct loops on native Wtime and V8.

**[SIMD code generation and Gdev worker transfers, December 15](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-15-simd/README.md)** covers the billion-row workload on three Wtime backends. Goose x64 used 9.8% less CPU time, and both Rust backends stayed within 1% of baseline. The report separates wall time from aggregate CPU time on the shared machine.

**[Squid 0.15.0 concurrency & cold builds, December 14](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-14-squid-0.15-concurrency/README.md)** compare `0.14.0` (`1186aeb3`) and `0.15.0` (`8d3b3d16`, plus optional Clang IR PGO + `znver4`) across default `auto`, 12-worker, and 8-worker source builds, end-to-end `wtime-aot` x64 builds (**624 ms** total: **386 ms** Squid → Wasm + **235 ms** `wtime-aot`), and `w=1..16` scaling on Gdev (`339` modules, `4.20 MB` source), alongside `16/16` byte-identical Suite 1 Wasm and live Vulkan first-frame checks.

**[Squid 0.13.0 cold builds, December 14](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-14-gdev-subsecond/README.md)** compare `0.11.1`, `0.12.1` (`44ff69a8`), and `0.13.0` (`a2e0bdb5`) across 8-worker source builds, verified-library builds, end-to-end `wtime-aot` x64 builds, and 1-worker builds, alongside Suite 1 runtime and live Vulkan first-frame checks.

**[Squid 0.12.1 cold builds, December 13–14](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-13-gdev-type-views/README.md)** compare five ways to build the same 341 Gdev modules. The [compiler results](#suite-5-compiler-cold-build-incremental-edit--scaling) separate a fresh source build from a new compiler process using a verified library.

**[Development measurements, December 12](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-simd-streams/README.md)** include the [runtime chart](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-simd-streams/runtime.svg), both full passes for the two affected suites and separate controls for the Squid `calc` and `respond` source changes. The final run led 16/16 cross-language, 18/18 Wasm and 12/12 parallel comparisons.

**[Squid 0.11.1 measurements, December 12](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-squid-0.11/README.md)** cover [Gdev](#suite-5-compiler-cold-build-incremental-edit--scaling), [Suite 1](#suite-1-16-benchmark-cross-language-suite-squid-vs-goose-rust--c), [parallel kernels](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-squid-0.11/parallel/par_macro_overview.svg) and [idiomatic Wasm](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-squid-0.11/idiomatic/idiomatic_overview.svg). Other checkpoints and case studies below retain their original versions.

Active Squid fixtures use named guest entries, typed collections and explicit
borrows. Packet encoding stays at the guest boundary. Workloads that compare
storage layouts or exercise SIMD spell out those choices in the source so
they can be reproduced. Archived results retain the source and toolchain pins
under which they were measured.

Archived measurements are available in the
[benchmark evidence archive](https://github.com/mewhhaha/squid-lang/tree/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements).
The checkout keeps the [qualification records](https://github.com/mewhhaha/squid-lang/tree/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/qualification)
and the chart generators' inputs. To extract the
archived directory from a full clone, run
`git archive 51262325 benchmarks/evidence | tar -x -C /path/to/existing/directory`.
The [earlier November archive](https://github.com/mewhhaha/squid-lang/tree/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements)
contains the previous set of recorded measurements.

- [Suite 1: 16-Benchmark Cross-Language Suite (Squid vs Goose, Rust & C++)](#suite-1-16-benchmark-cross-language-suite-squid-vs-goose-rust--c)
- [Scaling & Idiomatic Macro Benchmarks (`--opt=peak`, `&[U8]` Host Views, `par_spark` / `par_reduce`, `region:`)](#scaling--idiomatic-macro-benchmarks---optpeak-u8-host-views-par_spark--par_reduce-region)
- [Suite 2: Compute, Memory & Auto-SIMD Kernels (Squid vs Rust `-O3`, Default & `--wasm3`)](#suite-2-compute-memory--auto-simd-kernels-squid-vs-rust--o3-default---wasm3)
- [Suite 3: AoS Record SIMD, Multi-Core Isolated Guests & Persistent `#process`](#suite-3-aos-record-simd-multi-core-isolated-guests--persistent-process)
- [Suite 4: Ink ECS (Squid `#process`) vs Bevy ECS 0.20.1 (Native Rust)](#suite-4-ink-ecs-squid-process-vs-bevy-ecs-0201-native-rust)
- [Suite 5: Compiler Cold Build, Incremental Edit & Scaling](#suite-5-compiler-cold-build-incremental-edit--scaling)
- [Suite 6: `bddicken/languages` Suite (Squid vs Goose, C, C++ & Rust)](#suite-6-bddickenlanguages-suite-squid-vs-goose-c-c--rust)
- [Suite 7: Programming-Language-Benchmarks (PLB) Suite (Squid vs Go, Rust, C & C++)](#suite-7-programming-language-benchmarks-plb-suite-squid-vs-go-rust-c--c)
- [Suite 8: Collection Families (`#[T]`, `%[T]`, `~[T]`) vs C++20 & Rust (`Vec`, `VecDeque`, `imbl::Vector`)](#suite-8-collection-families-t-t-t-vs-c20--rust-vec-vecdeque-imblvector)
- [LangArena direct Wasm (Squid vs Goose)](#langarena-direct-wasm)
- [HTTP server case study](#http-server-case-study)
- [SQLite catalog API case study](benchmarks/sqlite-api/README.md)
- [CLI case study with ripgrep](#cli-case-study-with-ripgrep)
- [CSV, game replay, thumbnails, and Git pack case studies](#csv-game-replay-thumbnails-and-git-pack-case-studies)
- [Regression & Boundary Suites](#regression--boundary-suites)

---

## Suite 1: 16-Benchmark Cross-Language Suite (Squid vs Goose, Rust & C++)

### Squid 0.11.1 on Linux x64

Squid had the lowest median CPU time on **15/16** medium workloads and beat Goose on 15/16. By geometric mean, Squid used **0.70× Goose CPU time**, **0.60× expert C++ CPU time** and **0.58× expert C++ peak memory**. Building the 16 programs to native code took 52.9 ms of CPU time per program for Squid, 86.8 ms for Rust, 150.7 ms for Goose and 273.7 ms for C++ by geometric mean.

![Suite 1 summary](https://raw.githubusercontent.com/mewhhaha/squid-lang/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-squid-0.11/suite1/summary_overview.svg)

Median child CPU milliseconds after one warmup and eight rotated rounds. All 93 implementations agreed on every run. The table shows the quickest Goose variant and the expert Rust and C++ variants. The leader column includes every implementation, including idiomatic variants.

| Program | Squid | Goose | Rust | C++ | Leader |
|---|---:|---:|---:|---:|---|
| `sum` | 51.94 | 55.76 | 56.49 | 58.00 | Squid |
| `push` | 35.42 | 45.45 | 49.35 | 55.08 | Squid |
| `strlist` | 65.28 | 79.61 | 106.20 | 89.62 | Squid |
| `records` | 76.12 | 116.33 | 191.07 | 141.79 | Squid |
| `tree` | 10.89 | 29.38 | 32.63 | 33.40 | Squid |
| `interp` | 6.72 | 8.38 | 9.50 | 8.06 | Squid |
| `graph` | 69.35 | 134.67 | 150.35 | 185.18 | Squid |
| `words` | 193.04 | 244.59 | 379.28 | 354.35 | Squid |
| `particles` | 88.84 | 209.09 | 204.13 | 199.13 | Squid |
| `sexp` | 329.52 | 512.53 | 538.14 | 563.29 | Squid |
| `lru` | 146.42 | 376.92 | 463.02 | 477.33 | Squid |
| `scene` | 45.64 | 52.04 | 50.39 | 55.12 | Squid |
| `calc` | 164.34 | 133.32 | 143.03 | 132.69 | C++ |
| `bintrees` | 56.31 | 66.74 | 81.28 | 93.66 | Squid |
| `respond` | 98.03 | 115.67 | 169.34 | 139.66 | Squid |
| `blur` | 18.30 | 20.66 | 22.05 | 25.60 | Squid |

[Runtime 1–8](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-squid-0.11/suite1/runtime_part1.svg) · [Runtime 9–16](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-squid-0.11/suite1/runtime_part2.svg) · [Memory 1–8](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-squid-0.11/suite1/memory_part1.svg) · [Memory 9–16](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-squid-0.11/suite1/memory_part2.svg) · [Build CPU and size](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-squid-0.11/suite1/compile_and_size.svg) · [Samples](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-squid-0.11/suite1/results.json)

### Squid 0.7.0 bundle comparison

Using the bundled `wtime-aot v0.1.17`, Squid had the lowest median CPU time
on 13 of 16 medium workloads. Squid's geometric mean was 0.762× Goose CPU
time and 0.679× expert C++ CPU time. Expert C++ used 1.00× peak RSS and
Squid used 0.680× on that scale. Squid built to native code in 31.1 ms
by geometric mean. Rust led `scene` and `calc`, and Goose led `blur`.
All 48 Suite 1 outputs matched Goose. [Release toolchain, chart and raw samples](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-30-squid-0.7/README.md).

### Graph and blur with the existing storage expressions

With development wtime `52f073e`, Squid leads every Suite 1 Goose, C++, and Rust reference at all three
sizes in two rotated runs. Goose was the fastest reference in every
case. Each cell gives median CPU milliseconds for Squid and Goose.

| Workload | Input | CPU 5 Squid / Goose (ms) | CPU 6 Squid / Goose (ms) |
| --- | ---: | ---: | ---: |
| `graph` | 100,000 vertices | 13.12 / 13.84 | 13.13 / 13.70 |
| `graph` | 500,000 vertices | 63.47 / 72.01 | 63.36 / 70.91 |
| `graph` | 2,000,000 vertices | 329.51 / 528.17 | 297.69 / 422.12 |
| `blur` | Width 1,024 | 4.86 / 5.06 | 4.86 / 5.05 |
| `blur` | Width 2,048 | 16.42 / 18.45 | 16.44 / 18.41 |
| `blur` | Width 8,192 | 275.03 / 293.27 | 271.34 / 291.98 |

Graph visits bitset frontiers in vertex order and streams CSR rows. Blur
computes every pass on column tiles and saves the original pixels needed
by the next tile before writing back. Both changes use the existing
arrays and operations. [Algorithm checks and reproduction](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-30-graph-blur/README.md).

### Full run after the storage fixes

All **48** small, medium, and large cases match Goose through the standard
runner. The large profile sets explicit storage budgets for six workloads.
The three workloads that previously trapped now complete at their original
input sizes and beat Goose in all ten paired runs.

| Repaired large workload | Squid median CPU | Goose median CPU | Squid storage |
| --- | ---: | ---: | --- |
| `sum` | 345.11 ms | 398.02 ms | 512 MiB stack |
| `strlist` | 232.62 ms | 282.19 ms | Default |
| `scene` | 261.49 ms | 352.75 ms | 160 MiB stack |

At the storage-fix checkpoint, Squid won 14 of 16 large workloads and used
0.711× Goose CPU time by geometric mean. `graph` took 1.160× and `blur` took
1.193× Goose time.
[Runner command and budgets](benchmarks/goose-suite/README.md#storage-for-large-inputs) ·
[Failure diagnoses and measurements](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-30-beat-goose/README.md#large-storage-fixes).

### November 30 Squid vs Goose

Before the storage fixes, Squid beat Goose on **all 16 medium workloads** in both full runs, using **24.9% and 25.2% less CPU time** across the suite. On small inputs, Squid led on 14 workloads in both runs. Small `graph` and `blur` changed order. On large inputs, Squid led on 7 of 9 workloads that ran with default storage and on all 4 that ran after increasing the storage budgets. [Toolchains, protocol, and raw measurements](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-30-beat-goose/README.md).

| Input size | Exact output matches | Squid leads | Geometric mean CPU time relative to Goose |
| --- | ---: | ---: | ---: |
| Small, default | 16/16 in both runs | 16/16 and 14/16 | 0.754× and 0.765× |
| Medium, default | 16/16 in both runs | 16/16 in both runs | 0.751× and 0.748× |
| Large, default | 9/16 | 7/9 | 0.661× over the 9 matches |
| Large, expanded | 4/7 default failures retested | 4/4 | 0.774× over the 4 matches |

The table below gives Squid median CPU time divided by Goose median CPU time. A ratio below 1.000× favors Squid. Large expanded builds use `--stack-mb 640 --heap-mb 512`. A trap receives no Squid time or ratio.

| Workload | Small runs | Medium runs | Large input | Large Squid / Goose | Large storage |
| --- | ---: | ---: | ---: | ---: | --- |
| `sum` | 0.825× / 0.822× | 0.904× / 0.885× | 128,000,000 | Trap | Default and expanded |
| `push` | 0.683× / 0.741× | 0.813× / 0.812× | 64,000,000 | 0.842× | Expanded |
| `strlist` | 0.893× / 0.890× | 0.933× / 0.935× | 8,000,000 | Trap | Default and expanded |
| `records` | 0.577× / 0.579× | 0.609× / 0.610× | 16,000,000 | 0.618× | Expanded |
| `tree` | 0.396× / 0.389× | 0.377× / 0.381× | Depth 24 | 0.273× | Default |
| `interp` | 0.928× / 0.915× | 0.802× / 0.799× | Depth 24 | 0.883× | Expanded |
| `graph` | 0.994× / 1.016× | 0.915× / 0.903× | 2,000,000 | **1.184×** | Default |
| `words` | 0.889× / 0.791× | 0.871× / 0.863× | 16,000,000 | 0.782× | Expanded |
| `particles` | 0.411× / 0.485× | 0.409× / 0.410× | 4,000,000 | 0.374× | Default |
| `sexp` | 0.729× / 0.638× | 0.621× / 0.645× | 300,000 | 0.655× | Default |
| `lru` | 0.675× / 0.732× | 0.739× / 0.698× | 32,000,000 | 0.388× | Default |
| `scene` | 0.877× / 0.895× | 0.926× / 0.931× | Depth 16 | Trap | Default and expanded |
| `calc` | 0.930× / 0.930× | 0.925× / 0.922× | 1,600,000 | 0.927× | Default |
| `bintrees` | 0.856× / 0.945× | 0.867× / 0.858× | Depth 19 | 0.858× | Default |
| `respond` | 0.822× / 0.818× | 0.786× / 0.790× | 1,600,000 | 0.911× | Default |
| `blur` | 0.993× / 1.055× | 0.924× / 0.923× | Width 8,192 | **1.087×** | Default |

The largest timed gaps in that run were `graph` at **388.45 ms vs 327.95 ms** and `blur` at **430.44 ms vs 396.05 ms**. `sum`, `strlist`, and `scene` trapped with both tested storage settings. The C++ and Rust timings below are from the November 29 cross-language checkpoint.

### November 29 optimization checkpoints

The native runtime follow-up reduced Squid CPU time by **2.4%** across 16 medium workloads. The same-session geometric mean relative to Goose moved from **1.103× to 1.073×**. [Runtime follow-up and verification](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-29-goose-native-followup/README.md).

The runtime follow-up lowered Squid's paired CPU time by **2.3%** across the 16 medium workloads. The same-session geometric mean relative to Goose moved from **1.114× to 1.091×**. Matched hashes, a compact BFS visitation array, a reusable byte buffer, and strict F32 packing improved six workloads. [Follow-up results and controls](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-29-goose-bridge/README.md).

The compiler follow-up cut median paired CPU time by **7.1% on `tree`**, **5.2% on `bintrees`**, and **2.1% on `calc`** on unchanged sources. The other 13 medium workloads produced identical native binaries. The same-session 16-workload comparison moved from 1.056× to 1.035× expert C++ time. In a separate packed `records` control, four known constructors now append directly to their payload streams, saving 0.9–1.6%. A closed-program graph experiment measured a 12.1–13.9% paired reduction from owner-checked indices. The graph experiment is outside the shipping compiler. [Measurements and scope of the experiments](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-29-suite1-followup/README.md).

### Previous 16-workload checkpoint

Across 16 medium workloads, Squid took **1.028× expert C++ time**, down from 1.124× at `598c4524`. The fastest Goose variant for each workload took 0.873×. Squid had the lowest median on 4/16 workloads and beat expert C++ on 7/16. In 15 adjacent old/new pairs per workload, the new compiler reduced CPU time by 9.8% across the suite (geometric mean of the median paired ratios).

Squid `680f0ef1` and baseline `598c4524` compiled identical Squid sources with wtime-aot `9133131`. All 93 current implementations and the 16 baseline binaries produced the reference output in every run. The runtime charts show medians of eight interleaved runs after one warmup on CPU 2 of a shared Ryzen 7 7800X3D. Peak RSS and cold compilation were measured separately on CPU 5. Close finishes varied with system load. Squid used 0.84× expert C++ peak RSS. The geometric mean compile time through native code was 40.9 ms for Squid and 341.2 ms for expert C++.

![Summary overview](https://raw.githubusercontent.com/mewhhaha/squid-lang/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-29-goose-suite/summary_overview.svg)

| Workload | Previous Squid (ms) | Current Squid (ms) | Expert C++ (ms) | Fastest Goose (ms) | Fastest language |
|---|---:|---:|---:|---:|---|
| `sum` | 58.1 | 50.9 | 55.8 | 57.4 | Squid |
| `push` | 59.9 | 49.4 | 48.4 | 42.4 | Goose |
| `strlist` | 104.2 | 77.4 | 88.3 | 78.2 | Squid |
| `records` | 142.2 | 133.2 | 149.4 | 124.1 | Goose |
| `tree` | 80.1 | 74.7 | 46.7 | 59.7 | C++ |
| `interp` | 11.9 | 6.9 | 8.0 | 8.4 | Squid |
| `graph` | 151.8 | 177.7 | 175.9 | 116.4 | Goose |
| `words` | 417.0 | 338.1 | 338.6 | 230.5 | Goose |
| `particles` | 104.2 | 102.6 | 214.7 | 225.5 | Squid |
| `sexp` | 613.3 | 587.8 | 562.7 | 497.6 | Goose |
| `lru` | 1,197.1 | 1,178.1 | 807.3 | 633.3 | Goose |
| `scene` | 94.6 | 99.7 | 77.1 | 74.9 | Rust |
| `calc` | 248.0 | 246.5 | 169.0 | 157.3 | Rust |
| `bintrees` | 117.4 | 110.4 | 126.0 | 89.5 | Goose |
| `respond` | 216.4 | 221.9 | 176.9 | 134.7 | Goose |
| `blur` | 35.6 | 35.3 | 34.7 | 27.8 | Goose |

Squid can now append to a reserved array in a counted loop with a single capacity check and an immediate length update on every append. Proven in-bounds byte comparisons can read several bytes at once. A recursive evaluator can return a numeric leaf directly at the call site. These changes run the same Squid programs.

The LRU implementations use different hashes. On 10,464,368 identical lookups, the Squid hash required 4,090,233 extra linear probes versus 1,435,396 with the expert C++ and Goose hash. Using their hash in a temporary Squid build cut the median from 251.4 to 232.7 ms. This source change is excluded from the published compiler comparison. [All samples and executable hashes](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-29-goose-suite/comparison.json) · [Paired compiler runs](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-29-goose-suite/compiler-pairs.json) · [Focused experiments](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-29-goose-suite/experiments.json) · [Build and memory measurements](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-11-29-goose-suite/results.json).

Changing how the same Wasm becomes native code closed most of the `calc` gap in a separate nine-run comparison. The default wtime backend took 189.80 ms, wasm2c with Clang took 139.01 ms, and expert C++ took 132.47 ms. On `scene`, Clang brought Squid from 70.96 to 54.42 ms, ahead of expert C++ at 57.77 ms. Clang also increased `strlist` from 79.10 to 112.54 ms. Across that sweep the two native routes took 1.055× and 1.031× expert C++ time respectively. [All 16 native compiler comparisons](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-29-goose-suite/native-control.json).

The serializer `respond` was 5.2% slower in the paired compiler runs. Restoring the older ordinary append code recovered about 3.5% on that workload but cost 16.6% on `strlist`. The narrower inlining experiment also slowed `push` and `bintrees`. [Append experiments](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-29-goose-suite/experiments.json).

![Runtime part1](https://raw.githubusercontent.com/mewhhaha/squid-lang/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-29-goose-suite/runtime_part1.svg)

![Runtime part2](https://raw.githubusercontent.com/mewhhaha/squid-lang/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-29-goose-suite/runtime_part2.svg)

![Memory part1](https://raw.githubusercontent.com/mewhhaha/squid-lang/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-29-goose-suite/memory_part1.svg)

![Memory part2](https://raw.githubusercontent.com/mewhhaha/squid-lang/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-29-goose-suite/memory_part2.svg)

![Compile and size](https://raw.githubusercontent.com/mewhhaha/squid-lang/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-29-goose-suite/compile_and_size.svg)

The [previous charts](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-27-goose-suite/summary_overview.svg) used best-of-three times.

---

## Scaling & Idiomatic Macro Benchmarks (`--opt=peak`, `&[U8]` Host Views, `par_spark` / `par_reduce`, `std/iter` + `spark`)

Measured with `squidc-goose` (`2e3eb47d`) and `wtime-aot` `76eaea8` on **AMD Ryzen 7 7800X3D (8C / 16T, Linux `x86_64`)**; all outputs verified bit-exact across backends, languages, and thread counts:

### 1. Suite 1 Head-to-Head (`std/ring` Refactors & `--opt=fast` vs `--opt=peak`, Medium Size)

Five Suite 1 medium workloads (`5` reps after `2` warmups, `run_suite.py --squid-opt both`) comparing Squid `--opt=fast` (`x64`) and `--opt=peak` (`c` `-O2`) directly against Goose (`clang -O2`), expert C++20 (`clang++ -O2`), and expert Rust (`rustc -O -C codegen-units=1`). **Squid holds the #1 median CPU time on all 5/5 workloads** ([raw JSON](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-12-02-suite1-refactors/results.json)):

| Workload (medium) | Squid `--opt=fast` | Squid `--opt=peak` | Goose | Expert C++ | Expert Rust | Squid RSS / Compile |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| `graph` (`std/ring`, `V=500k`) | **60.85 ms** (`57.72` best) | 75.48 ms | 75.67 ms | 83.20 ms | 84.07 ms | **21.8 MiB** / 47.5 ms |
| `lru` (`std/ring`, `N=8M`) | **99.31 ms** (`98.25` best) | 112.44 ms | 119.69 ms | 133.54 ms | 140.24 ms | **25.2 MiB** / 35.5 ms |
| `scene` (`depth=14`) | 43.59 ms (`41.78` best) | **42.49 ms** | 43.66 ms | 71.46 ms | 42.71 ms | 34.3–37.6 MiB / 34.3 ms |
| `calc` (`N=400k`) | **113.10 ms** (`111.87` best) | 123.61 ms | 123.71 ms | 126.18 ms | 114.06 ms | **2.0 MiB** / 41.1 ms |
| `blur` (`W=2,048`) | **18.12 ms** (`17.96` best) | 19.90 ms | 19.11 ms | 21.19 ms | 19.99 ms | **9.9 MiB** / 48.9 ms |

### 2. Zero-Copy Scoped Host Views (`&[U8]` via `squid:host_ro` memory 1)

16.56 MB synthetic log search (`benchmarks/ripgrep/scan_borrowed.sq`, `460` exact matches):

- **Borrowed `&[U8]` (`x64`, default 2 MiB transport):** **`1.58 ms` median / `1.43 ms` min (`10.4 GB/s`)** — zero packet copy, zero `--transport-mb` bump.
- **Copied-packet `#[U8]` (`x64`, `--transport-mb 32`):** `1.83 ms` (`9.1 GB/s`, borrowed view is **1.15× faster** with **16× smaller** transport bank).

### 3. Multi-Core `par_spark` / `par_reduce` Head-to-Head vs Native Rust & C++20

#### Squid 0.11.1

Using the faster Squid tier for each workload and thread count, Squid beat both native references in **12/12 cases**. Its geometric mean runtime was **0.27× Rust** and **0.23× C++20**. With the default fast tier alone, the ratios were 0.28× and 0.23×.

[Four kernels](benchmarks/comparison/par_macro_bench.sq) ran with persistent pools at one, four and eight threads. [The runner](benchmarks/comparison/run_par_macro.py) verified all 48 checksums. Times are median milliseconds over nine rounds after one warmup. Build times in the chart are individual wall measurements.

![Parallel kernel timings by thread count](https://raw.githubusercontent.com/mewhhaha/squid-lang/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-squid-0.11/parallel/par_macro_overview.svg)

| Kernel | Threads | Squid fast | Squid peak | Rust | C++20 |
|---|---:|---:|---:|---:|---:|
| `mandelbrot_par` | 1 | 64.735 | 65.192 | 212.467 | 211.458 |
| `mandelbrot_par` | 4 | 18.054 | 17.066 | 54.847 | 53.278 |
| `mandelbrot_par` | 8 | 11.605 | 11.332 | 29.794 | 30.098 |
| `ecs_tick_par` | 1 | 5.054 | 6.993 | 11.313 | 10.146 |
| `ecs_tick_par` | 4 | 1.775 | 2.985 | 6.116 | 4.735 |
| `ecs_tick_par` | 8 | 1.436 | 2.072 | 4.530 | 4.245 |
| `thumbnail_par` | 1 | 8.251 | 6.299 | 8.397 | 10.879 |
| `thumbnail_par` | 4 | 2.427 | 2.560 | 3.192 | 5.140 |
| `thumbnail_par` | 8 | 1.860 | 1.829 | 2.157 | 4.073 |
| `ripgrep_par` | 1 | 0.866 | 1.124 | 15.846 | 25.911 |
| `ripgrep_par` | 4 | 0.350 | 0.355 | 4.948 | 7.257 |
| `ripgrep_par` | 8 | 0.206 | 0.207 | 3.276 | 4.881 |

[Raw results](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-squid-0.11/parallel/results.json) · [December 8 comparison](https://github.com/mewhhaha/squid-lang/blob/v0.10.1/BENCHMARK.md#3-multi-core-par_spark--par_reduce-head-to-head-vs-native-rust--c20)

#### Earlier Dec 2 checkpoint (`2e3eb47d`)

Updated with packed SoA `spark %[...]` / `par_spark %[...]` + 4-wide `f32x4` SoA SIMD + FBIP reuse + selective `par_reduce` column loads, multi-dimensional 2D/3D `par_spark`, 2× `F64x2` Mandelbrot SIMD, 64-byte `i8x16.add` affine `U8` fills + 64-byte widening `U8 -> U64` SIMD checksums, and 32-byte AVX2 `&[U8]` literal-prefix fast-skip ([raw JSON](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-12-02-par-macro-lang/results.json) · [Batch A/B JSON](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-12-02-par-macro-ab/results.json) · [baseline JSON](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-12-02-par-macro/results.json)):

- **12/12 clean sweep:** Squid holds the **#1 median runtime across every workload at every tested thread count (`1T`, `4T`, `8T`)** against both native Rust `-O3` and C++20 `-O3`.
- **Cold compile time (all 4 kernels):** Squid `--opt=fast` **`37.2 ms`** (**`38.1×` faster** than Rust `1,415.9 ms`, **`23.9×` faster** than C++20 `890.1 ms`); Squid `--opt=peak` (C emission + Clang `-O3`) **`479.7 ms`** (**`3.0×` faster** than Rust, **`1.9×` faster** than C++20).

| Workload | Threads | Squid `--opt=fast` | Squid `--opt=peak` | Native Rust `-O3` | Native C++20 `-O3` | Speedup vs Rust / C++20 |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| `mandelbrot_par` (2048×2048) | 1T | **131.19 ms** | 146.12 ms | 231.69 ms | 227.85 ms | **`1.77×`** / **`1.74×`** (2× `F64x2` + 2D `par_spark`) |
| `mandelbrot_par` (2048×2048) | 8T | **22.41 ms** | 25.02 ms | 30.59 ms | 31.13 ms | **`1.37×`** / **`1.39×`** (`5.85×` scaling) |
| `ecs_tick_par` (500k × 8 ticks) | 1T | **4.72 ms** | 6.45 ms | 9.71 ms | 8.13 ms | **`2.06×`** / **`1.72×`** (`par_spark %[...]` SoA SIMD + FBIP) |
| `ecs_tick_par` (500k × 8 ticks) | 8T | **1.18 ms** | 1.70 ms | 2.56 ms | 3.07 ms | **`2.17×`** / **`2.60×`** (`4.00×` scaling) |
| `thumbnail_par` (2048×2048 RGB8) | 1T | 7.41 ms | **5.32 ms** | 7.67 ms | 9.66 ms | **`1.44×`** / **`1.82×`** (64B `i8x16` + 3D `par_spark`) |
| `thumbnail_par` (2048×2048 RGB8) | 8T | 1.54 ms | **1.53 ms** | 1.66 ms | 3.59 ms | **`1.08×`** / **`2.35×`** (both tiers beat Rust & C++20) |
| `ripgrep_par` (33 MiB `&[U8]`) | 1T | **0.80 ms** | 0.91 ms | 15.04 ms | 21.35 ms | **`18.8×`** / **`26.7×`** (`41.3 GB/s`, 32B AVX2 skip) |
| `ripgrep_par` (33 MiB `&[U8]`) | 8T | **0.18 ms** | 0.19 ms | 2.75 ms | 3.99 ms | **`15.3×`** / **`22.2×`** (32B AVX2 literal skip on `host_ro`) |

### 4. Idiomatic Wasm Suite (`std/iter`, `spark` SIMD & Compiler Optimizations vs Rust Wasm `-O3`)

#### Squid 0.11.1

In Deno 2.9.7 / V8, Squid ran faster than Rust Wasm `-O3` on **12/18 workloads**, with **0.69×** the runtime by geometric mean. All 126 outputs matched across seven seeds. Compiling to Wasm took 54.1 ms for Squid and 72.6 ms for Rust by geometric mean of three-build medians. Sizes include all sections emitted by each toolchain, without stripping.

![Idiomatic Wasm timings and sizes](https://raw.githubusercontent.com/mewhhaha/squid-lang/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-squid-0.11/idiomatic/idiomatic_overview.svg)

Median microseconds per call across 31 interleaved samples. A ratio below 1 means Squid took less time.

| Workload | Squid | Rust | Squid / Rust |
|---|---:|---:|---:|
| `fibonacci` | 4.47 | 7.20 | 0.620× |
| `gcd` | 110.46 | 154.83 | 0.713× |
| `prime_sieve` | 13.20 | 19.42 | 0.680× |
| `integer_recurrence` | 4.91 | 28.60 | 0.172× |
| `array_map_reduce` | 6.70 | 5.21 | 1.286× |
| `array_filter` | 8.37 | 7.73 | 1.083× |
| `prefix_scan` | 6.42 | 4.75 | 1.351× |
| `histogram` | 15.32 | 15.03 | 1.020× |
| `dot_product` | 12.49 | 10.83 | 1.153× |
| `matrix_multiply` | 1.84 | 5.11 | 0.360× |
| `binary_search` | 41.51 | 43.62 | 0.952× |
| `list_pipeline` | 3.34 | 3.11 | 1.074× |
| `option_pipeline` | 10.34 | 13.77 | 0.751× |
| `decimal_format` | 12.83 | 19.28 | 0.666× |
| `csv_numbers` | 12.43 | 27.25 | 0.456× |
| `tree_reduce` | 15.17 | 37.13 | 0.409× |
| `expression_eval` | 5.89 | 18.53 | 0.318× |
| `run_length` | 15.87 | 16.89 | 0.940× |

[Workloads and method](benchmarks/idiomatic/README.md) · [Raw results](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-squid-0.11/idiomatic/results.json) · [December 2 comparison](https://github.com/mewhhaha/squid-lang/blob/v0.10.1/BENCHMARK.md#4-idiomatic-wasm-suite-stditer-spark-simd--compiler-optimizations-vs-rust-wasm--o3)

---

## Suite 2: Compute, Memory & Auto-SIMD Kernels (Squid vs Rust `-O3`, Default & `--wasm3`)

Six compute, memory, sorting, and `spark` auto-SIMD kernels comparing **Squid** (`squidc-goose` `e508d586` → `wtime-aot 0.1.11` `x64-v4 --guard-pages`) against **`rustc 1.96.0-nightly -O3`** compiled both to `wasm32 +simd128` (same `wtime-aot 0.1.11 --guard-pages`) and native `x86_64` (`-O3`, thin LTO). Medians of 15 runs; **6/6 bit-exact checksum parity**, **6/6 faster than native Rust `-O3`**, and **5/6 faster than Rust Wasm `-O3`**.

- **Source & runner:** [benchmarks/comparison/README.md](benchmarks/comparison/README.md) · **Raw JSON:** [`2026-11-27-rust-and-bevy-ecs-wtime-0.1.11.json`](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-11-27-rust-and-bevy-ecs-wtime-0.1.11.json)

![Squid vs Rust -O3 Kernels](https://raw.githubusercontent.com/mewhhaha/squid-lang/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-27-squid-vs-rust-kernels.svg)

![Compile Speed and Wasm Output Size: Squid vs Rust](https://raw.githubusercontent.com/mewhhaha/squid-lang/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-27-compile-and-size.svg)

### Per-Kernel Results (Median ms)

- **`lcg_recurrence`** (1,000,000 U32 steps, checksum `54448`): **Squid `0.071 ms`** (`--wasm3`: **`0.070 ms`**) vs Rust Wasm `0.349 ms` (**4.92× faster**) vs Native Rust `0.344 ms` (**4.86× faster**).
- **`prime_sieve`** (100k Bool sieve, checksum `1881015445`): **Squid `0.056 ms`** (`--wasm3`: `0.067 ms`) vs Rust Wasm `0.060 ms` (**1.06× faster**) vs Native Rust `0.070 ms` (**1.24× faster**).
- **`matmul_64`** (64×64 F32 matmul, checksum `6538500`): **Squid `0.0150 ms`** (`--wasm3`: **`0.0133 ms`**) vs Rust Wasm `0.0192 ms` (**1.28× faster**) vs Native Rust `0.0200 ms` (**1.33× faster**).
- **`mandelbrot_f32`** (256×256 F32 escape-time, checksum `1686408`): **Squid `0.549 ms`** (`--wasm3`: `0.572 ms`) vs Native Rust `3.901 ms` (**7.11× faster**); Rust Wasm `0.343 ms` (`1.60×`).
- **`particle_spark_simd`** (65k × 32 `spark` SIMD, checksum `13338354`): **Squid `0.351 ms`** (`--wasm3`: **`0.349 ms`**) vs Rust Wasm `0.578 ms` (**1.65× faster**) vs Native Rust `0.687 ms` (**1.96× faster**).
- **`merge_sort`** (100k U32 ping-pong merge sort, checksum `2814210976`): **Squid `3.393 ms`** (`--wasm3`: `3.699 ms`) vs Rust Wasm `3.532 ms` (**1.04× faster**) vs Native Rust `5.570 ms` (**1.64× faster**).

---

## Suite 3: AoS Record SIMD, Multi-Core Isolated Guests & Persistent `#process`

Measured on the same `wtime-aot 0.1.11` (`x64-v4 --guard-pages`) and native `rustc -O3` harness ([`multicore_aos_bench.sq`](benchmarks/comparison/multicore_aos_bench.sq), [`2026-11-27-rust-and-bevy-ecs-wtime-0.1.11.json`](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-11-27-rust-and-bevy-ecs-wtime-0.1.11.json)):

### AoS Record Auto-SIMD (65,536 particles × 32 ticks, bit-exact checksums)

- **`aos_vec4_euler_65k_x32`** (`#[Vec4]`, checksum `16529059`): **Squid `1.435 ms`** (`--wasm3`: **`1.336 ms`**) vs Native Rust `3.132 ms` — **Squid `2.18×` faster** (`2.34×` with `--wasm3`).
- **`aos_vec2_euler_65k_x32`** (`#[Vec2]`, checksum `19009988`): Squid `0.659 ms` (`--wasm3`: `0.585 ms`) vs Native Rust `0.479 ms` — Squid `1.38×` (`1.22×` `--wasm3`).

### Multi-Core Isolated Guests (`mandelbrot`, 8 × 256×256 tiles, checksum `13500030`)

- **1 thread:** **Squid `5.850 ms`** (`1.00×`) vs Native Rust `31.134 ms` (**Squid `5.32×` faster**).
- **2 threads:** **Squid `2.954 ms`** (`1.98×` scaling) vs Native Rust `16.745 ms` (**Squid `5.67×` faster**).
- **4 threads:** **Squid `1.510 ms`** (`3.87×` scaling) vs Native Rust `8.769 ms` (**Squid `5.81×` faster**).
- **8 threads:** **Squid `1.114 ms`** (`5.25×` scaling) vs Native Rust `4.551 ms` (**Squid `4.08×` faster**).

### Persistent `#process` (`particle_sim`, 4,096 particles, zero-alloc state commits)

- **No-op commit step:** **`48.7 ns/step`** (**`20.54M` steps/sec**).
- **Full AoS `Vec4` physics step (4,096 particles):** **`1.93 µs/step`**.

---

## Suite 4: Ink ECS (Squid `#process`) vs Bevy ECS 0.20.1 (Native Rust)

Real 10,000-entity ECS worlds comparing **Ink ECS** (`ink/ecs` dense/bitset/sparse `Pool` + `#[U64]` `Entities` + `ink/ecs/query`, compiled by `squidc-goose` `e508d586` to `160.2 KiB` `.wasm` on `wtime-aot 0.1.11 --guard-pages`) against native **Bevy ECS `0.20.1`** (`rustc -O3`). Medians of 15 runs; bit-exact checksum parity on `dense_iter`, `sparse_filtered_iter`, and `batch_spawn` — **Ink ECS wins 4/5 workloads (and all three dense iteration modes beat Bevy by `4.2×–5.4×`)** ([`ink_ecs_bench.sq`](benchmarks/comparison/ink_ecs_bench.sq), [`2026-11-27-rust-and-bevy-ecs-wtime-0.1.11.json`](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-11-27-rust-and-bevy-ecs-wtime-0.1.11.json)):

![Ink ECS vs Bevy ECS 0.20.1](https://raw.githubusercontent.com/mewhhaha/squid-lang/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-27-ink-vs-bevy-ecs.svg)

- **`dense_iter_10k_x100`** (`Pos += Vel`, 10k × 100 ticks, checksum `88466466`):
  - **Ink ECS (`Pool` direct, 12B `#[Pos]` + `#[Vel]` `k==3` AoS auto-SIMD):** **`0.230 ms`** (**`5.42×` faster** than Bevy; down **`12.8×`** from `2.944 ms`)
  - **Squid SoA + `spark` SIMD:** **`0.262 ms`** (**`4.75×` faster** than Bevy)
  - **Ink ECS (cached query, Shape 2 indirect AoS SIMD):** **`0.295 ms`** (**`4.22×` faster** than Bevy; down **`10.5×`** from `3.090 ms`)
  - Bevy ECS (native): `1.246 ms`
- **`sparse_filtered_iter_500_of_10k_x100`** (`With Active`, `Without Frozen`, checksum `71214832`): Bevy `0.068 ms` vs **Ink cached query `0.089 ms`** (down **`4.05×`** from `0.362 ms` via Shape 2 4× hoisted-bounds indirect loop + deferred NaN).
- **`batch_spawn_10k`** (`Pos + Vel + 10% Active`, checksum `70292880`): **Ink `0.124 ms`** vs Bevy `0.327 ms` (**`2.64×` faster**).
- **`structural_churn_2000_tag_ops`** (insert/remove `Active` on 10k world): **Ink sparse-set `74.5 µs`** vs Bevy `88.2 µs` (**`1.18×` faster**).
- **`world_snapshot_copy_10k`** (`ecs.copy_into` clone of all 5 pools vs Bevy world rebuild): **Ink `34.6 µs`** vs Bevy `380.2 µs` (**`11.0×` faster**).
- **Ink ECS app build:** `40.5 ms` `squidc-goose` + `22.1 ms` `wtime-aot` (`160.2 KiB` `.wasm`).

---

## Suite 5: Compiler Cold Build, Incremental Edit & Scaling

### Squid 0.13.0 on Gdev

Across 24 adjacent alternating 8-worker pairs from source against the local `0.12.1` release build (`44ff69a8`), Squid **0.13.0** (`a2e0bdb5`) reached Wasm in **491 ms** (down from **499 ms**; median paired saving **4.0%**, 95% CI 2.2–7.1%, 18/24 faster), used **3.8% less CPU** (20/24), retired **8.4% fewer user instructions** (`24.49B` → `22.43B`, 24/24), and shrank Gdev Wasm by **13.8%** (`8.45 MB` → `7.29 MB`, −1.16 MB). End-to-end through `wtime-aot --blot-cdylib --backend x64` (10 alternating pairs), total build time fell from **1,035 ms** to **962 ms** (`617 ms` `squidc` + `329 ms` `wtime-aot`).

![Compiling Gdev with Squid 0.13.0: Squid to Wasm and wtime-aot to native x64](https://raw.githubusercontent.com/mewhhaha/squid-lang/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-14-gdev-subsecond/overview.svg)

| Build (20 rotated rounds) | Fresh modules | Verified modules | Time to Wasm | Total CPU | User instructions | Wasm size |
|---|---:|---:|---:|---:|---:|---:|
| 0.11.1 | 341 | 0 | 698 ms | 3,565 ms | 27.17 billion | 8.45 MB |
| 0.12.1 (`44ff69a8`) | 341 | 0 | 628 ms | 3,322 ms | 24.48 billion | 8.45 MB |
| 0.13.0 (`a2e0bdb5`) | 341 | 0 | 694 ms | 3,168 ms | 22.42 billion | 7.29 MB |
| 0.12.1 + std & Ink lib | 226 | 115 | 640 ms | 2,655 ms | 18.88 billion | 8.45 MB |
| 0.13.0 + std & Ink lib | 226 | 115 | 544 ms | 2,439 ms | 17.23 billion | 7.29 MB |

![Squid 0.13.0 vs 0.12.1 on Gdev](https://raw.githubusercontent.com/mewhhaha/squid-lang/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-14-gdev-subsecond/pipeline.svg)

With 115 verified std and Ink modules prepared once (`0.82 s`, outside the table), the candidate beat `0.12.1 + lib` in 17/20 rounds (**−14.2%** paired wall time, **−7.0%** CPU, **−8.7%** instructions) and beat its own source build by **−12.6%** wall time, **−21.2%** CPU, and **−23.2%** instructions. Single-worker cold builds (5 alternating pairs) dropped from **2,075 ms** to **1,876 ms** (**−8.9%**, 5/5), cutting instructions by **14.8%** (`24.64B` → `20.98B`) and import requests by **96.7%** (`638,878` → `21,236`). On Suite 1 medium runtime (16 benchmarks, 5 reps), 15/16 programs emitted identical Wasm byte counts (`respond` `+337 B`) with a `1.0158` geomean ratio (`+1.58%` host noise). [Full tables, intervals and reproduction](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-14-gdev-subsecond/README.md) · [Raw 5-way / e2e / serial run](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-14-gdev-subsecond/results.jsonl) · [Adjacent 24-pair run](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-14-gdev-subsecond/adjacent.jsonl) · [Verification record](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-14-gdev-subsecond/verification.json)

### Squid 0.12.1 on Gdev

The 0.12.1 candidate returned Wasm sooner than the published 0.11.1 compiler in 15 of 20 paired source builds. The median paired reduction was **5.9%** (95% bootstrap interval 0.9–9.9%). Both used the same standard library sources, eight workers and a fresh process for every build. The host was heavily shared. The December 12 results below used a different workload and system load.

![Cold Gdev builds with all source or a prepared library](https://raw.githubusercontent.com/mewhhaha/squid-lang/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-13-gdev-type-views/overview.svg)

| Build | Fresh modules | Verified modules | Time to Wasm | Total CPU | User instructions |
|---|---:|---:|---:|---:|---:|
| 0.11.1 | 341 | 0 | 5,325 ms | 4,615 ms | 27.08 billion |
| 0.12.1 | 341 | 0 | 4,853 ms | 4,238 ms | 24.41 billion |
| 0.12.1 with std and Ink prepared | 226 | 115 | 5,050 ms | 3,499 ms | 18.78 billion |

These are medians for each mode. The percentages compare runs within each round. Preparing std and Ink took 5.56 s once, outside the table. Using the library saved **17.0% CPU** relative to the 0.12.1 source build. Elapsed time varied too much to establish a benefit from the library.

The import change lets workers read definitions on demand. With a library, it cut CPU time **7.5%** against `78d9f183` in the same experiment. [Checker profiles, intervals and reproduction](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-13-gdev-type-views/README.md) · [Raw measurements](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-13-gdev-type-views/results.jsonl)

### Squid 0.11.1 and 0.10.1 on Gdev

On a shared Ryzen 7 7800X3D, Squid 0.11.1 compiled all 340 Gdev modules to Wasm in **665 ms** from scratch, down from **873 ms** with 0.10.1. The median fell **23.8%** across 24 alternating pairs. Each cold build starts a new compiler with eight frontend workers and no artifact cache. The lighting edit and undo use that same process. All three include delivery of the Wasm bytes.

![Gdev elapsed times](https://raw.githubusercontent.com/mewhhaha/squid-lang/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-squid-0.11/gdev.svg)

| Elapsed ms | 0.10.1 median | 0.11.1 median | Median paired saving | 95% bootstrap interval | 0.11.1 faster |
|---|---:|---:|---:|---:|---:|
| Cold build | 872.6 | 664.8 | 193.4 | 184.0 to 207.6 | 24/24 |
| First lighting edit | 345.2 | 286.2 | 54.9 | 47.9 to 63.2 | 24/24 |
| Undo | 34.5 | 33.3 | 1.0 | -0.3 to 2.4 | 15/24 |

Each saving subtracts the new time from the old within a pair, then takes the median. Positive values favor 0.11.1. [Samples](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-squid-0.11/gdev.jsonl) · [Reproduction and checks](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-squid-0.11/README.md)

Building the 16 programs to native code took 52.9 ms of CPU time per program for Squid, 86.8 ms for Rust, 150.7 ms for Goose and 273.7 ms for C++ by geometric mean. [Native build chart](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-12-12-squid-0.11/suite1/compile_and_size.svg)

### Earlier measurements

- **6-kernel benchmark app (`squid_kernels.sq`):** `18.2 ms` cold `squidc-goose` (+ `5.7 ms` `wtime-aot`, `20.9 KiB` `.wasm`) vs `95.5 ms` `rustc -O3 wasm32` (**`5.2×` faster**, **`70×` smaller** than `1,468 KiB` `.wasm`) and `86.5 ms` `rustc -O3` native rlib.
- **16-benchmark Goose suite:** `31.1 ms` geomean cold build through native AOT with Squid 0.7.0, versus `70.4 ms` for `rustc -O`, `110.9 ms` for `goose + clang -O2`, and `205.7 ms` for `clang++ -O2`. [Release build samples](https://github.com/mewhhaha/squid-lang/blob/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements/2026-11-30-squid-0.7/results.json).
- **Anonymous internal 3D game project:** ~**69k LOC** of Squid across **263** source modules + **62** shader/data asset modules (**325 modules / 3,907 functions / `8.17 MB` `.wasm`**) — **~1.1–1.5 s** full cold build, **`32–53 ms`** Track 5 structural incremental edits (`10–16×` faster than fresh, `3.9–11.2 ms` backend replay, `6/6` bit-exact fresh parity), **`20.7 ms`** no-op/comment edit.
- **Synthetic 1M LOC scaling:** **~0.50 s** (**~2.0M LOC/s**).

---

## Suite 6: `bddicken/languages` Suite (Squid vs Goose, C, C++ & Rust)

On November 30, Squid beat Goose on `levenshtein` by 2.2%. Squid took 7.6% more time on `fibonacci`, 9.6% more on `loops(40)`, and 6.9% more on `hello-world`. Squid beat C on 3/4 workloads and C++ on 4/4. The table shows the best mean across three runs. For `hello-world` each run records median wall time over 100 launches. [Protocol](benchmarks/bddicken/README.md) · [Raw results](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-bddicken/results.json).

| Workload | Squid (ms) | Goose (ms) | C (ms) | C++ (ms) | Rust (ms) |
|---|---:|---:|---:|---:|---:|
| `fibonacci` | 47.22 | 43.88 | 49.23 | 52.14 | 42.04 |
| `loops` | 37.85 | 34.53 | 120.06 | 119.83 | 119.58 |
| `levenshtein` | 45.11 | 46.14 | 54.18 | 51.61 | 39.94 |
| `hello-world` | 0.383 | 0.359 | 0.295 | 0.642 | 0.361 |

![Four bddicken workloads](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-bddicken/bddicken_chart.svg)

---

## Suite 7: Programming-Language-Benchmarks (PLB) Suite (Squid vs Go, Rust, C, C++ & Node.js)

The post-0.4 full run covers 17 of 18 PLB workloads on the Ryzen 7 7800X3D. Squid was faster on 14 of 15 non-startup Go comparisons, with a 3.33× geometric mean speedup. All 35 official fixtures and all 17 full-input output comparisons passed. The table uses best process CPU time in milliseconds. Other CPU-intensive jobs were active on this host. In the separate seven-run check, Squid led Rust on spectral norm and C on n-body. Both rankings reversed in the full run. [Raw measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-plb-post-04/results.json)

| Workload | Squid | Go | Rust | C | C++ |
| --- | ---: | ---: | ---: | ---: | ---: |
| `nsieve` | 84.0 | 294.5 | 346.0 | 337.7 | 213.9 |
| `pidigits` | 385.1 | 936.9 | — | — | — |
| `spectral-norm` | 474.9 | 842.8 | 436.8 | 659.7 | — |
| `nbody` | 255.9 | 298.4 | 162.0 | 224.9 | 130.7 |
| `edigits` | 83.5 | 29.9 | — | — | — |

![PLB post-0.4 runtime](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-plb-post-04/plb_runtime.svg)

### Native `V128Shadow` loop carries, 64-bit SIMD shuffles, 16-slot affine BCE & 2-prime NTT `std/bigint` (29 November)

On the same Ryzen 7 7800X3D pinned to logical CPU 2 (with `wtime-aot` `9133131`), Squid now leads **15 of 15** non-startup PLB Go benchmarks and beats C++ `-O3 -march=native` on `nbody` even in strict standard Wasm 2.0 (zero `--relaxed-simd` flags, zero FMAs). All **35 official PLB fixtures** and **17/17 full-input stdout SHA-256s** pass. [Paired samples, static loop counts & binary hashes](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-plb-v128-ntt/results.json)

| Workload (CPU-2 paired medians, ms) | Previous Squid (`2026-11-29`) | New Squid | Fastest reference | Speedup vs ref |
| --- | ---: | ---: | --- | ---: |
| `edigits`, 100,000 digits (24 alternating runs) | 88.97 | **17.04** (`16.04` min) | Go `1.go` 19.01 (`18.52` min) | **1.12× faster** |
| `nbody`, 5M steps — strict Wasm 2.0 (24 rotating runs) | 238.40 | **122.95** (`116.84` min) | C++ `1.cpp` 133.30 (`121.73` min) | **1.08× faster** |
| `nbody`, 5M steps — `--relaxed-simd` control (24 rotating runs) | — | **115.73** (`107.86` min) | C++ `1.cpp` 133.30 (`121.73` min) | **1.15× faster** |
| `spectral-norm`, `n = 4,000` (12 alternating runs) | 422.0 | **225.46** | Rust `2.rs` 460.48 · Go 628.16 · C 697.24 | **2.04× vs Rust** |
| `mandelbrot`, `5,000 × 5,000` (6 alternating runs) | 1,077.0 | **330.23** | Go `1.go` 1,616.57 | **4.90× vs Go** |

What changed (all general compiler & standard-library improvements):

- **Native `V128Shadow` loop carries & `@simd.{f64x2,u64x2}.shuffle` (`compiler-goose/src/direct/function*.goose`, `std/simd.sq`):** Loop-carried `F64x2`/`U64x2`/SIMD tuple values stay in `v128` locals across iterations instead of materializing to scalar lanes, and 64-bit lane shuffles emit `i8x16.shuffle` directly. On `nbody`, static hot-loop instructions fell `430 → 216` (`171` with `--relaxed-simd`), stack references fell `260 → 46`, and `vpinsrq`/`vmovq` cross-domain transfers dropped to `0` while keeping paired `vsqrtpd ymm` (6-run all-reference check: Squid `--relaxed-simd` `113.86 ms`, Squid standard `130.51 ms`, C++ `134.51 ms`, Rust `167.40 ms`, C `199.47 ms`, Go `225.79 ms`). The same compiler change automatically cut `spectral-norm` in half (`422 → 225.46 ms`) and `mandelbrot` by `3.26×` (`1,077 → 330.23 ms`) with zero source changes to those benchmarks.
- **16-slot affine bounds hoisting (`compiler-goose/src/direct/function{,_control}.goose`) & 2-prime 60-bit Harvey/Shoup NTT `std/bigint.sq`:** Raising pre-loop affine BCE limits (`max_pre_nodes` `144 → 320`, affine bound tables `4`/`8 → 16`) eliminates all 10 bounds checks per butterfly in fused Radix-4 NTT loops. `std/bigint.sq` now provides exact 2-prime 60-bit fused Radix-4 Harvey/Shoup NTT (`mul`, `square`, `mul_pair`, reusable `NttPlan`), zero-allocation workspace Karatsuba, wraparound Newton-Raphson reciprocal division (`div_rem`, `fixed_div`), and `bit_slice`; `benchmarks/plb/squid/edigits.sq` uses `std/bigint` directly with a base-$10^{18}$ fractional binary-to-decimal tree and verified rounding-boundary fallback.

<details>
<summary>Previous 29 November carry-flag & gap-analysis baseline</summary>

### Carry propagation and paired square roots (29 November)

On the same Ryzen 7 7800X3D, each implementation ran 24 times on the same logical CPU. The order rotated through all six permutations of the two Squid builds and the fastest previous reference. Times below are median process CPU milliseconds. [Samples and binary hashes](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-plb-carry-simd/results.json)

| Workload | Previous Squid | New Squid | CPU time saved | Fastest reference |
| --- | ---: | ---: | ---: | ---: |
| `edigits`, 100,000 digits | 94.74 | 88.97 | 6.1% | Go 33.62 |
| `nbody`, 5 million steps | 259.68 | 238.40 | 8.2% | C++ 132.45 |

`U64.add_with_carry` and the handwritten multiplication loops produced byte-identical native libraries on each backend. The time saving in `edigits` came from reusing the carry flag set by x64 addition. With the original `nbody` source, the new compiler emitted two four-lane square roots and one two-lane square root on AVX2. The older x64 target kept five two-lane square roots and produced the same answer.

All 35 official fixtures and 17 full-input outputs passed. Eleven workloads produced identical native libraries. Of the other four workloads timed alongside the two above, `mandelbrot` had the largest reduction, from 1,329 to 1,077 ms across six runs per build. A separate 12-run comparison put `spectral-norm` at 422 ms for Squid and 445 ms for Rust. Squid won seven paired runs on this shared host. [Native compiler changes](https://github.com/mewhhaha/wtime/compare/8a33097...9133131)

#### Why Go and C++ still lead these two workloads

On 100,000 digits of `edigits`, final big-integer division took 28.4 ms in Squid and 7.5 ms in Go. Converting the resulting integer to decimal digits took another 22.3 and 6.6 ms respectively. Together those stages accounted for about 37 ms of the gap. Both stages repeatedly multiply large integers. In a separate CPU profile, 56% of Squid samples landed in one inner loop that multiplies and adds one 64-bit word at a time. Go's tuned assembly processes several words per loop iteration and uses two hardware carry chains on this CPU. With the library's assembly disabled, the same Go program took 46.9 ms overall, up from 30.5 ms. Compiling Squid's identical Wasm through wasm2c and Clang took 64.2 ms, down from 81.5 ms with wtime. Both the arithmetic library and native code generation contribute. [Phase timings, CPU samples and controls](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-plb-carry-simd/gap-analysis.json)

On five million `nbody` steps, the same C++ source took 130 ms with the usual build, 183 ms with floating-point contraction disabled, 207 ms with automatic vectorization disabled, and 250 ms with both disabled. Clang packs coordinate and velocity updates into vectors and combines multiplies and additions. The Squid loop still contained 125 scalar double multiplies and 260 static instructions referencing the stack, compared with 36 stack references in the C++ loop. Squid's identical Wasm took 159 ms through wasm2c and Clang with contraction disabled and 228 ms through wtime. These controls overlap. In particular, fused arithmetic can change rounding, although every configuration matched both printed energies on the full input. [Build flags, binary hashes and samples](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-plb-carry-simd/gap-analysis.json)

</details>

<details>
<summary>Earlier v0.4.0 results and implementation notes</summary>

Seventeen workloads (**17/18** of [`hanabi1224/Programming-Language-Benchmarks`](https://github.com/hanabi1224/Programming-Language-Benchmarks), adding pure-Squid **`regex-redux`** on `std/regex`, `U8x16` SIMD `fannkuch-redux`, and zero-rebind `knucleotide`) comparing **Squid** (`squidc-goose` `d2e92c0e` + `wtime-aot 0.1.17` `--guard-pages`, x64 native) against unmodified official PLB **Go (`1.27.4`)**, **Rust (`rustc -O -C lto=fat`)**, **C (`clang -O3`)**, **C++ (`clang++ -O3`)**, and **Node.js (`v26.13.1`, for `secp256k1`)** reference sources (`GOMAXPROCS=1`, `OMP_NUM_THREADS=1`). Best single-process CPU time (`helloworld`: median wall ms over 15 launches) and median peak RSS via [`measure_proc.c`](benchmarks/goose-suite/measure_proc.c); **100% official unittest pass (all 35 fixtures) + identical full-input stdout SHA-256 across all languages**. Across the 15 non-trivial Go problems, Squid runs **`2.54×` faster than Go on geomean CPU time** with **`1.50×` less RAM**, beating Go on **12/15** (`binarytrees`, `merkletrees`, `fannkuch-redux`, `fasta`, `lru`, `coro-prime-sieve`, `nbody`, `spectral-norm`, `mandelbrot`, `json-serde`, `knucleotide`, `regex-redux`), holds **#1 overall** against C/C++/Rust/Go on `binarytrees`, `merkletrees`, `fannkuch-redux`, `fasta`, and `knucleotide`, and beats Node.js on `secp256k1` by **`8.71×`** with **`16.0×` less RAM**. (Measured on 28 Nov under moderate background host load; earlier baselines are preserved in [`2026-11-28-plb/`](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-plb/results.json), [`2026-11-27-plb/`](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-27-plb/results.json), and [`2026-11-26-plb/`](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-26-plb/results.json).)

The subsequent [five-run measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-plb-digits-sieve/results.json) put Squid ahead on `nsieve` (62.9 ms, C++ 182.4 ms, Go 252.5 ms) and `pidigits` (311.2 ms, Go 740.1 ms). The full-suite chart below records the earlier implementations.

- **Details, fairness notes & runner:** [benchmarks/plb/README.md](benchmarks/plb/README.md) · **Raw JSON:** [`results.json`](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-plb-17/results.json)

![PLB Runtime](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-plb-17/plb_runtime.svg)

![PLB Peak Memory](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-plb-17/plb_memory.svg)

- **`helloworld`** (`QwQ`): **Squid `0.55 ms` CPU** (`3.8 MiB`, **`1.7×` faster CPU than Go** `0.94 ms`, **`2.1×` faster than C++** `1.18 ms`; C `0.43 ms`, Rust `0.52 ms`).
- **`nsieve`** (`12`, up to `40,960,000`): C++ `208.9 ms` (`8.8 MiB`), Go `367.6 ms` (`71.6 MiB`), C `375.2 ms` (`41.1 MiB`), **Squid `396.1 ms` (`42.9 MiB`)** (**beats Rust `403.2 ms`** with **`1.67×` less RAM than Go**).
- **`binarytrees`** (`18`, Mode-M/R workers + 1-level leaf peeling + right-spine TCO): **Squid `178.0 ms` (`21.1 MiB`, #1 overall)** — **`9.26×` faster than Go** (`1.65 s`, `43.6 MiB`, `2.1×` less RAM) and **`10.7×` faster than Rust `3.rs`** (`1.91 s`, `50.1 MiB`, `2.4×` less RAM).
- **`merkletrees`** (`17`, single `MNode` pool + Mode-M/R workers): **Squid `427.8 ms` (`17.9 MiB`, #1 fastest & #1 lowest RSS)** — **`1.90×` faster than Rust** (`812.0 ms`, `34.1 MiB`, `1.9×` less RAM) and **`2.55×` faster than Go** (`1.09 s`, `39.1 MiB`, `2.2×` less RAM).
- **`fannkuch-redux`** (`11`, paired even/odd `U8x16` `i8x16.swizzle` + lookahead): **Squid `984.7 ms` (`3.9 MiB`, #1 overall)** — **beats C++ `-O3` SSE `1.00 s`** (`4.0 MiB`), **`1.49×` faster than Go** (`1.46 s`, `5.6 MiB`), and **`1.66×` faster than Rust** (`1.63 s`, `2.2 MiB`).
- **`fasta`** (`2,500,000`, `25.4 MB`): **Squid `134.5 ms` (`4.9 MiB`, #1 fastest CPU)** — **beats Rust** (`149.8 ms`, `2.2 MiB`) and **`1.76×` faster CPU than Go** (`236.2 ms`, `15.9 MiB`, `3.2×` less RAM).
- **`pidigits`** (`8,000` digits): Go `math/big` `737.3 ms` (`8.5 MiB`) vs **Squid pure-`U64` base-`2^64` spigot via `U64.mul_wide` `1.22 s` (`4.1 MiB`, `2.1×` less RAM)**.
- **`lru`** (`1,000`, `3,000,000` ops, single `#[Node]` arena + `1 << k` masked BCE + branchless `and`/`or`): **Squid `62.4 ms` (`3.9 MiB`)** — **`3.86×` faster than Go** (`240.8 ms`, `5.5 MiB`).
- **`coro-prime-sieve`** (`4,000`): **Squid `11.0 ms` (`3.9 MiB`)** (iterative filter chain) vs Go `1.go` `849.5 ms` (`15.6 MiB`, 4,000 goroutines).
- **`nbody`** (`5,000,000` steps, `F32x4` `1/sqrt` + `F64x2` NR + `mass*mag` CSE): C++ `131.8 ms` (`4.2 MiB`), Rust `157.6 ms` (`2.2 MiB`), C `211.7 ms` (`2.1 MiB`), **Squid `235.6 ms` (`3.9 MiB`)** (**beats Go `250.0 ms`**).
- **`spectral-norm`** (`n = 4,000`, `F64x2` SIMD + NaN-canonicalization elision): Rust `440.2 ms` (`2.4 MiB`), **Squid `545.9 ms` (`3.9 MiB`)** (**`1.21×` faster than C `661.6 ms`**, **`1.30×` faster than Go `707.7 ms`**).
- **`mandelbrot`** (`5,000 × 5,000`, `4×F64x2` SIMD + NaN-canonicalization elision): **Squid `961.5 ms` (`7.9 MiB`)** — **`1.95×` faster than Go** (`1.87 s`, `7.8 MiB`).
- **`json-serde`** (`canada.json × 15`, `2.2 MiB` GeoJSON, `.rodata` MD5 tables + `--transport-mb 8` + Ryu `F64` formatter): **Squid `284.4 ms` (`53.0 MiB`)** — **`1.27×` faster than Go `361.1 ms`** with **`2.58×` less RAM** (`53.0 vs 136.7 MiB`) and bit-exact MD5 parity.
- **`edigits`** (`100,000` digits of $e$, binary splitting + zero-alloc base-$2^{64}$ Karatsuba + Newton reciprocal): Go `math/big` `21.4 ms` (`8.4 MiB`) vs **Squid pure-`U64` `87.0 ms` (`21.3 MiB`)** (SHA-256 `4fe52206ddccbe39`).
- **`knucleotide`** (`2500000_in`, `25.4 MB` FASTA, fused L1 flat 1..6-mer pass + zero-rebind `scan_hash_chunk` packed `#[U64]` hash table): **Squid `262.8 ms` (`54.1 MiB`, #1 overall)** — **`1.42×` faster than C `372.2 ms`** (`19.2 MiB`) and **`3.83×` faster than Go `1.01 s`** (`34.3 MiB`, 3-way SHA-256 `6401f1bd7ea9f530`).
- **`secp256k1`** (`2,000×` 256-bit EC scalar mults, unboxed 4×`U64` Solinas field arithmetic + GLV 4-bit windowed mixed Jacobian-affine Shamir's trick): **Squid `161.8 ms` (`3.9 MiB`)** — **`8.71×` faster than Node.js `1.41 s`** with **`16.0×` less RAM** (`3.9 vs 62.4 MiB`, SHA-256 `415ab8a5793866d3`).
- **`regex-redux`** (`2500000_in`, `25.4 MB` FASTA, pure-Squid `std/regex` precompiled flat byte-DFA + automatic `U8x16` SIMD prefiltering + ping-pong buffer reuse): **Squid `353.9 ms` (`103.8 MiB`)** — **`35.7×` faster than Go `12.62 s`** (`149.2 MiB`, **`1.44×` less RAM**, SHA-256 `9432e7e754e98f30`).

</details>

---

## Suite 8: Collection Families (`#[T]`, `%[T]`, `~[T]`) vs C++20 & Rust (`Vec`, `VecDeque`, `imbl::Vector`)

The fastest Squid collection led 12 of 12 workloads. All implementations agreed on each workload’s checksum. Times are in-process medians of 21 samples after five warmups on a Ryzen 7 7800X3D with concurrent CPU load. [Full measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-collections-deque/results.json)

The compiler stores qualifying arithmetic progressions as a starting value and a stride. On 200,000 scattered reads from such a sequence, `~[U32]` took 241.2 µs, down from 2.03 ms in the release baseline. C++ `vector` took 301.5 µs and Rust `Vec` took 334.0 µs. The 5,000 front insertions and 2,500 removals took 6.2 µs, against Rust `VecDeque` at 7.0 µs and C++ `deque` at 10.8 µs. Across 15 alternating comparisons, batching front removals cut the ordinary deque workload from 9.5 to 6.4 µs. Draining the same values from an explicit `Seq.ramp` fell from 1.08 ms to 16.5 µs using fresh instances on both compilers. [Paired measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-collections-deque/paired.json)

![Post-0.4 collection families](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-collections-deque/collections_cross_lang.svg)

<details>
<summary>Earlier v0.4.0 collection timings</summary>

Twelve workloads comparing Squid's three one-symbol storage families — **`#[T]`** (contiguous uniquely owned `Array T`), **`%[T]`** (automatic SoA & split-stream `Packed T`), and **`~[T]`** (reversible generative SIMD-RRB `Seq T` with FocusGap & packed leaves) on `squidc-goose` (`8bf76dff`) + `wtime-aot 0.1.17 --guard-pages` — against bit-exact native **C++20** (`clang++ 23.1.5 -O3 -march=native`: `std::vector`, `std::deque`, manual SoA / split-stream), **Rust** (`rustc 1.96.0-nightly -O`: `Vec`, `VecDeque`, manual SoA / split-stream), and **`imbl::Vector 6.1`** (Rust's persistent RRB-tree). Median of 11 samples (`CLOCK_MONOTONIC`); **12/12 bit-exact checksum parity**.

- **Details & runner:** [benchmarks/collections/README.md](benchmarks/collections/README.md) · **Raw JSON:** [`results.json`](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-collections/results.json) (previous Nov 27 baseline preserved in [`2026-11-27-collections/`](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-27-collections/results.json))

![Squid 3-way Collection Families](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-collections/collections_3way.svg)

![Cross-Language Collections Benchmark](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-collections/collections_cross_lang.svg)

| Workload | Squid `#[T]` | Squid `%[T]` | Squid `~[T]` | C++20 `-O3 native` | Rust `-O` | Rust `imbl::Vector` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1. `flat_scan` (100k + 10× sum) | **`45.2 µs`** (#1) | **`46.9 µs`** | **`85.5 µs`** | `51.5 µs` vec / `545 µs` deque | `84.1 µs` Vec / `539 µs` VecDeque | `3.23 ms` (**~[] 37.8×**) |
| 2. `random_index` (200k / 100k) | **`274.1 µs`** (#1) | — | **`2.03 ms`** | `343.8 µs` vec / `484 µs` deque | `297.7 µs` Vec / `323 µs` VecDeque | `3.63 ms` (**~[] 1.79×**) |
| 3. `skewed_sum` (100k 99%/1% 64B × 20) | `1.88 ms` (`10.1 MiB`) | **`288.9 µs`** (#1, `4.0 MiB`) | **`976.7 µs`** (`4.0 MiB`) | `2.93 ms` vec / `546 µs` split* | `1.27 ms` Vec / `586 µs` split* | `4.40 ms` (**~[] 4.50×**) |
| 4. `wide_soa` (100k 72B × 80 2-col) | `5.21 ms` | **`667.2 µs`** (#1) | **`1.67 ms`** | `7.14 ms` AoS / `3.14 ms` SoA* | `4.86 ms` AoS / `3.16 ms` SoA* | `12.07 ms` (**~[] 7.23×**) |
| 5. `reverse_ops` (100× rev + range, 100k) | `4.54 ms` | — | **`80.2 µs`** (#1) | `4.42 ms` vec (**~[] 55.1×**) | `1.08 ms` Vec (**~[] 13.5×**) | `187.8 ms` (**~[] 2,341×**) |
| 6. `generative_1m` (1M ramp + edit + slice) | **`65.2 µs`** | — | **`7.5 µs`** (#1, `128 KiB`) | `279.1 µs` vec (**~[] 37.4×**) | `550.8 µs` Vec (**~[] 73.4×**) | `7.29 ms` (**~[] 976×**) |
| 7. `snapshot_cow` (2,000× CoW edit, 50k) | `6.35 ms` | — | **`933.7 µs`** (#1) | `5.93 ms` vec (**~[] 6.35×**) | `5.77 ms` Vec (**~[] 6.18×**) | `1.42 ms` (**~[] 1.53×**) |
| 8. `cursor_insert` (2,000 mid inserts, 20k) | `7.33 ms` | — | **`30.1 µs`** (#1) | `860 µs` vec / `1.59 ms` deque (**29–53×**) | `764 µs` Vec / `783 µs` VecDeque (**25–26×**) | `48.36 ms` (**~[] 1,605×**) |
| 9. `front_deque` (5k push + 2.5k pop front) | `8.44 ms` | — | **`6.3 µs`** | `651 µs` vec / `8.2 µs` deque (**~[] 1.30×**) | `710 µs` Vec / **`6.2 µs`** VecDeque | `44.8 µs` (**~[] 7.05×**) |
| 10. `split_concat` (500× rotations, 50k) | `34.74 ms` | — | **`1.46 ms`** (#1) | `1.65 ms` vec (**~[] 1.13×**) | `1.61 ms` Vec (**~[] 1.11×**) | `8.26 ms` (**~[] 5.66×**) |
| 11. `frozen_span` (500× slice+rev+sum, 100k) | `24.71 ms` | — | **`134.9 µs`** (#1) | `1.52 ms` vec (**~[] 11.3×**) | `2.04 ms` Vec (**~[] 15.1×**) | `20.62 ms` (**~[] 153×**) |
| 12. `packed_sum_cow` (1k× CoW 50k 64B sum) | `74.41 ms` | — | **`748.0 µs`** (#1, `4.7 MiB`) | `80.64 ms` vec (`10.8 MiB`, **108×**) | `78.04 ms` Vec (`9.3 MiB`, **104×**) | `1.52 ms` (**~[] 2.03×**) |

<sub>*C++/Rust manual split-stream & SoA are hand-written multi-vector structures; Squid `%[T]` and `~[T]` generate them automatically from a single type symbol. Squid finishes **#1 fastest overall on 11/12 workloads** (with `front_deque` `~[T]` improved `5.97×` from `37.6 → 6.3 µs`, now beating C++ `std::deque` `8.2 µs` and within `0.1 µs` of Rust `VecDeque` `6.2 µs`), **`%[T]` beats hand-written C++20/Rust manual split-stream (`1.89×–2.03×`) and manual SoA (`4.70×–4.73×`)**, and **`~[T]` sweeps `imbl::Vector` 12/12** (by `1.53×`–`2,341×`).</sub>

</details>

---

## LangArena direct Wasm

In the November 30 Node/V8 run, Squid led on four of six bounded pairs with default builds. `crc32` took **112.20 ms vs 81.33 ms** and the F32 Mandelbrot control was effectively tied at **31.30 ms vs 31.32 ms**. Goose hit its activation-stack limit on merge sort with its default memory setting. With Goose's Wasm memory maximum increased from 16 MiB to 256 MiB, merge sort matched the reference checksum and Squid led at **129.71 ms vs 433.27 ms**. [Bounded timings, test profile, and reproduction](benchmarks/goose/README.md#november-30-2026-runtime).

---

## HTTP server case study

Static Web Server 2.44.0 with Squid URL path handling reached 71,737 requests/s for 1 KiB files at 32 clients and 62,766 for mixed files. Upstream Rust reached 73,690 and 63,955. The paired throughput gap stayed within 3% across all three workloads. Both builds use the same Hyper and Tokio code. [Case study, source and raw results](benchmarks/http-server/README.md)

The profiled file-region snapshot used **19–20% less mixed CPU** than cached SWS and **9.5–9.8% less peak RSS** than uncached SWS in the latest repeats. Uncached SWS kept lower mixed p99, and the matched Rust trie used **0.5–1.2% less CPU** on mixed traffic. In the slowest sampled requests under separate diagnostic runs, the server handed off the response in about **5–6 µs** after preparation. Bytes then waited roughly **0.9–1.9 ms** for the client's first read to return. [Scored comparisons](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#worker-placement-and-response-latency) · [Socket timing](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#first-write-and-client-receive-timing)

Caching confirmed misses in an immutable snapshot saved **2.3–2.5% mixed CPU** in the maintained runner and **1.8–1.9%** on the profiled file-region host. The maintained runner's mixed p99 rose **1.4–10.8%**. The cache is optional and applies equally to both snapshot engines. [Miss-cache comparisons](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#confirmed-misses-in-immutable-snapshots)

Disabling garbage collection in the load client cut mixed p99 by **47–48%** for the profiled Squid snapshot and **47–50%** for the matched Rust trie. These diagnostic runs used the original request plan and client binary. The scored comparisons used the default collector. [Collector and lookup experiments](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#client-garbage-collection-and-snapshot-lookup)

At an offered **45,000 requests/s** with the same Go HTTP transport, Squid's mixed request p99 was **15.8–28.2% lower** than uncached SWS and ranged from **7.6% lower to 11.4% higher** than matched Rust. Every server completed the same 60,000 requests. The scored comparisons use the closed-loop driver. [Fixed-rate measurements](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/http-server/SNAPSHOT.md#a-bounded-route-cache-and-a-fixed-request-rate)

## CLI case study with ripgrep

On Linux 6.12 dense source search (`return`, 9,758 files, 4 workers, warm tmpfs), selecting two low-frequency anchor bytes via `memchr`'s byte-frequency table, dispatching short needles (`<= 16 B`) once per packet into a call-free SIMD confirmation loop, gating offset prediction on misses, and reusing each confirmed 16-byte load for in-window newline detection cut copied Squid CPU by **3.4–3.5%** and wall time by **4.1–6.7%** versus the previous copied scanner across two 15-round four-core placements (and cut candidate-verification userspace cycles by **62.1%**, `2,784 → 1,056`). Against direct-read matched Rust, dense source ran at **−0.9% to +3.1% CPU** and **−1.8% to +0.3% wall** (`81.64 / 86.27 ms` vs `79.42 / 85.16 ms` CPU), while leading `rg --mmap` by **56–58% CPU** and `rg --no-mmap` by **37–38% CPU** with **85–86% less peak RSS**. Direct Rust still led four-worker filename search by **3.5–4.8% CPU** (`−2.9%` to `−9.3%` Squid wall). [Source-tree measurements and witnesses](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#ranked-byte-pairs-and-lf-reuse-on-the-source-tree) · [Raw samples](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/ranked-short-lf-results.json)

The read-only window runner cut sparse-log CPU by **23–27%** and dense-log CPU by **21–22%** versus copied Squid. It leads both stock ripgrep modes on the log workloads. Independently optimized Rust still leads on sparse CPU and can lead on dense CPU, while direct Rust uses less peak memory on both logs. [Current windowed results](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#read-only-file-windows-in-the-runner)

Bounded newline scans and ThinLTO cut another **1.4–3.1% CPU** and **3.8–6.4% peak RSS** across the two logs. The new build led stock ripgrep on CPU, wall time, and peak RSS. Prefaulted Rust still used less CPU on dense logs, and direct-read Rust used less peak RSS on both. [Matched repeats and witnesses](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#bounded-newline-scans-with-thinlto)

The direct filename reader caps each worker's input window at 64 KiB, cutting peak RSS by **12–13%** on the scored source search. Sending eight first windows per guest call saved a further **5.3–5.4% CPU** and **4.5–6.2% wall time** on filenames. Squid used **1.7–2.2% more CPU** and **1.3–2.9% more peak RSS** than Rust with the same batched output. On sparse-log counts, Squid used **1–4% less wall time** and **14–21% more CPU** than mapped ripgrep in two paired repeats. Prefaulted matched Rust led both log workloads on CPU. [Filename batching](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#batching-the-first-window-of-each-file) · [Host-span reproducers](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#filename-buffer-and-borrowed-input)

Masked SIMD confirmation and repeated line offsets cut dense-log CPU by **6–7%** and wall time by **5–6%** across two 23-round repeats. Squid led direct-read Rust on dense-log CPU by **3–5%**. Mapped Rust still led both log workloads on CPU. A bounded mapping prototype measured **2–7%** lower sparse-log CPU than mapped stock ripgrep and isolated the guest's repeated mapping overhead. [Current results and mapping profile](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#short-literal-confirmation-and-repeated-line-offsets)

Native SSE2 byte masks cut C-backend CPU by **18–53%** across the original six literal-search workloads with identical Wasm. With 2 MiB file windows the C prototype came within 1% of ordinary mapped Rust on dense-log CPU. It used about **4% more** than the fastest measured Rust arm on dense logs and **11–14% more** on sparse logs. [C-backend and mapping results](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#native-byte-masks-in-the-c-backend)

A Squid SIMD literal scanner that reuses its guest input packets led both stock ripgrep 16.0.0 modes on all six workloads by paired wall time. It finished 7–10% sooner than mapped ripgrep on sparse logs across two runs and used 13–16% more CPU there. Matched Rust controls and both file input modes quantify the scan and transport cost. [Case study, reproduction and raw data](benchmarks/ripgrep/README.md)

Using Wasm trailing-zero counts for byte masks cut dense-log CPU from **29.42 ms to 24.22 ms** in a paired repeat. Matched Rust took **21.94 ms**. In the follow-up wall-time suite, Squid led stock ripgrep on five workloads and trailed it on sparse logs. All six output hashes matched. [Trailing-zero follow-up](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#trailing-zero-follow-up)

Proving inferred scanner calls are allocation-free cut sparse-log CPU by **4–5%** across two repeats. Squid still led stock ripgrep on five workloads by paired wall time. Matched Rust's mapped reader led both log workloads. [Allocation-free scan loops](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/ripgrep/README.md#allocation-free-scan-loops)

## CSV, game replay, thumbnails, and Git pack case studies

The streaming CSV parser uses one owned bucket table. It took **0.93 ms** on 20,000 rows and **5.22 ms** on 200,000 rows in the current suite. Streaming Rust took **1.48 ms** and **10.54 ms**, and qsv took **17.02 ms** and **38.35 ms**. Every arm produced the same sorted counts. [CSV measurements](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#owning-the-csv-group-table)

The forward pack scan uses fixed-width copies when both slices have enough room. It cut paired CPU by **0.30–0.92%** in the first separately linked comparison and cut wall time by **0.19–0.57%** in the 43-round confirmation. Squid led Git and Gitoxide on CPU, wall time, and peak RSS on both packs. It used **1.9–2.3% more CPU** than the strongest measured matched Rust build and about **3% more peak RSS** on the larger pack. The earlier single-pass experiment with Wtime's checked host destination lowered the larger pack's delta stage from **4.53 ms to 3.80 ms**. Every arm emitted the same Git v2 index. [Pack measurements](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#fixed-width-copies-when-the-slices-have-room) · [Host-destination experiment](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/pack-host-rw-results.json)

Stable rows and a reusable checkpoint buffer cut paired Squid replay CPU by **9–12%** across the two tapes. Squid used **14–15% less CPU** than the fastest Bevy reference on the 118-entity tape and **about 60% less** on the 3,776-entity tape. It led both in wall time and peak RSS. Every checkpoint matched byte for byte. [Replay measurements](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#stable-rows-and-reusable-checkpoints)

Fusing the `4×`/`8×` vertical strips with hoisted `for ever:` SIMD windows, scoping the thumbnail guest per photo, and encoding smallest scales first cut paired resize time by **31–33%** and peak RSS by **18%** versus the prior Squid build across two 15-round pinned-core sweeps. On CPU 7, Squid took **241.74 ms** (**22.70 MiB** RSS) versus **261.17 ms** (**90.90 MiB**) for full-frame SIMD Rust, **256.32 ms** (**24.88 MiB**) for 256-row streaming Rust, and **281.47 ms** (**22.66 MiB**) for 32-row streaming Rust. Across both cores, Squid used **6.2–6.4% less CPU** than full-frame Rust, **2.1–5.4% less** than 256-row Rust (with **8.7–8.8% less peak RSS**), and **13.5–13.9% less** than 32-row Rust (within **+0.02–0.19% peak RSS**). All nine scored PNGs plus 729 edge/format outputs matched byte for byte. [Thumbnail measurements](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/README.md#fused-simd-filters-and-matched-streaming-controls) · [Raw samples and witnesses](https://github.com/mewhhaha/squid-lang/blob/1c93c4653744fdc881534beeef732dc2e4faeb8c/benchmarks/case-studies/thumbnail-fused-simd-results.json)

## Regression & Boundary Suites

Additional specialized suites and historical measurement archives live under [`benchmarks/`](benchmarks/):

- **Checked array & grid workloads (Wasmtime):** [benchmarks/checked-grid/README.md](benchmarks/checked-grid/README.md)
- **WebAssembly runtime representation boundaries:** [benchmarks/runtime-boundaries/README.md](benchmarks/runtime-boundaries/README.md)
- **Earlier `wtime-aot` baselines & compiler micro-measurements:** [`benchmarks/evidence/measurements/`](https://github.com/mewhhaha/squid-lang/tree/7bc7d3681637847fbfa5d72d5ebeb051ca3ef1e8/benchmarks/evidence/measurements) (`2026-11-26-rust-and-bevy-ecs-wtime-0.1.7.json`, `2026-11-26-rust-and-bevy-ecs-wtime-0.1.6.json`, `2026-11-25-rust-and-bevy-ecs-wtime-0.1.3.json`, `2026-11-24-rust-and-bevy-ecs.json`).
