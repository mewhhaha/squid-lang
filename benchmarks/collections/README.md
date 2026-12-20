# Collection Families Benchmark Suite: Squid (`#[T]`, `%[T]`, `~[T]`) vs C++20 & Rust

> [!NOTE]
> The runner now covers Squid and C++. For the recorded Rust comparisons, use the [archived suite](https://github.com/mewhhaha/squid-lang/tree/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/collections).

The fastest Squid collection led 12 of 12 workloads. All implementations agreed on each workload’s checksum. Times are in-process medians of 21 samples after five warmups on a Ryzen 7 7800X3D with concurrent CPU load. [Full measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-collections-deque/results.json)

The compiler stores qualifying arithmetic progressions as a starting value and a stride. On 200,000 scattered reads from such a sequence, `~[U32]` took 241.2 µs, down from 2.03 ms in the release baseline. C++ `vector` took 301.5 µs and Rust `Vec` took 334.0 µs. The 5,000 front insertions and 2,500 removals took 6.2 µs, against Rust `VecDeque` at 7.0 µs and C++ `deque` at 10.8 µs. Across 15 alternating comparisons, batching front removals cut the ordinary deque workload from 9.5 to 6.4 µs. Draining the same values from an explicit `Seq.ramp` fell from 1.08 ms to 16.5 µs using fresh instances on both compilers. [Paired measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-collections-deque/paired.json)

Earlier [indexed-loop measurements](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-collections-post-04/results.json) record the compiler before batched removal.

### Release baseline and focused runs

Cross-language collection suite comparing Squid's three one-symbol storage families—`#[T]` (`Array T`), `%[T]` (`Packed T` automatic SoA / split-stream), and `~[T]` (`Seq T` Design H reversible generative SIMD-RRB with FocusGap & packed leaves)—compiled by `squidc-goose` (`8bf76dff`) and executed via `wtime-aot 0.1.17` (`--backend x64 --target-cpu native --guard-pages --blot-cdylib`) against bit-exact native C++20 (`clang++ -std=c++20 -O3 -march=native`: `std::vector`, `std::deque`, manual SoA / split-stream) and Rust (`rustc -O` thin LTO: `Vec`, `VecDeque`, manual SoA / split-stream, and `imbl::Vector` persistent RRB-tree). Squid finishes **#1 fastest overall on 11/12 workloads** (with `front_deque` `~[T]` improved `5.97×` to `6.3 µs`, beating C++ `std::deque` `8.2 µs` and within `0.1 µs` of Rust `VecDeque` `6.2 µs`), `%[T]` beats hand-written C++20/Rust manual split-stream (`1.89×–2.03×`) and manual SoA (`4.70×–4.73×`), and `~[T]` sweeps `imbl::Vector` **12/12** (`1.53×–2,341×`).

![Squid 3-way Collection Families](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-collections/collections_3way.svg)

![Cross-Language Collections Benchmark](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-collections/collections_cross_lang.svg)

In the [post-0.4 compiler run](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-collections-ramp/results.json),
the unchanged affine `~[U32]` build and ten sums took 0.12 µs, near the timer
floor. The compiler represents the progression with its first value, step and
length and can sum it directly. The 200,000 random lookups took 0.668 ms, down
from 2.026 ms, with 128 KiB of Wasm memory. Rust `Vec` took 0.304 ms and Rust
`imbl::Vector` took 3.58 ms in the same run. All twelve workload checksums
matched across implementations (21 samples after five warmups).

## Protocol & Verification

- **Bit-exact parity:** All 12 workloads compute identical wrapping 32-bit checksums across every Squid, C++, and Rust implementation (verified by the original runner).
- **Timing:** Median in-process wall time (`CLOCK_MONOTONIC`). The current run uses 21 timed samples after five warmups. The release baseline used 11 timed samples after three warmups. Workloads with heavy snapshot or rotation allocation (`snapshot_cow`, `split_concat`, `packed_sum_cow`) use fresh Squid instances per sample.
- **Memory:** Reports both committed Wasm linear memory after one fresh invocation and exact per-process peak RSS (`wait4` `ru_maxrss`) via [`measure_proc.c`](../goose-suite/measure_proc.c).
- **Files:**
  - [`run_collections.py`](run_collections.py): Unified builder, verifier, runner, and SVG chart generator.
  - [`cpp_collections.cpp`](cpp_collections.cpp): C++20 reference implementations (`std::vector`, `std::deque`, manual split-stream, manual SoA).
  - [`rust_collections.rs`](https://github.com/mewhhaha/squid-lang/blob/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/collections/rust_collections.rs) + [`Cargo.toml`](https://github.com/mewhhaha/squid-lang/blob/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/collections/Cargo.toml): Rust reference implementations (`Vec`, `VecDeque`, manual split-stream, manual SoA, and `imbl::Vector`).
  - [`../tools/bench_collections_3way.ts`](../tools/bench_collections_3way.ts): Quick 3-way Squid runner supporting both Deno/V8 (default) and native `--wtime-aot`.

## Reproduce

Current runs use the C backend of wtime-aot with `-O2`. To repeat the
x64 check, add `--backend x64`. With wtime 0.18.4 the array variant of
`generative_1m` returned 1631921630 there. The interpreter, C backend and
C++ implementation returned 1631421043. The runner stops on a mismatch.

```bash
# Squid with runtime index checks, C++20 and charts
WTIME_AOT_BIN=$PWD/build/wtime-aot python3 benchmarks/collections/run_collections.py --samples 21 --warmup 5 --out-dir build/collection-measurements

# Squid 3-way on Deno/V8 or native wtime-aot
deno run -A benchmarks/tools/bench_collections_3way.ts --samples 11
deno run -A benchmarks/tools/bench_collections_3way.ts --wtime-aot --samples 11
```

## Recorded Evidence

- [`2026-11-28-collections/results.json`](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-collections/results.json) (Nov 27 baseline preserved in [`2026-11-27-collections/`](https://github.com/mewhhaha/squid-lang/blob/5126232572efd16e1b914636033ff063fd2deb01/benchmarks/evidence/measurements/2026-11-27-collections/results.json))
- [`2026-11-28-collections/collections_3way.svg`](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-collections/collections_3way.svg)
- [`2026-11-28-collections/collections_cross_lang.svg`](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-collections/collections_cross_lang.svg)
