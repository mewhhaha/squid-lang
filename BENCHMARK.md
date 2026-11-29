# Squid Benchmarks

Unified index of all recorded Squid benchmark suites, charts, and exact measurements on **AMD Ryzen 7 7800X3D (8C / 16T, Linux `x86_64`)**. Every cross-language workload verifies **bit-exact checksum parity** across implementations.

- [Suite 1: 16-Benchmark Cross-Language Suite (Squid vs Goose, Rust & C++)](#suite-1-16-benchmark-cross-language-suite-squid-vs-goose-rust--c)
- [Suite 2: Compute, Memory & Auto-SIMD Kernels (Squid vs Rust `-O3`, Default & `--wasm3`)](#suite-2-compute-memory--auto-simd-kernels-squid-vs-rust--o3-default---wasm3)
- [Suite 3: AoS Record SIMD, Multi-Core Isolated Guests & Persistent `#process`](#suite-3-aos-record-simd-multi-core-isolated-guests--persistent-process)
- [Suite 4: Ink ECS (Squid `#process`) vs Bevy ECS 0.20.1 (Native Rust)](#suite-4-ink-ecs-squid-process-vs-bevy-ecs-0201-native-rust)
- [Suite 5: Compiler Cold Build, Incremental Edit & Scaling](#suite-5-compiler-cold-build-incremental-edit--scaling)
- [Suite 6: `bddicken/languages` Suite (Squid vs Goose, C, C++ & Rust)](#suite-6-bddickenlanguages-suite-squid-vs-goose-c-c--rust)
- [Suite 7: Programming-Language-Benchmarks (PLB) Suite (Squid vs Go, Rust, C & C++)](#suite-7-programming-language-benchmarks-plb-suite-squid-vs-go-rust-c--c)
- [Suite 8: Collection Families (`#[T]`, `%[T]`, `~[T]`) vs C++20 & Rust (`Vec`, `VecDeque`, `imbl::Vector`)](#suite-8-collection-families-t-t-t-vs-c20--rust-vec-vecdeque-imblvector)
- [Regression & Boundary Suites](#regression--boundary-suites)

---

## Suite 1: 16-Benchmark Cross-Language Suite (Squid vs Goose, Rust & C++)

Full mirror of Goose's 16-benchmark main suite at **medium** size across **88 implementations** (**100% bit-exact stdout parity**): **Squid** (`squidc-goose` `e508d586` with native `U8`/`I32`/`U64`/`I64`/`F64`, `F64x2`/`U64x2`/`U8x16`/`I16x8` unboxed `v128` SIMD, 16-wide `i32` / 8-wide `i64` `for`-in SIMD reductions & fast counted range-push fill, whole-program unobservable-NaN canonicalization elision, Mode-4 `v128` wide-float recursive worker ABI + shared `v128.store` packing, direct `.rodata` constant tables & literal appends, recursive SCC Mode-R/Mode-M descriptor workers with `no_scope_alloc` elision, right-spine associative TCO, 1-level leaf peeling, and external direct worker dispatch, wide-aggregate leaf inlining, hoisted loop `CheckedGrow`/`CheckedArray` checks, masked/2-pointer/affine bounds hoisting with zero-duplication `mask == len - 1` proofs, proven `knownMutable` & non-resizing `own`-helper preservation, stack-backed top-level `Array.with_capacity`, `OP_br_table`, boxed-array direct projection & subfield updates, function-exit reclamation, boxed-return FBIP reuse, cross-function closure specialization, byte/alignment packing, skewed sum outlining, and scalar-packed `DirectArray` stack/register inlining + `wtime-aot 0.1.11` x64 `--guard-pages`), **Goose** (`d5ae5bb` + `clang 23.1.5 -O2`), **C++20** (`clang++ 23.1.5 -O2`, idiomatic & expert), and **Rust** (`rustc 1.96.0-nightly -O -C codegen-units=1`, idiomatic & arena/expert).

- **Best of 3 runs** (2 discarded warmups) measuring single-process CPU time (`ru_utime + ru_stime`) and exact per-child peak RSS (`ru_maxrss`) via [`measure_proc.c`](benchmarks/goose-suite/measure_proc.c) (`posix_spawnp` + `wait4`).
- **Details & diagnosis:** [benchmarks/goose-suite/README.md](benchmarks/goose-suite/README.md) · **Raw JSON:** [`results.json`](benchmarks/evidence/measurements/2026-11-27-goose-suite/results.json) (previous Nov 26 baseline preserved in [`2026-11-26-goose-suite/`](benchmarks/evidence/measurements/2026-11-26-goose-suite/results.json); later Batch 6 + Batch D check on `8bf76dff` further reduced `scene` peak RSS `57.5 → 41.5 MiB` (`-28%`, `0.834×` RSS geomean), `respond` `183.9 → 169.7 ms`, and `calc` `179.6 → 177.9 ms` — full Suite 1 chart refresh is held for an idle host without concurrent 3D workloads)

![16-Benchmark Suite Summary](benchmarks/evidence/measurements/2026-11-27-goose-suite/summary_overview.svg)

### Geometric Means Across All 16 Benchmarks

- **Runtime (vs C++ expert = `1.00×`, lower is better):** Goose **`0.89×`**, C++ expert **`1.00×`**, Rust expert **`1.03×`**, **Squid (`wtime-aot 0.1.11` x64 `--guard-pages`) `1.07×`** (down from `1.10×`, `2.07×` on Nov 26, and `2.90×` earlier — **`0.56×` of idiomatic C++** at `1.91×` = **`1.79×` faster**, **`0.63×` of idiomatic Rust** at `1.70×` = **`1.60×` faster**, within **`3.4%`** of Rust expert; excluding `particles`, **`1.13×` C++ expert / `1.28×` Goose**). Squid beats idiomatic C++ on **14/16** benchmarks (`sum`, `push`, `strlist`, `records`, `tree`, `interp`, `graph`, `words`, `particles`, `sexp`, `lru`, `scene`, `calc`, `bintrees`), beats idiomatic Rust on **14/16** (`sum`, `strlist`, `records`, `tree`, `interp`, `graph`, `words`, `particles`, `sexp`, `lru`, `scene`, `calc`, `bintrees`, `respond`), beats **Rust expert** on **7/16** (`sum`, `strlist`, `records`, `graph`, `words`, `particles`, `bintrees`), beats **C++ expert** on **5/16** (`sum` `44.1 vs 48.5 ms`, `push` `43.5 vs 43.8 ms`, `records` `110.6 vs 119.0 ms`, `particles` `83.2 vs 186.8 ms`, `bintrees` `65.0 vs 82.7 ms`), beats **Goose** on **2/16** (`sum` `44.1 vs 50.8 ms`, `particles` `83.2 vs 198.0 ms`), and finishes **#1 fastest overall** on **2/16** (`sum`, `particles`).
- **Peak Memory (exact per-process RSS vs C++ expert = `1.00×`, lower is better):** Goose **`0.73×`**, **Squid `0.87×`** (down from `1.03×` on Nov 26, **#2 lowest peak memory in the suite** — ahead of Rust expert **`0.88×`**, C++ expert **`1.00×`**, Rust idiomatic **`1.13×`**, and C++ idiomatic **`1.32×`**). Squid beats idiomatic C++ on **14/16**, C++ expert on **11/16**, idiomatic Rust on **8/16**, Goose on **6/16**, achieves **#1 lowest RSS of every language** on `strlist` (`43.4 MiB`), `words` (`79.6 MiB`), and `sexp` (`109.2 MiB`), and cuts `sum` (`129.3 → 64.9 MiB`) and `tree` (`61.1 → 27.9 MiB`) peak RSS in half via `Array.with_capacity`.
- **Cold Compile Time (geomean full build to native binary / `.so`):** **Squid `27.5 ms`** (`18.6 ms` `squidc-goose` + `8.9 ms` `wtime-aot`, `24.6–32.1 ms` range, **`5.6–17.4 KiB`** `.wasm`) — **`8.2×` faster than C++** (`225.9 ms`), **`4.5×` faster than Goose** (`123.7 ms`), and **`3.2×` faster than Rust** (`87.9 ms`).

### Runtime Charts & Per-Benchmark Results (ms)

![Runtime: Benchmarks 1–8](benchmarks/evidence/measurements/2026-11-27-goose-suite/runtime_part1.svg)

![Runtime: Benchmarks 9–16](benchmarks/evidence/measurements/2026-11-27-goose-suite/runtime_part2.svg)

### Peak Memory Charts (MiB)

![Peak Memory: Benchmarks 1–8](benchmarks/evidence/measurements/2026-11-27-goose-suite/memory_part1.svg)

![Peak Memory: Benchmarks 9–16](benchmarks/evidence/measurements/2026-11-27-goose-suite/memory_part2.svg)

### Compile Speed & Squid `.wasm` Size Chart

![Compile Speed & Squid Wasm Size](benchmarks/evidence/measurements/2026-11-27-goose-suite/compile_and_size.svg)

### Complete Per-Benchmark Numbers (`medium` size)

- **`sum`** (`N = 16,000,000`) — Time: **Squid `44.1 ms` (#1 fastest overall)** (**beats C++ exp `48.5 ms` by `1.10×`**, **Rust `50.1 ms` by `1.14×`**, **Goose `50.8 ms` by `1.15×`**, **C++ id `54.7 ms` by `1.24×`**) · RSS: **Squid `64.9 MiB`** (ties C++ exp `64.9`, beats Goose `65.2` & C++ id `69.0`), Rust `63.5` · Compile: Squid `25.5 ms` (`18.5 + 7.1`, `5.6 KiB` `.wasm`).
- **`push`** (`N = 16,000,000`) — Time: **Squid `43.5 ms`** (**beats C++ exp `43.8 ms`**, **1.16× vs C++ id `50.4 ms`**), Goose `37.2 ms`, Rust `39.9 ms` · RSS: Squid `126.9 MiB` (beats Goose `127.0`, C++ exp `128.0` & C++ id `134.6`), Rust `126.5` · Compile: Squid `26.9 ms` (`18.6 + 8.2`, `6.9 KiB`).
- **`strlist`** (`N = 2,000,000`) — Time: **Squid `76.0 ms`** (**beats Rust exp `84.2 ms` by `1.11×`**, **1.45× vs C++ id `110.3 ms`**, **1.87× vs Rust id `141.8 ms`**), C++ exp `74.1 ms`, Goose `75.0 ms` · RSS: **Squid `43.4 MiB` (#1 lowest overall)**, Goose `57.4`, Rust exp `59.2`, C++ exp `59.9`, C++ id `108.3`, Rust id `136.0` · Compile: Squid `25.7 ms` (`17.5 + 8.1`, `6.6 KiB`).
- **`records`** (`N = 4,000,000`) — Time: **Squid `110.6 ms`** (**beats C++ exp `119.0 ms` by `1.08×`**, **1.48× vs C++ id `163.6 ms`**, **1.42× vs Rust `157.5 ms`**), Goose `105.6 ms` · RSS: Squid `73.8 MiB` (**2.66× vs C++ id**, **2.12× vs Rust**), Goose `39.2`, C++ exp `100.5`, Rust `156.1`, C++ id `196.5` · Compile: Squid `25.2 ms` (`17.2 + 8.0`, `7.2 KiB`).
- **`tree`** (`depth = 20`) — Time: **Squid `32.0 ms`** (**2.63× vs C++ id `84.2 ms`**, **2.36× vs Rust id `75.5 ms`**), Goose `24.1 ms`, C++ exp `24.3 ms`, Rust exp `25.3 ms` · RSS: **Squid `27.9 MiB`** (ties C++ exp `27.9 MiB`, **2.43× vs C++ id**), Goose `26.2`, Rust exp `26.4`, Rust id `65.9`, C++ id `67.7` · Compile: Squid `26.4 ms` (`18.3 + 8.0`, `6.8 KiB`).
- **`interp`** (`depth = 20`) — Time: **Squid `10.5 ms`** (**1.17× vs C++ id `12.3 ms`**, **1.44× vs Rust id `15.1 ms`**), Goose `8.0 ms`, C++ exp `8.2 ms`, Rust exp `9.6 ms` · RSS: Squid `8.0 MiB` (beats C++ exp `9.9` & Rust id `11.2`), Goose `4.1`, Rust exp `7.7`, C++ id `13.1` · Compile: Squid `26.6 ms` (`18.8 + 7.8`, `6.8 KiB`).
- **`graph`** (`V = 500,000`) — Time: **Squid `85.4 ms`** (**beats Rust exp `85.9 ms`**, **2.04× vs C++ id `174.5 ms`**, **1.76× vs Rust id `149.9 ms`**), Goose `73.7 ms`, C++ exp `83.6 ms` · RSS: Squid `57.3 MiB` (ties C++ exp `57.3`, beats Goose `58.6`), Rust exp `55.8`, C++ id `51.7`, Rust id `51.0` · Compile: Squid `24.6 ms` (`16.9 + 7.7`, `8.2 KiB`).
- **`words`** (`N = 4,000,000`) — Time: **Squid `195.3 ms`** (**beats Rust exp `195.8 ms`**, **1.47× vs C++ id `287.5 ms`**, **1.31× vs Rust `HashMap` `256.5 ms`**), Goose `129.4 ms`, C++ exp `185.8 ms` · RSS: **Squid `79.6 MiB` (#1 lowest overall, 1.86× vs C++ id)**, Goose `138.2`, Rust id `142.4`, C++ id `148.4`, Rust exp `171.5`, C++ exp `194.5` · Compile: Squid `28.3 ms` (`18.4 + 9.9`, `8.9 KiB`).
- **`particles`** (`N = 1,000,000`) — Time: **Squid SoA 4-wide SIMD `83.2 ms` (#1 fastest overall)** — **`2.25×` faster than C++ exp** `186.8 ms`, **`2.27×` faster than Rust** `188.6 ms`, **`2.38×` faster than Goose** `198.0 ms`, and **`2.66×` faster than C++ id** `220.9 ms` · RSS: Squid `26.5 MiB` (beats C++ `26.8`), Goose `25.4`, Rust `25.4` · Compile: Squid `28.8 ms` (`19.7 + 9.1`, `9.4 KiB`).
- **`sexp`** (`N = 100,000`) — Time: **Squid `556.1 ms`** (**2.11× vs C++ id `1,173.6 ms`**, **1.57× vs Rust id `872.8 ms`**), Goose `428.1 ms`, Rust exp `459.0 ms`, C++ exp `460.5 ms` · RSS: **Squid `109.2 MiB` (#1 lowest overall, 5.77× vs C++ id)**, Goose `128.0`, Rust exp `225.8`, C++ exp `290.1`, Rust id `481.6`, C++ id `630.5` · Compile: Squid `30.0 ms` (`19.6 + 10.4`, `11.8 KiB`).
- **`lru`** (`N = 8,000,000`) — Time: **Squid `192.0 ms`** (**4.25× vs C++ id `815.6 ms`**, **1.57× vs Rust id `300.8 ms`**), Goose `127.0 ms`, C++ exp `139.9 ms`, Rust exp `145.4 ms` · RSS: Squid `38.9 MiB` (**1.95× vs C++ id**, beats Rust id `44.6`), Goose `34.1`, Rust exp `34.4`, C++ exp `36.9`, C++ id `75.7` · Compile: Squid `28.0 ms` (`18.2 + 9.8`, `10.9 KiB`).
- **`scene`** (`depth = 14`) — Time: **Squid `59.9 ms`** (**1.50× vs C++ id `89.6 ms`**, **1.39× vs Rust id `83.4 ms`**), Goose `44.8 ms`, Rust exp `46.3 ms`, C++ exp `49.2 ms` · RSS: Squid `57.5 MiB`, Rust exp `31.6`, Goose `32.2`, C++ exp `34.9`, Rust id `42.0`, C++ id `42.9` · Compile: Squid `27.1 ms` (`18.4 + 8.7`, `9.5 KiB`).
- **`calc`** (`N = 400,000`) — Time: **Squid `179.6 ms`** (**2.22× vs C++ id `399.5 ms`**, **1.18× vs Rust id `212.8 ms`**), Rust exp `117.0 ms`, C++ exp `123.0 ms`, Goose `127.0 ms` · RSS: Squid `3.9 MiB` (beats C++ `4.1–4.3`), Goose `2.2`, Rust `2.4–2.5` · Compile: Squid `32.1 ms` (`19.9 + 12.2`, `17.4 KiB`).
- **`bintrees`** (`depth = 17`) — Time: **Squid `65.0 ms`** (**beats C++ exp `82.7 ms` by `1.27×`**, **beats Rust exp `74.0 ms` by `1.14×`**, **7.49× vs C++ id `487.0 ms`**, **8.94× vs Rust id `581.2 ms`**), Goose `51.1 ms` · RSS: Squid `11.2 MiB` (**1.79× vs C++ id**, beats C++ exp `11.8 MiB`), Goose `8.4`, Rust exp `8.6`, Rust id `18.3`, C++ id `20.0` · Compile: Squid `26.6 ms` (`18.2 + 8.4`, `8.0 KiB`).
- **`respond`** (`N = 400,000`) — Time: **Squid `183.9 ms`** (**1.39× vs Rust DTO `254.8 ms`**), Goose stream `113.2 ms`, C++ stream `132.2 ms`, Rust stream `160.5 ms`, C++ DTO `176.7 ms` · RSS: Squid `4.0 MiB` (beats C++ stream `4.1`), Goose `2.2`, Rust `2.4–2.5` · Compile: Squid `31.5 ms` (`19.6 + 11.9`, `10.8 KiB`).
- **`blur`** (`W = 2,048`) — Time: **Squid 16-wide `U8x16`/`I16x8` SIMD `29.7 ms`** (down `4.02×` from Nov 26 `119.3 ms`), Goose `18.6 ms`, Rust `20.7–21.6 ms`, C++ `21.0–23.9 ms` · RSS: **Squid `11.9 MiB`** (beats C++ id `12.1`), Rust `10.4–10.5`, Goose `11.3`, C++ exp `11.8` · Compile: Squid `27.9 ms` (`19.2 + 8.6`, `8.1 KiB`).

---

## Suite 2: Compute, Memory & Auto-SIMD Kernels (Squid vs Rust `-O3`, Default & `--wasm3`)

Six compute, memory, sorting, and `spark` auto-SIMD kernels comparing **Squid** (`squidc-goose` `e508d586` → `wtime-aot 0.1.11` `x64-v4 --guard-pages`) against **`rustc 1.96.0-nightly -O3`** compiled both to `wasm32 +simd128` (same `wtime-aot 0.1.11 --guard-pages`) and native `x86_64` (`-O3`, thin LTO). Medians of 15 runs; **6/6 bit-exact checksum parity**, **6/6 faster than native Rust `-O3`**, and **5/6 faster than Rust Wasm `-O3`**.

- **Source & runner:** [benchmarks/comparison/README.md](benchmarks/comparison/README.md) · **Raw JSON:** [`2026-11-27-rust-and-bevy-ecs-wtime-0.1.11.json`](benchmarks/evidence/measurements/2026-11-27-rust-and-bevy-ecs-wtime-0.1.11.json)

![Squid vs Rust -O3 Kernels](benchmarks/evidence/measurements/2026-11-27-squid-vs-rust-kernels.svg)

![Compile Speed and Wasm Output Size: Squid vs Rust](benchmarks/evidence/measurements/2026-11-27-compile-and-size.svg)

### Per-Kernel Results (Median ms)

- **`lcg_recurrence`** (1,000,000 U32 steps, checksum `54448`): **Squid `0.071 ms`** (`--wasm3`: **`0.070 ms`**) vs Rust Wasm `0.349 ms` (**4.92× faster**) vs Native Rust `0.344 ms` (**4.86× faster**).
- **`prime_sieve`** (100k Bool sieve, checksum `1881015445`): **Squid `0.056 ms`** (`--wasm3`: `0.067 ms`) vs Rust Wasm `0.060 ms` (**1.06× faster**) vs Native Rust `0.070 ms` (**1.24× faster**).
- **`matmul_64`** (64×64 F32 matmul, checksum `6538500`): **Squid `0.0150 ms`** (`--wasm3`: **`0.0133 ms`**) vs Rust Wasm `0.0192 ms` (**1.28× faster**) vs Native Rust `0.0200 ms` (**1.33× faster**).
- **`mandelbrot_f32`** (256×256 F32 escape-time, checksum `1686408`): **Squid `0.549 ms`** (`--wasm3`: `0.572 ms`) vs Native Rust `3.901 ms` (**7.11× faster**); Rust Wasm `0.343 ms` (`1.60×`).
- **`particle_spark_simd`** (65k × 32 `spark` SIMD, checksum `13338354`): **Squid `0.351 ms`** (`--wasm3`: **`0.349 ms`**) vs Rust Wasm `0.578 ms` (**1.65× faster**) vs Native Rust `0.687 ms` (**1.96× faster**).
- **`merge_sort`** (100k U32 ping-pong merge sort, checksum `2814210976`): **Squid `3.393 ms`** (`--wasm3`: `3.699 ms`) vs Rust Wasm `3.532 ms` (**1.04× faster**) vs Native Rust `5.570 ms` (**1.64× faster**).

---

## Suite 3: AoS Record SIMD, Multi-Core Isolated Guests & Persistent `#process`

Measured on the same `wtime-aot 0.1.11` (`x64-v4 --guard-pages`) and native `rustc -O3` harness ([`multicore_aos_bench.sq`](benchmarks/comparison/multicore_aos_bench.sq), [`2026-11-27-rust-and-bevy-ecs-wtime-0.1.11.json`](benchmarks/evidence/measurements/2026-11-27-rust-and-bevy-ecs-wtime-0.1.11.json)):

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

Real 10,000-entity ECS worlds comparing **Ink ECS** (`ink/ecs` dense/bitset/sparse `Pool` + `#[U64]` `Entities` + `ink/ecs/query`, compiled by `squidc-goose` `e508d586` to `160.2 KiB` `.wasm` on `wtime-aot 0.1.11 --guard-pages`) against native **Bevy ECS `0.20.1`** (`rustc -O3`). Medians of 15 runs; bit-exact checksum parity on `dense_iter`, `sparse_filtered_iter`, and `batch_spawn` — **Ink ECS wins 4/5 workloads (and all three dense iteration modes beat Bevy by `4.2×–5.4×`)** ([`ink_ecs_bench.sq`](benchmarks/comparison/ink_ecs_bench.sq), [`2026-11-27-rust-and-bevy-ecs-wtime-0.1.11.json`](benchmarks/evidence/measurements/2026-11-27-rust-and-bevy-ecs-wtime-0.1.11.json)):

![Ink ECS vs Bevy ECS 0.20.1](benchmarks/evidence/measurements/2026-11-27-ink-vs-bevy-ecs.svg)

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

- **6-kernel benchmark app (`squid_kernels.sq`):** `18.2 ms` cold `squidc-goose` (+ `5.7 ms` `wtime-aot`, `20.9 KiB` `.wasm`) vs `95.5 ms` `rustc -O3 wasm32` (**`5.2×` faster**, **`70×` smaller** than `1,468 KiB` `.wasm`) and `86.5 ms` `rustc -O3` native rlib.
- **16-benchmark Goose suite:** `27.5 ms` geomean cold build (`18.6 ms` `squidc-goose` + `8.9 ms` `wtime-aot`, `5.6–17.4 KiB` `.wasm`) vs `87.9 ms` `rustc -O` (`3.2×`), `123.7 ms` `goose + clang -O2` (`4.5×`), and `225.9 ms` `clang++ -O2` (`8.2×`).
- **Anonymous internal 3D game project:** ~**69k LOC** of Squid across **263** source modules + **62** shader/data asset modules (**325 modules / 3,907 functions / `8.17 MB` `.wasm`**) — **~1.1–1.5 s** full cold build, **`32–53 ms`** Track 5 structural incremental edits (`10–16×` faster than fresh, `3.9–11.2 ms` backend replay, `6/6` bit-exact fresh parity), **`20.7 ms`** no-op/comment edit.
- **Synthetic 1M LOC scaling:** **~0.50 s** (**~2.0M LOC/s**).

---

## Suite 6: `bddicken/languages` Suite (Squid vs Goose, C, C++ & Rust)

All four workloads from [`bddicken/languages`](https://github.com/bddicken/languages) comparing **Squid** (`squidc-goose` + `wtime-aot 0.1.17 --guard-pages`, x64 native, with 2-cycle `iv_rem` `d - 1` induction-variable modulo strength reduction) against unmodified official C (`clang -O3`), C++ (`clang++ -O3 -march=native`), Rust (`cargo build --release`), and Goose (`clang -O3`). In-process benchmark loops (`500 ms` warmup, `2,000 ms` run window, best mean across 3 interleaved reps; `hello-world`: median wall ms over 100 launches); **100% verified outputs** (measured on 28 Nov under moderate background host load; earlier idle baselines preserved in [`2026-11-27-bddicken/`](benchmarks/evidence/measurements/2026-11-27-bddicken/results.json) and [`2026-11-26-bddicken/`](benchmarks/evidence/measurements/2026-11-26-bddicken/results.json)).

- **Details & runner:** [benchmarks/bddicken/README.md](benchmarks/bddicken/README.md) · **Raw JSON:** [`results.json`](benchmarks/evidence/measurements/2026-11-28-bddicken/results.json)

![bddicken/languages Results](benchmarks/evidence/measurements/2026-11-28-bddicken/bddicken_chart.svg)

- **`fibonacci(37)`** (`24,157,817`): Rust `48.9 ms`, Goose `49.8 ms`, **Squid `54.8 ms`** (**`1.09×` faster than C `59.6 ms`**, **`1.13×` faster than C++ `62.2 ms`**; compile `45.8 ms`, `4.3 KiB` `.wasm`).
- **`loops(40)`** (`10,000 × 10,000` modulo sum, 2-cycle `iv_rem` `d - 1` strength reduction): Goose `41.0 ms`, **Squid `45.6 ms` (`42.8 ms` min)** (down from `58.8 ms` on Nov 27 — **`2.93×` faster than C `133.8 ms`**, **`2.92×` faster than C++ `133.2 ms`**, **`2.91×` faster than Rust `132.9 ms`**; compile `52.5 ms` vs Goose `586 ms` & C++ `2.57 s`, `4.8 KiB` `.wasm`).
- **`levenshtein`** (72 words, `2,556` pairs, sum `554,324`): Rust `49.1 ms`, Goose `51.3 ms`, **Squid `54.1 ms` (`48.6 ms` min)** (**`1.22×` faster than C `66.1 ms`**, **`1.27×` faster than C++ `68.6 ms`**; compile `41.2 ms`, `7.5 KiB` `.wasm`).
- **`hello-world`** (100 launches, `Hello, World!`): C `0.40 ms`, Rust `0.49 ms`, Goose `0.50 ms`, **Squid `0.52 ms`** (**`1.74×` faster than C++ `0.90 ms`**; compile `37.6 ms`, `4.8 KiB` `.wasm`).

---

## Suite 7: Programming-Language-Benchmarks (PLB) Suite (Squid vs Go, Rust, C, C++ & Node.js)

The post-0.4 full run covers 17 of 18 PLB workloads on the Ryzen 7 7800X3D. Squid was faster on 14 of 15 non-startup Go comparisons, with a 3.33× geometric mean speedup. All 35 official fixtures and all 17 full-input output comparisons passed. The table uses best process CPU time in milliseconds. Other CPU-intensive jobs were active on this host. In the separate seven-run check, Squid led Rust on spectral norm and C on n-body. Both rankings reversed in the full run. [Raw measurements](benchmarks/evidence/measurements/2026-11-28-plb-post-04/results.json)

| Workload | Squid | Go | Rust | C | C++ |
| --- | ---: | ---: | ---: | ---: | ---: |
| `nsieve` | 84.0 | 294.5 | 346.0 | 337.7 | 213.9 |
| `pidigits` | 385.1 | 936.9 | — | — | — |
| `spectral-norm` | 474.9 | 842.8 | 436.8 | 659.7 | — |
| `nbody` | 255.9 | 298.4 | 162.0 | 224.9 | 130.7 |
| `edigits` | 83.5 | 29.9 | — | — | — |

![PLB post-0.4 runtime](benchmarks/evidence/measurements/2026-11-28-plb-post-04/plb_runtime.svg)

### Native `V128Shadow` loop carries, 64-bit SIMD shuffles, 16-slot affine BCE & 2-prime NTT `std/bigint` (29 November)

On the same Ryzen 7 7800X3D pinned to logical CPU 2 (with `wtime-aot` `9133131`), Squid now leads **15 of 15** non-startup PLB Go benchmarks and beats C++ `-O3 -march=native` on `nbody` even in strict standard Wasm 2.0 (zero `--relaxed-simd` flags, zero FMAs). All **35 official PLB fixtures** and **17/17 full-input stdout SHA-256s** pass. [Paired samples, static loop counts & binary hashes](benchmarks/evidence/measurements/2026-11-29-plb-v128-ntt/results.json)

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

On the same Ryzen 7 7800X3D, each implementation ran 24 times on the same logical CPU. The order rotated through all six permutations of the two Squid builds and the fastest previous reference. Times below are median process CPU milliseconds. [Samples and binary hashes](benchmarks/evidence/measurements/2026-11-29-plb-carry-simd/results.json)

| Workload | Previous Squid | New Squid | CPU time saved | Fastest reference |
| --- | ---: | ---: | ---: | ---: |
| `edigits`, 100,000 digits | 94.74 | 88.97 | 6.1% | Go 33.62 |
| `nbody`, 5 million steps | 259.68 | 238.40 | 8.2% | C++ 132.45 |

`U64.add_with_carry` and the handwritten multiplication loops produced byte-identical native libraries on each backend. The time saving in `edigits` came from reusing the carry flag set by x64 addition. With the original `nbody` source, the new compiler emitted two four-lane square roots and one two-lane square root on AVX2. The older x64 target kept five two-lane square roots and produced the same answer.

All 35 official fixtures and 17 full-input outputs passed. Eleven workloads produced identical native libraries. Of the other four workloads timed alongside the two above, `mandelbrot` had the largest reduction, from 1,329 to 1,077 ms across six runs per build. A separate 12-run comparison put `spectral-norm` at 422 ms for Squid and 445 ms for Rust. Squid won seven paired runs on this shared host. [Native compiler changes](https://github.com/mewhhaha/wtime/compare/8a33097...9133131)

#### Why Go and C++ still lead these two workloads

On 100,000 digits of `edigits`, final big-integer division took 28.4 ms in Squid and 7.5 ms in Go. Converting the resulting integer to decimal digits took another 22.3 and 6.6 ms respectively. Together those stages accounted for about 37 ms of the gap. Both stages repeatedly multiply large integers. In a separate CPU profile, 56% of Squid samples landed in one inner loop that multiplies and adds one 64-bit word at a time. Go's tuned assembly processes several words per loop iteration and uses two hardware carry chains on this CPU. With the library's assembly disabled, the same Go program took 46.9 ms overall, up from 30.5 ms. Compiling Squid's identical Wasm through wasm2c and Clang took 64.2 ms, down from 81.5 ms with wtime. Both the arithmetic library and native code generation contribute. [Phase timings, CPU samples and controls](benchmarks/evidence/measurements/2026-11-29-plb-carry-simd/gap-analysis.json)

On five million `nbody` steps, the same C++ source took 130 ms with the usual build, 183 ms with floating-point contraction disabled, 207 ms with automatic vectorization disabled, and 250 ms with both disabled. Clang packs coordinate and velocity updates into vectors and combines multiplies and additions. The Squid loop still contained 125 scalar double multiplies and 260 static instructions referencing the stack, compared with 36 stack references in the C++ loop. Squid's identical Wasm took 159 ms through wasm2c and Clang with contraction disabled and 228 ms through wtime. These controls overlap. In particular, fused arithmetic can change rounding, although every configuration matched both printed energies on the full input. [Build flags, binary hashes and samples](benchmarks/evidence/measurements/2026-11-29-plb-carry-simd/gap-analysis.json)

</details>

<details>
<summary>Earlier v0.4.0 results and implementation notes</summary>

Seventeen workloads (**17/18** of [`hanabi1224/Programming-Language-Benchmarks`](https://github.com/hanabi1224/Programming-Language-Benchmarks), adding pure-Squid **`regex-redux`** on `std/regex`, `U8x16` SIMD `fannkuch-redux`, and zero-rebind `knucleotide`) comparing **Squid** (`squidc-goose` `d2e92c0e` + `wtime-aot 0.1.17` `--guard-pages`, x64 native) against unmodified official PLB **Go (`1.27.4`)**, **Rust (`rustc -O -C lto=fat`)**, **C (`clang -O3`)**, **C++ (`clang++ -O3`)**, and **Node.js (`v26.13.1`, for `secp256k1`)** reference sources (`GOMAXPROCS=1`, `OMP_NUM_THREADS=1`). Best single-process CPU time (`helloworld`: median wall ms over 15 launches) and median peak RSS via [`measure_proc.c`](benchmarks/goose-suite/measure_proc.c); **100% official unittest pass (all 35 fixtures) + identical full-input stdout SHA-256 across all languages**. Across the 15 non-trivial Go problems, Squid runs **`2.54×` faster than Go on geomean CPU time** with **`1.50×` less RAM**, beating Go on **12/15** (`binarytrees`, `merkletrees`, `fannkuch-redux`, `fasta`, `lru`, `coro-prime-sieve`, `nbody`, `spectral-norm`, `mandelbrot`, `json-serde`, `knucleotide`, `regex-redux`), holds **#1 overall** against C/C++/Rust/Go on `binarytrees`, `merkletrees`, `fannkuch-redux`, `fasta`, and `knucleotide`, and beats Node.js on `secp256k1` by **`8.71×`** with **`16.0×` less RAM**. (Measured on 28 Nov under moderate background host load; earlier baselines are preserved in [`2026-11-28-plb/`](benchmarks/evidence/measurements/2026-11-28-plb/results.json), [`2026-11-27-plb/`](benchmarks/evidence/measurements/2026-11-27-plb/results.json), and [`2026-11-26-plb/`](benchmarks/evidence/measurements/2026-11-26-plb/results.json).)

The subsequent [five-run measurements](benchmarks/evidence/measurements/2026-11-28-plb-digits-sieve/results.json) put Squid ahead on `nsieve` (62.9 ms, C++ 182.4 ms, Go 252.5 ms) and `pidigits` (311.2 ms, Go 740.1 ms). The full-suite chart below records the earlier implementations.

- **Details, fairness notes & runner:** [benchmarks/plb/README.md](benchmarks/plb/README.md) · **Raw JSON:** [`results.json`](benchmarks/evidence/measurements/2026-11-28-plb-17/results.json)

![PLB Runtime](benchmarks/evidence/measurements/2026-11-28-plb-17/plb_runtime.svg)

![PLB Peak Memory](benchmarks/evidence/measurements/2026-11-28-plb-17/plb_memory.svg)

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

The fastest Squid collection led 12 of 12 workloads. All implementations agreed on each workload’s checksum. Times are in-process medians of 21 samples after five warmups on a Ryzen 7 7800X3D with concurrent CPU load. [Full measurements](benchmarks/evidence/measurements/2026-11-28-collections-deque/results.json)

The compiler stores qualifying arithmetic progressions as a starting value and a stride. On 200,000 scattered reads from such a sequence, `~[U32]` took 241.2 µs, down from 2.03 ms in the release baseline. C++ `vector` took 301.5 µs and Rust `Vec` took 334.0 µs. The 5,000 front insertions and 2,500 removals took 6.2 µs, against Rust `VecDeque` at 7.0 µs and C++ `deque` at 10.8 µs. Across 15 alternating comparisons, batching front removals cut the ordinary deque workload from 9.5 to 6.4 µs. Draining the same values from an explicit `Seq.ramp` fell from 1.08 ms to 16.5 µs using fresh instances on both compilers. [Paired measurements](benchmarks/evidence/measurements/2026-11-28-collections-deque/paired.json)

![Post-0.4 collection families](benchmarks/evidence/measurements/2026-11-28-collections-deque/collections_cross_lang.svg)

<details>
<summary>Earlier v0.4.0 collection timings</summary>

Twelve workloads comparing Squid's three one-symbol storage families — **`#[T]`** (contiguous mutable `Array T`), **`%[T]`** (automatic SoA & split-stream `Packed T`), and **`~[T]`** (reversible generative SIMD-RRB `Seq T` with FocusGap & packed leaves) on `squidc-goose` (`8bf76dff`) + `wtime-aot 0.1.17 --guard-pages` — against bit-exact native **C++20** (`clang++ 23.1.5 -O3 -march=native`: `std::vector`, `std::deque`, manual SoA / split-stream), **Rust** (`rustc 1.96.0-nightly -O`: `Vec`, `VecDeque`, manual SoA / split-stream), and **`imbl::Vector 6.1`** (Rust's persistent RRB-tree). Median of 11 samples (`CLOCK_MONOTONIC`); **12/12 bit-exact checksum parity**.

- **Details & runner:** [benchmarks/collections/README.md](benchmarks/collections/README.md) · **Raw JSON:** [`results.json`](benchmarks/evidence/measurements/2026-11-28-collections/results.json) (previous Nov 27 baseline preserved in [`2026-11-27-collections/`](benchmarks/evidence/measurements/2026-11-27-collections/results.json))

![Squid 3-way Collection Families](benchmarks/evidence/measurements/2026-11-28-collections/collections_3way.svg)

![Cross-Language Collections Benchmark](benchmarks/evidence/measurements/2026-11-28-collections/collections_cross_lang.svg)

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

## Regression & Boundary Suites

Additional specialized suites and historical measurement archives live under [`benchmarks/`](benchmarks/):

- **Checked array & grid workloads (Wasmtime):** [benchmarks/checked-grid/README.md](benchmarks/checked-grid/README.md)
- **Runtime representation boundaries (Deno/V8, Wasmtime, Firefox):** [benchmarks/runtime-boundaries/README.md](benchmarks/runtime-boundaries/README.md)
- **Earlier `wtime-aot` baselines & compiler micro-measurements:** [`benchmarks/evidence/measurements/`](benchmarks/evidence/measurements/) (`2026-11-26-rust-and-bevy-ecs-wtime-0.1.7.json`, `2026-11-26-rust-and-bevy-ecs-wtime-0.1.6.json`, `2026-11-25-rust-and-bevy-ecs-wtime-0.1.3.json`, `2026-11-24-rust-and-bevy-ecs.json`).
