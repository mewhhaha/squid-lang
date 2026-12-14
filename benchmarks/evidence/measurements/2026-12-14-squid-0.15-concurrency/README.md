# Scaling cold Gdev compilation in Squid 0.15.0

Squid **0.15.0** (`8d3b3d16`, compiler SHA-256 `6b173286…`) compiled all **339
modules** of Gdev (`1199a92`, `4.20 MB` source, with Ink `d8d436e`) to native
x64 in **624 ms** median end-to-end (**386 ms** Squid → Wasm + **235 ms**
`wtime-aot --blot-cdylib --backend x64` → `.so`, 10 alternating pairs against
`0.14.0`), and to standalone WebAssembly in **381 ms** median with default
`auto` workers (**373 ms** at 12 workers, **374 ms** at 8 workers, winning
**10/10** pairs in every mode) on an AMD Ryzen 7 7800X3D (8C/16T, Linux x64).

![Compiling Gdev with Squid 0.15.0: Squid to Wasm and wtime-aot to native x64](overview.svg)

## Head-to-head against Squid 0.14.0

![Squid 0.15.0 vs 0.14.0 on Gdev across worker modes, end-to-end native AOT, phases, and scaling](scaling.svg)

Each table reports medians across 10 alternating fresh-process pairs (`no cache`),
with paired median savings and 95% bootstrap intervals (20,000 resamples);
positive savings mean less time, CPU, instructions, or output bytes.

### End-to-end `squidc` (auto) + `wtime-aot --blot-cdylib --backend x64` (10 pairs)

| Metric | 0.14.0 (`1186aeb3`) | 0.15.0 (`8d3b3d16`) | Median paired saving [95% CI] | Wins |
|---|---:|---:|---:|---:|
| `squidc` (auto) | 429.7 ms | **385.6 ms** (`min 354.1`) | **+12.50%** [+10.95, +14.50] (−52.8 ms) | 10/10 |
| `wtime-aot` x64 | 230.7 ms | **235.2 ms** (`min 209.3`) | −1.96% [−7.57, +6.07] | 4/10 |
| **Total end-to-end** | **659.0 ms** | **623.7 ms** (`min 569.8`) | **+7.56%** [+5.56, +9.88] (−50.3 ms) | **10/10** |
| Output `.wasm` | 7,316,741 B | 7,313,654 B | +0.04% (−3,087 B) | 10/10 |
| Output `.so` | 10,785,432 B | 10,781,336 B | +0.04% (−4,096 B) | 10/10 |

### Standalone Wasm cold builds (10 alternating pairs per mode)

| Mode | Metric | 0.14.0 (`1186aeb3`) | 0.15.0 (`8d3b3d16`) | Median paired saving [95% CI] | Wins |
|---|---|---:|---:|---:|---:|
| **`auto` (default)** | Elapsed time | 442.0 ms | **380.8 ms** (`min 363.6`) | **+14.06%** [+11.03, +23.27] (−62.4 ms) | **10/10** |
| **`w=12`** | Elapsed time | 452.3 ms | **373.0 ms** (`min 355.8`) | **+18.15%** [+14.68, +20.13] (−82.8 ms) | **10/10** |
| **`w=8`** | Elapsed time | 422.4 ms | **373.5 ms** (`min 363.2`) | **+12.07%** [+9.78, +13.19] (−52.4 ms) | **10/10** |
| `w=8` | Total CPU time | 2,299.4 ms | **2,263.3 ms** | **+1.80%** [+0.38, +4.20] (−41.2 ms) | 8/10 |
| `w=8` | User instructions | 21.80B | **21.66B** | **+0.66%** [+0.53, +0.71] (−143M) | 10/10 |

