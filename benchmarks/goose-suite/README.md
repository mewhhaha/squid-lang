# Goose cross-language benchmark suite

## November 30 Squid vs Goose

Every medium workload beat Goose twice, at 0.751× and 0.748× CPU time across the suite. Small inputs completed with exact results and produced 14 leads in both runs, with the order changing on `graph` and `blur`. At large size, 7 of the 9 workloads that completed with default storage beat Goose. `push`, `records`, `interp`, and `words` also led after a storage-budget increase. `sum`, `strlist`, and `scene` trapped with both tested budgets. [Per-workload ratios](../../BENCHMARK.md#november-30-squid-vs-goose) · [Raw timings, outputs, and executable hashes](../evidence/measurements/2026-11-30-beat-goose/README.md).

## November 29 Squid, Goose, C++ and Rust

Across 16 medium workloads, Squid took **1.028× expert C++ time**, down from 1.124× at `598c4524`. The fastest Goose variant for each workload took 0.873×. Squid had the lowest median on 4/16 workloads and beat expert C++ on 7/16. In 15 adjacent old/new pairs per workload, the new compiler reduced CPU time by 9.8% across the suite (geometric mean of the median paired ratios).

Squid `680f0ef1` and baseline `598c4524` compiled identical Squid sources with wtime-aot `9133131`. All 93 current implementations and the 16 baseline binaries produced the reference output in every run. The runtime charts show medians of eight interleaved runs after one warmup on CPU 2 of a shared Ryzen 7 7800X3D. Peak RSS and cold compilation were measured separately on CPU 5. Close finishes varied with system load. Squid used 0.84× expert C++ peak RSS. The geometric mean compile time through native code was 40.9 ms for Squid and 341.2 ms for expert C++.

![Summary overview](../evidence/measurements/2026-11-29-goose-suite/summary_overview.svg)

Squid can now append to a reserved array in a counted loop with a single capacity check and an immediate length update on every append. Proven in-bounds byte comparisons can read several bytes at once. A recursive evaluator can return a numeric leaf directly at the call site. These changes run the same Squid programs.

At that checkpoint, the LRU implementations used different hashes. On 10,464,368 identical lookups, the Squid hash required 4,090,233 extra linear probes versus 1,435,396 with the expert C++ and Goose hash. Using their hash in a temporary Squid build cut the median from 251.4 to 232.7 ms. The November 29 compiler comparison uses the original Squid source.

[Per-workload table and six charts](../../BENCHMARK.md#suite-1-16-benchmark-cross-language-suite-squid-vs-goose-rust--c) · [Results and reproduction](../evidence/measurements/2026-11-29-goose-suite/README.md).

## Toolchains and measurement

The standalone Squid runner reads the ABI 8 checksum packet from a native library produced by `wtime-aot --backend x64 --target-cpu native --guard-pages --blot-cdylib`. Goose uses revision `d5ae5bb` with `-O2 --standalone` and Clang 23.1.5. The native references use Clang++ 23.1.5 with `-O2 -std=c++20` and Rust 1.96.0-nightly (`3645249d7`) with `-O -C codegen-units=1`. [Squid runner](squid_runner.c) · [Workloads and build flags](run_suite.py).

Each run measures one process's user and system CPU time with `wait4` and checks its output lines. The comparisons use the expert C++ implementation and the fastest measured Goose implementation for each workload. Each of the 16 workloads has equal weight in the geometric mean. [Timing harness](measure_proc.c) · [Reproduction commands](../evidence/measurements/2026-11-29-goose-suite/README.md).
