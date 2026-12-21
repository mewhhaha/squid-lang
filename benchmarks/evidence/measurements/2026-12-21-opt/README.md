# Goose interpreter and fresh project compilation optimizations

Paired measurements comparing the `b3316f8b` release baseline against
`cd758945` across Goose interpreter execution, fresh project compilation
(ordinary source and `--shared-dependencies`), and the full Ink test suite.
Interpreted and native runs are kept strictly separate, and fresh
(`--no-cache`, new process per build) and cached runs are kept strictly
separate.

## Commits and tool identities

- Baseline checkout: `b3316f8b` (`squidc-goose` SHA-256
  `eace0f42ed86ac1ca4c1fa188222ca090782981ed6911c18cd20f5bc725daa65`,
  `squid-host-goose` SHA-256
  `4bf9effe466a47bf4ba078ac18f834158598d02af82124fc979d156f998196ec`,
  `squid` CLI SHA-256
  `93195a58fe0f2555f607fafac601c3023122b6e92202eae460c8ad7534707700`).
- Intermediate commits already on `main` between `b3316f8b` and this work:
  `1afb1d1a` and `297f066d` (opportunistic array index proofs; these also
  eliminate 51 redundant bounds checks in Ink `lib/sort.sq`, changing the
  emitted Wasm digests of `physics`, `prepared-physics`, and `hardening`
  compared to `b3316f8b` while preserving exact source-vs-shared and
  serial-vs-parallel parity).
- Optimization commits on `main`:
  - `798366fc`: Optimize Goose wtime register interpreter for float, SIMD,
    and large frames (`scripts/wtime-0.18.10.patch`, `tools/squid-host-goose/test.py`).
  - `fd904ebe`: Optimize shared and standard image loading, per-module
    ownership, and pre-LSS (`SQSHD1` per-module indexed shared image +
    read-only `mmap`, lazy symbol interning, per-module payload owners with
    `canonical`-before-`adopt`, trusted `.rodata` stdlib flat decode, active
    `pre_lss_token` in `emitPrepared`).
  - `cd758945`: Optimize parallel emit, local compaction, and worker pool
    latency (`emitAll` `75k` core-node threshold, 2-leader binary-tree fork,
    overlapped `closeEmitPool` teardown during `wasm::assemble`, throttled
    `emit_pool_wait_job` health checks, single-pass in-place
    `forwardSingleUseLocals`/`compactLocals`, COW-shared `PreludeMethods`,
    deferred final-unit worker cleanup, live-DAG parallel-check gate, exact
    `checkInlineLimit` and external `$worker` serial-vs-parallel parity).
- Optimized release tools (`cd758945`):
  - `compiler-goose/build/squidc-goose`: `26b0da75674fcdf1ce910b59a5e7128a0e1efc4295da9768ebe80e5e7c64492d`
  - `build/squid-host-goose`: `337fe644c03d62f56d2a4b98997e8676885f114cf5a4d86203210a328f072f89`
  - `build/squid`: `f8dcf5bd30880324bca98e3976a12f9e44bb0fe2eace55288e248c6763977fe2`
  - `build/squid-aot-runner`: `bd5c1f34532b9f3b4fa3309b5357a7495fb2e2e846f397cfe258d723ab0120de`
  - `build/wtime-aot`: `b331beffd0241b2e2a083c932b4e6b13e1301065c8c32457bbfdb65d33085492`
- Sibling checkouts (read-only): Ink `e7fbfcb3bb31a1286f7f8be5268e4aa99d910707`,
  Pen `34ebfe4a359d9873f2809a13443eb37f40a78504`.
- Host: Linux x64, 8 physical / 16 logical cores (2.20–4.56 GHz).

## 1. Interpreter-only execution (no native AOT)

### Prepared physics (`interpreter.csv`)