*(Note: `0.15.0`'s SMT-aware `auto` mode spawns 12 workers on 8C/16T vs 8 in `0.14.0`, trading slightly higher aggregate SMT CPU for −14.1% lower wall time; at equal `w=8`, `0.15.0` cuts wall time by 12.1%, CPU time by 1.8%, and user instructions by 0.66%.)*

### Worker scaling & phase breakdown (profiled, 5 rotated rounds; 3 at `w=1`)

Also includes an optional local Clang IR PGO + `-march=znver4` build (`a26ef3a4…`) of the exact same `0.15.0` source for reference alongside the shipped portable `0.15.0` release binary:

| Workers | 0.14.0 | 0.15.0 portable | 0.15.0 Clang PGO (`znver4`) | `0.15.0` phases (`load+parse` / `check+low` / `backend`) |
|---:|---:|---:|---:|---|
| `w=1` | 1,693.6 ms | **1,639.8 ms** | **1,416.8 ms** | `82.7` / `1,129.1` / `398.1 ms` |
| `w=4` | 576.3 ms | **533.2 ms** | **465.4 ms** | `31.7` / `316.0` / `165.6 ms` |
| `w=8` | 460.8 ms | **409.9 ms** | **386.8 ms** | `28.3` / `235.8` / `124.2 ms` |
| `w=12` | 477.1 ms | **404.7 ms** | **389.1 ms** | `29.1` / `232.7` / `120.5 ms` |
| `w=16` | 479.9 ms | **392.8 ms** | **381.5 ms** | `27.9` / `228.8` / `116.9 ms` |
| **`auto`** | 453.1 ms | **393.7 ms** | **369.6 ms** | **`27.7`** (`40.1`) / **`223.0`** (`241.2`) / **`118.3 ms`** (`154.2`) |

In quieter paired scaling runs (`loadavg ~1.9`, 7 rounds per mode) on the same binaries, `0.15.0` portable reached **352.0 ms** median at `w=12` (`4.51×` vs `w=1`, `1.25×` vs `0.14.0`), and Clang PGO + `znver4` reached **332.7 ms** at `w=8` (`min 326.4 ms`) and **337.3 ms** at `w=12` (`min 330.8 ms`).

## What changed in Squid 0.15.0

- **Streaming zero-barrier `emit_pool` & backend delta sync:** replaced per-wave barriers with a lock-free append-only streaming sync-chunk + job ring (`check_queue.c`, `direct/emit.goose`), deduplicated per-wave type/spelling sync deltas (`O(1)` parent↔worker ID maps), worker-side `<=16B` `.rodata`, and `recursive_globals` SCC fast paths — cutting `auto` backend time from `154.2 ms` to `118.3 ms`.
- **Overlapped `direct.lambda_sets` pre-scanning:** uses the coordinator's idle wait window inside `gatherPersistent` to pre-scan each completed unit's `PreLss` body graph and topological Kahn type graph (`direct.lambda_sets` `44.6 → 33.6 ms` wall, `1.41×` faster CPU).
- **Deferred parallel AST decode & multi-version `DeclarationBatch`:** parse workers emit compact unit summaries (`kind=1`) alongside full AST packets (`kind=0`) so check workers decode and symbol-relocate their own ASTs in parallel; multi-version `kind=3` declaration batches with atomic `wanted_binding` hints, COW-shared pre-decoded `std/prelude`, 2-level parallel `fork()` trees, and SMT-aware `auto` width (`1.5×` physical cores, capped at 16) cut `load+parse` from `40.1 ms` to `27.7 ms`.
- **Check worker CPU & allocator cuts:** inline closed-height / unbound-variable fast paths, stack-buffered scratch slices & seen sets, pool-identity-keyed dot-prefix cache, reusable `AssociatedMemo`, and empty-label row reuse (`copyRow`) trimmed `27,595` Gdev type nodes (`1,970,730 → 1,943,135`) and cut `13,378` effect rows and `17,178` type nodes across 121/132 fixtures with zero Wasm/diagnostic diffs.

## Verification

- **Full `just test`:** passed (harness, release build, verifiers, 132/132 fixtures, 210/210 uniqueness, `test_direct`, full Rust CLI suite including exact `3557/3558` projection budget cutoff and `compile_budget`, `tests/std` 53/53, `tests/lang` 252/252).
- **Determinism & runtime:** `wasm-validate --enable-all` passed with `parallel_retries = 0`; `w=1` Gdev Wasm is bit-for-bit identical to `0.14.0` (`79a38c114e99cb55…`, `7,288,102 B`); **16/16 Suite 1** programs produce bit-for-bit identical Wasm to `0.14.0` (0.00% runtime regression).
- **Live NVIDIA Vulkan Gdev first frame (`run_pen.py --launch --hardware`):** 6/6 checks passed and `frame.png` matched the golden SHA-256 (`19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8`).

## Reproduce

```sh
d=benchmarks/evidence/measurements/2026-12-14-squid-0.15-concurrency
python3 "$d/measure_015.py" "$SQUID_0140" "$SQUID_0150" --wtime-aot ../pen/target/release/wtime-aot --root .. > "$d/results.jsonl"
python3 "$d/plot.py"
```
