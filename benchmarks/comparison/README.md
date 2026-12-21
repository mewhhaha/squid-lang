# Squid vs Rust & Ink ECS vs Bevy ECS Benchmarks

> [!NOTE]
> The runner now covers Squid and C++ in the parallel benchmark. For the recorded Rust comparisons, use the [archived suite](https://github.com/mewhhaha/squid-lang/tree/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/comparison).

Reproducible cross-language benchmark suite backing the numbers in the root
[README.md](../../README.md).

## Files

- [squid_kernels.sq](squid_kernels.sq): 6 compute, memory, sorting, and
  `spark` Wasm `v128` SIMD kernels in Squid.
- [rust_kernels.rs](https://github.com/mewhhaha/squid-lang/blob/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/comparison/rust_kernels.rs): Matching Rust implementations compiled
  both to `wasm32-unknown-unknown` (`-C opt-level=3 -C target-feature=+simd128
  -C panic=abort`) and natively (`x86_64`, `-O3`, thin LTO).
- [ink_ecs_bench.sq](ink_ecs_bench.sq): Real Ink ECS benchmark using
  `ink/ecs` (`ecs.Entities`, `ecs.Pool`, `ecs.Metadata`) and `ink/ecs/query`
  (`query.prepare`, `query.is_current`) inside ABI 8 persistent `#process`
  guests, plus an idiomatic Squid/Ink SoA + `spark` SIMD process.
- [multicore_aos_bench.sq](multicore_aos_bench.sq): Generalized AoS `#[Vec4]` /
  `#[Vec2]` record auto-SIMD particle Euler integration, stateless 256×256
  Mandelbrot tiles for multi-core isolated-guest scaling, an ABI 8 `#kernel`
  (`mandelbrot_row`) for Deno `KernelPool`, and a persistent `#process`
  (`particle_sim`) for zero-alloc step throughput.
- [bench_multicore_kernel.ts](bench_multicore_kernel.ts): Deno `KernelPool`
  (0, 1, 2, 4, 8 workers) and `Processes` runner for `multicore_aos_bench.sq`
  (default and `--wasm3`).
- [rust_bench_main.rs](https://github.com/mewhhaha/squid-lang/blob/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/comparison/rust_bench_main.rs) + [Cargo.toml](https://github.com/mewhhaha/squid-lang/blob/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/comparison/Cargo.toml): Unified
  benchmark runner executing Squid Wasm (default and `--wasm3`) and Rust Wasm on
  the same `wtime-aot 0.1.11` (`--backend x64 --target-cpu native --guard-pages
  --blot-cdylib`, `x64-v4` with AVX-512/AVX2/BMI2), native Rust `-O3` kernels,
  `bevy_ecs 0.20.1` native worlds, AoS `Vec2`/`Vec4` record SIMD, 1–8 thread
  isolated-guest scaling, and persistent `#process` throughput with bit-exact
  checksum verification on every matching workload.
- [plot_benchmarks.py](plot_benchmarks.py): Generates the SVG graphs embedded in
  [BENCHMARK.md](../../BENCHMARK.md) directly from the recorded JSON evidence.
- [par_macro_bench.sq](par_macro_bench.sq), [par_macro_bench_rust.rs](https://github.com/mewhhaha/squid-lang/blob/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/comparison/par_macro_bench_rust.rs),
  [par_macro_bench_cpp.cpp](par_macro_bench_cpp.cpp), and [run_par_macro.py](run_par_macro.py):
  Head-to-head in-process multi-core harness comparing Squid `par_spark` /
  `par_reduce` (`--opt=fast` `x64` and `--opt=peak` C + Clang `-O3`) against
  C++20 (`-O3
  -march=native -pthread`) across `1, 4, 8` threads with bit-exact U64 checksum
  verification across all four kernels (`mandelbrot_par`, `ecs_tick_par`,
  `thumbnail_par`, and 33 MiB `&[U8]` `ripgrep_par`).

## Running

Build the compiler and install the pinned wtime tools with `just package`.

```sh
WTIME_AOT_BIN=$PWD/build/wtime-aot python3 benchmarks/comparison/run_par_macro.py --rounds 9 --threads 1,4,8 \
  --out /tmp/par-macro-results.json

# Deno multi-worker KernelPool & Processes showcase
deno run --allow-read --allow-write --allow-run --allow-env=SQUID_CLIENT_TEST_AMBIENT \
  benchmarks/comparison/bench_multicore_kernel.ts
```

With the sibling Ink library, verify the 10,000-entity spawn checksum
of `70292880` before timing the persistent ECS workloads.

```sh
build/squid build benchmarks/comparison/ink_ecs_bench.sq build/ink-ecs.wasm \
  --alias "ink/=$PWD/../ink/lib" --runtime-index-checks
build/squid run build/ink-ecs.wasm ecs_spawn_batch 10000
```

## Recorded Evidence

- [2026-12-02-par-macro-lang/results.json](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-12-02-par-macro-lang/results.json):
  Post-language-upgrade `par_macro_bench` steady-state in-process medians (`9`
  rounds × `1, 4, 8` threads, 48/48 bit-exact U64 checksums) with packed SoA
  `@spark %[...]` / `@par_spark %[...]` SIMD + FBIP reuse, 2D/3D `par_spark`,
  2× `F64x2` Mandelbrot SIMD, 64-byte `i8x16.add` affine `U8` fills + widening
  SIMD checksums, and 32-byte AVX2 `&[U8]` literal-prefix fast-skip (**12/12
  clean sweep** across 1T/4T/8T vs Rust 1.99 `-O3` & C++20 `-O3`; cold compile
  `37.2 ms` fast vs Rust `1,415.9 ms` / C++20 `890.1 ms`).
- [2026-12-02-par-macro-ab/results.json](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-12-02-par-macro-ab/results.json):
  Post-Batch-A/B `par_macro_bench` steady-state in-process medians (`9` rounds
  × `1, 4, 8` threads, 48/48 bit-exact U64 checksums) with hoisted
  `emitParWorker` checks, `U8` `spark` SIMD fill, and `wtime-aot` `f1dafd8`
  x64 `host_ro` optimization (Squid fast `2.0–2.4×` faster on `ripgrep_par`;
  Squid peak beats C++20 on both `thumbnail_par` and `ripgrep_par` at 8T).
- [2026-12-02-par-macro/results.json](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-12-02-par-macro/results.json):
  Baseline head-to-head `par_macro_bench` steady-state in-process medians (`9`
  rounds × `1, 4, 8` threads, 48/48 bit-exact U64 checksums) comparing Squid
  `fast` / `peak`, native Rust `1.99.0 -O3`, and Clang `23.1.5` C++20 `-O3`.

- [2026-11-27-rust-and-bevy-ecs-wtime-0.1.11.json](../evidence/measurements/2026-11-27-rust-and-bevy-ecs-wtime-0.1.11.json):
  Raw medians (15 timed samples after warmup; 9 samples for compile speed) on
  AMD Ryzen 7 7800X3D with `squidc-goose` (`e508d586`), `wtime-aot 0.1.11`
  (`--backend x64 --target-cpu native --guard-pages`, `x64-v4`, `91d6cfe`),
  `rustc 1.96.0-nightly`, and `bevy_ecs 0.20.1`.
- [2026-11-26-rust-and-bevy-ecs-wtime-0.1.7.json](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-26-rust-and-bevy-ecs-wtime-0.1.7.json):
  Raw medians (15 timed samples after warmup; 9 samples for compile speed) on
  AMD Ryzen 7 7800X3D with `squidc-goose` (`c79a8354`), `wtime-aot 0.1.7`
  (`--backend x64`, `x64-v4`, `4aee74d`), `rustc 1.96.0-nightly`, and
  `bevy_ecs 0.20.1`.
- [2026-11-26-rust-and-bevy-ecs-wtime-0.1.6.json](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-26-rust-and-bevy-ecs-wtime-0.1.6.json):
  Raw medians (15 timed samples after warmup; 9 samples for compile speed) on
  AMD Ryzen 7 7800X3D with `squidc-goose` (`785e9798`), `wtime-aot 0.1.6`
  (`--backend x64`, `x64-v3`, `ca3c2fc`), `rustc 1.96.0-nightly`, and
  `bevy_ecs 0.20.1`.
- [2026-11-25-rust-and-bevy-ecs-wtime-0.1.3.json](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-25-rust-and-bevy-ecs-wtime-0.1.3.json):
  Raw medians (15 timed samples after warmup; 9 samples for compile speed) on
  AMD Ryzen 7 7800X3D with `squidc-goose` (Batch C + Batch C2 FBIP reuse),
  `wtime-aot 0.1.3` (`--backend x64`, `x64-v3`, `1125fd5`, native 256-opcode
  register SIMD + `--wasm3`), `rustc 1.96.0-nightly`, and `bevy_ecs 0.20.1`.
- [2026-11-24-rust-and-bevy-ecs.json](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-24-rust-and-bevy-ecs.json):
  Earlier baseline on `wtime-aot 0.1.2` (`ad175d5`).