Identical `b3316f8b`-built `prepared-physics.wasm`
(`63f8b7e54377af8f6e4753ee7458c59933dc612db627ab92cdf1e03e9676452f`), 71
assertions (`#[1112822612, 1, 71, 0]`), swapped across CPUs 0 and 1 via
`benchmarks/evidence/measurements/2026-12-21-shared/interpreter.py`:

| CPU placement (baseline / optimized) | Baseline host (`4bf9effe`) | Optimized host (`337fe644`) | Paired speedup |
| --- | ---: | ---: | ---: |
| 0 / 1 | 30.616 s | 2.662 s | 11.50× |
| 1 / 0 | 30.788 s | 2.648 s | 11.63× |
| Mean | **30.702 s** | **2.655 s** | **11.56×** |

Compared to the prior `40.49 s` mean in `2026-12-21-shared/README.md`, this is
a **15.25×** reduction in wall time on the exact same Wasm binary.

### Ink interpreter suites (`ink_interpreter_suites.csv` & `ink_suite_comparison.csv`)

All runs use `--interpreter --no-cache` (`nativeModules = 0`), verifying exact
test and assertion counts:

| Workload | Scope | Baseline | Optimized | Speedup |
| --- | --- | ---: | ---: | ---: |
| Full Ink suite (`--jobs 4`, CPUs `0-3,12-15`) | 106 mods, 576 tests, 8,894 asserts | 92.823 s | **12.500 s** | **7.43×** |
| `ink/tests/shadow.sq` (CPU 0, fresh) | 13 tests, 125 asserts | 11.064 s | **0.924 s** | **11.97×** |
| `ink/tests/prepared-physics.sq` (CPU 0, fresh) | 3 tests, 82 asserts | 31.406 s | **2.972 s** | **10.57×** |
| `ink/tests/rollback.sq` (CPU 0, fresh) | 13 tests, 63 asserts | 18.073 s | **2.546 s** | **7.10×** |
| `ink/tests/rollback.sq` `__squid_test_1` (CPU 0, identical Wasm) | 2 asserts | 9.108 s | **1.207 s** | **7.55×** |

### Register-loop microbenchmarks (`register_loops.json`)

Pinned to CPU 0 (`taskset -c 0`), `--pairs 10 --cli-pairs 8` via
`benchmarks/tools/register_loops.py` against `build/baseline-b3316f8b/squid-host-goose`.
Geometric mean across all 21 cases: **1.074×** (17/21 faster or equal).

| Case | Baseline loop ms | Optimized loop ms | Ratio |
| --- | ---: | ---: | ---: |
| `registers dot 262144` | 9.803 | 5.821 | **1.68×** |
| `histogram` | 0.584 | 0.478 | **1.22×** |
| `matrix_multiply` | 0.157 | 0.133 | **1.18×** |
| `list_pipeline` | 0.137 | 0.119 | **1.15×** |
| `tree_reduce` | 0.383 | 0.350 | 1.09× |
| `array_map_reduce` | 0.183 | 0.169 | 1.08× |
| `binary_search` | 0.823 | 0.761 | 1.08× |
| `registers lookup 131072` | 23.797 | 22.059 | 1.08× |
| `run_length` | 0.557 | 0.521 | 1.07× |
| `integer_recurrence` | 0.272 | 0.256 | 1.06× |
| `option_pipeline` | 0.371 | 0.357 | 1.04× |
| `expression_eval` | 0.220 | 0.213 | 1.03× |
| `prefix_scan` | 0.234 | 0.228 | 1.03× |
| `registers recurrence 1048576` | 3.363 | 3.299 | 1.02× |
| `array_filter` | 0.249 | 0.247 | 1.01× |
| `prime_sieve` | 0.753 | 0.750 | 1.00× |
| `gcd` | 2.085 | 2.091 | 1.00× |
| `csv_numbers` (disclosed regression) | 0.387 | 0.390 | 0.99× |
| `dot_product` (disclosed regression) | 0.252 | 0.256 | 0.99× |
| `decimal_format` (disclosed regression) | 0.391 | 0.405 | 0.97× |
| `fibonacci` (disclosed regression) | 0.227 | 0.237 | 0.96× |

## 2. Fresh project compilation (no Wasm cache, paired interleaved rounds)

All compiler benchmarks run pinned to `taskset -c 4-11` with all four arms
(`base_source`, `base_shared`, `opt_source`, `opt_shared`) rotated and
interleaved inside each round. Round totals sum all entries in a round before
taking the median. Within each compiler, source and shared modes produced
bit-identical Wasm on every single round and entry.

### Physics shared bundle (`paired_fresh_physics_auto.csv`, 10 paired rounds, auto workers)

Shared bundle: `ink/physics`, `ink/physics/scene`, `ink/physics/shapes`,
`ink/physics/rigid`. Preparation: `401.8 ms` baseline vs `400.9 ms` optimized.

| Arm | Round median wall ms | CPU ms | Load ms | Emit ms | vs `base_shared` | vs own `source` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `base_source` | 717.2 | 2,257.9 | 64.9 | 286.4 | — | — |
| `base_shared` | 643.2 | 1,703.0 | 153.5 | 271.4 | 1.00× | -10.3% |
| `opt_source` | 677.4 | 2,429.7 | 63.4 | 237.2 | — | — |
| `opt_shared` | **534.6** | 1,810.3 | **93.1** | **234.6** | **1.20×** | **-21.1%** |

Per-entry medians (wall ms):

| Entry | `base_source` | `opt_source` | `base_shared` | `opt_shared` | `opt_shared` vs `base_shared` |
| --- | ---: | ---: | ---: | ---: | ---: |
| `physics` | 219.8 | 192.9 | 149.6 | **123.6** | **1.21×** |
| `prepared-physics` | 217.6 | 185.7 | 188.5 | **134.0** | **1.41×** |
| `hardening` | 279.0 | 288.5 | 303.2 | **280.9** | **1.08×** |

### Math and codec shared bundle (`paired_fresh_math_codec_auto.csv`, 10 paired rounds, auto workers)

Shared bundle: `ink/codec`, `ink/math`. Preparation: `216.4 ms` baseline vs
**`181.8 ms`** optimized (`1.19×`).

| Arm | Round median wall ms | CPU ms | Load ms | Emit ms | vs `base_shared` | vs own `source` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `base_source` | 665.4 | 2,165.0 | 82.9 | 222.8 | — | — |
| `base_shared` | 648.1 | 2,035.7 | 113.4 | 208.2 | 1.00× | -2.6% |
| `opt_source` | 658.5 | 2,222.7 | 78.3 | 198.6 | — | — |
| `opt_shared` | **631.4** | 2,074.4 | **85.6** | 200.4 | **1.03×** | **-4.1%** |

Per-entry medians (wall ms):

| Entry | `base_source` | `opt_source` | `base_shared` | `opt_shared` | `opt_shared` vs `base_shared` |
| --- | ---: | ---: | ---: | ---: | ---: |
| `numeric` | 74.9 | 69.3 | 69.2 | **45.7** | **1.51×** |
| `codec` | 85.4 | 84.9 | 91.3 | **82.3** | **1.11×** |
| `physics` | 206.8 | 180.9 | 199.1 | 196.5 | 1.01× |
| `hardening` | 284.0 | 292.2 | 292.8 | 289.9 | 1.01× |

In the prior `2026-12-21-shared` study, sharing `math+codec` under automatic
workers cost `+4.6%` elapsed time. With `SQSHD1` zero-copy `mmap` loading,
lazy symbol interning, per-module ownership, and live-DAG parallel-check
gating, `math+codec` sharing is now **4.1% faster** than fresh source
(`631.4 ms` vs `658.5 ms`), and load overhead dropped from `113.4 ms` to
`85.6 ms`.

### Math and codec single-worker (`paired_fresh_math_codec_serial.csv`, 6 paired rounds, `--workers 1`)

| Arm | Round median wall ms | Load ms | Emit ms | vs own `source` |
| --- | ---: | ---: | ---: | ---: |
| `base_source` | 1,452.8 | 165.7 | 298.2 | — |
| `base_shared` | 1,405.1 | 195.3 | 298.8 | -3.3% |
| `opt_source` | 1,456.0 | 166.8 | 300.8 | — |
| `opt_shared` | **1,392.1** | **183.3** | 301.0 | **-4.4%** |

### Standalone fresh builds (`paired_fresh_standalone.csv`, 6 paired rounds, auto workers)

| Entry | Baseline wall ms | Optimized wall ms | Speedup | Emit before → after ms |
| --- | ---: | ---: | ---: | ---: |
| `ink/examples/d2_lighting.sq` | 158.0 | **152.0** | **1.04×** | 53.2 → 49.1 |
| `ink/examples/animation.sq` | 68.9 | **67.6** | 1.02× | 16.4 → 14.4 |
| `tests/std/iter.sq` | 105.6 | **104.6** | 1.01× | 43.6 → 43.7 |
| `ink/examples/cinematic.sq` (disclosed regression) | 97.9 | 105.4 | 0.93× | 14.3 → 21.3 |

### Parallel and serial Wasm byte stability (`stability.txt`)

`measure.py --stability --rounds 6` ran 30 fresh parallel builds of
`ink/tests/hardening.sq` across `workers = 0, 2, 4, 8, 16`, plus one
single-worker (`--frontend-workers 1`) build. All 31 builds produced the exact
same SHA-256:
`ffe8e20fb286b01807203c6eec4d53ec2e3917c6f9a13f657f8c2fbc4dac3ade`.

Previously, `w=1` serial and parallel builds of `hardening.sq` diverged
because `function_calls.goose` skipped external `$worker` recursive
specialization under `parallel_readonly`. Enabling `resolveWorkerSpec` for
external calls in workers and tightening `checkInlineLimit` eliminated that
divergence across all seven checked projects (`iter.sq`, `numeric`, `codec`,
`physics`, `prepared-physics`, `hardening`, and `d2_lighting`).

## 3. Full Ink test suite — Native AOT, fresh vs cached (`ink_suite_comparison.csv`)

106 modules, 576 tests, 8,894 assertions (`--jobs 4`, CPUs `0-3,12-15`,
`nativeModules = 93` on both baseline and optimized via `WTIME_AOT_BIN`):

| Mode | Cache state | Baseline ms | Optimized ms | Speedup |
| --- | --- | ---: | ---: | ---: |
| Native default (`native=93`) | Empty caches (cold compile + AOT) | 6,157.5 | **5,303.9** | **1.16×** |
| Native default (`native=93`) | Warm native cache, **fresh Wasm (`--no-cache`)** (median of 3 pairs) | 5,270.9 | **4,402.0** | **1.20×** |
| Native default (`native=93`) | **Warm both caches (cached)** (median of 3 pairs) | 2,828.6 | **2,136.9** | **1.32×** |

Compare strictly separately with the interpreter-only fresh run in Section 1
(`92,823.4 ms → 12,500.3 ms`, **7.43×**, `nativeModules = 0`).

## 4. Verification

- Full compiler gate (`PATH="$PWD/build/wabt-1.0.42/bin:$PATH" python3 scripts/test_compiler.py --jobs 6`):
  **PASS** (57 s): `harness`, `release-build`, `goose-host-build`,
  `verify-{goosehash_constants,lexer_pow10,bytes_pow10}`, `reference-direct`,
  `reference-uniqueness`, `reference-fixtures` (zero fixture diffs),
  `cli-build`, `cli-test`, `host-test` (26/26 including float/SIMD/large-frame
  interpreter tests), `editor-corpus`, `cli-integration` (26/26
  `test_projects.py` including `SQSHD1` selective reuse/corrupt-fallback and
  medium-project/local-compaction determinism), `guest-rejections` (418/418),
  `guests-std` (53 modules, 140 tests, 2,504 assertions), `guests-lang` (273
  modules, 427 tests, 10,871 assertions).
- Native C queue whitebox test (`compiler-goose/native/tests/persistent_queue_test.c`): **PASS**.
- 359-entry survey replay (`replay.txt`): **359/359 PASS** (`344` direct builds,
  `7` Pen sessions, `4` contextual Gdev/HTTP entries via `project_entries.py`,
  `4` expected rejections).

## 5. Disclosed regressions and limitations

1. **`ink/examples/cinematic.sq` (+7.5 ms / 0.93×):** Has `81,489` Core nodes
   (`>= 75k` parallel emit gate) with only `60` queued functions (`14.3 ms`
   serial emit), so opening an emit worker pool adds `~7 ms` of fork overhead.
   A tighter queued-function or weighted-body gate could avoid forking on
   low-function-count high-node modules.
2. **`hardening [source]` (+8–9 ms / ~3% vs `b3316f8b`):** Reflects two
   deliberate semantic/codegen additions between `b3316f8b` and `cd758945`:
   opportunistic array bounds proofs from `1afb1d1a`/`297f066d` across 171
   modules and restored external `$worker` recursive specialization parity in
   parallel emit (producing `ffe8e20f...` matching `w=1`). On `hardening
   [shared]`, the new `SQSHD1` loader more than offsets this (`303.2 → 280.9 ms`,
   `1.08×`).
3. **Sub-millisecond `register_loops.py` floor cases:** `fibonacci` (`0.96×`,
   `+10 µs`), `decimal_format` (`0.97×`, `+14 µs`), `csv_numbers` (`0.99×`,
   `+3 µs`), and `dot_product` (`0.99×`, `+4 µs`) sit at ~0.2–0.4 ms where
   larger interpreter dispatch/decode tables slightly increase I-cache
   footprint; geometric mean across all 21 cases is `1.074×` and float/SIMD/
   large-frame workloads speed up `7×–12×`.
4. **CPU time on parallel medium builds:** Lowering the parallel emit gate to
   `75k` trades modest extra multi-core CPU (`~10%` on `physics`) for `14–41%`
   wall-clock speedups. Single-worker (`--workers 1`) builds do not fork emit
   workers and preserve serial CPU usage.

## 6. Independent verification of the optimized release binaries

The compiler, host and CLI at `da9dccdd` matched the three optimized
SHA-256 values above. Three uncached interpreter runs of Ink's
`tests/hardening.sq` passed all 101 assertions each, including the NaN
foot-placement check that failed on an experimental host. Full Ink runs
with four jobs and `--no-cache` passed all 576 tests and 8,894 assertions
in 12.35 s with `--interpreter` and 5.50 s with default execution
(93 native modules). These are single verification runs.

The bounds survey replay accepted all 36 positive probes and rejected
all 36 negative controls. The sorter produced identical 10,109-byte
modules in strict and runtime-check modes with zero and 64 extra imports.
All four modules matched the stable reference order at 13 input sizes.

The hardware check used the Gdev and Ink revisions pinned in
`benchmarks/project_entries.py`. A fresh eight-worker build of Gdev's
`src/main.sq` passed Wasm validation. The installed player used the
older Blot ABI, so the checksum-verified Goose Pen 0.2.4 player ran
the compiled bundle with the archived scene and assets. The inspected
640×480 opening frame on an NVIDIA GeForce RTX 2070 SUPER with Vulkan
had 101 sprites, seven draws and zero rejections. Its PNG matched the
`b3316f8b` and `297f066d` runs byte for byte. This check covers one frame.

- Wasm SHA-256 `30dae71b7496e8be06334c4b38612707b74afc9367833535e36b5a5a0f65d1e2`
- PNG SHA-256 `c9f623021ce3eab4c49e7699b503dfcafc73c09e00672cfc76db168de0040c89`
