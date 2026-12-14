# Compiling Gdev under one second with Squid 0.13.0

Squid **0.13.0** (`a2e0bdb5` compiler binary) compiled all 341 modules of
Gdev to WebAssembly in **491 ms** median (8 workers, source-only, 24 adjacent
pairs against `0.12.1`), **544 ms** with 115 verified std and Ink modules
(20 pairs), and **962 ms** end-to-end through `wtime-aot --blot-cdylib --backend x64`
(10 pairs) on a shared Ryzen 7 7800X3D.

Against the local `0.12.1` release build (`44ff69a8`), it retired **8.4% fewer
user instructions** (24/24), emitted **13.8% smaller Wasm** (`8.45 MB` to
`7.29 MB`, −1.16 MB), cut 1-worker build instructions by **14.8%** and import
requests by **96.7%** (`638,878` to `21,236`), and left **15 of 16** Suite 1
medium benchmark Wasm sizes byte-identical.

![Compiling Gdev with Squid 0.13.0: Squid to Wasm and wtime-aot to native x64](overview.svg)

## Five-mode cold builds (20 rotated rounds)

| Compiler | Modules checked | Elapsed ms | CPU ms | Billion user instructions | Wasm MB |
|---|---:|---:|---:|---:|---:|
| 0.11.1 | 341 | 698 | 3,565 | 27.17 | 8.45 |
| 0.12.1 (`44ff69a8`) | 341 | 628 | 3,322 | 24.48 | 8.45 |
| 0.13.0 (`a2e0bdb5`) | 341 | 694 | 3,168 | 22.42 | 7.29 |
| 0.12.1 + std & Ink lib | 226 | 640 | 2,655 | 18.88 | 8.45 |
| 0.13.0 + std & Ink lib | 226 | 544 | 2,439 | 17.23 | 7.29 |

Each row shows medians across 20 fresh processes. Savings below use pairs
within each round with 95% bootstrap intervals (20,000 resamples); positive
values mean less time, CPU, instructions or bytes.

| Change | Elapsed saving | CPU saving | Instruction saving | Wasm saving |
|---|---:|---:|---:|---:|
| 0.11.1 to 0.13.0, source | 7.9% [−1.9, 16.7] (14/20) | 12.3% [8.4, 14.8] (19/20) | 17.43% [17.41, 17.49] (20/20) | 13.78% (20/20) |
| 0.12.1 to 0.13.0, source (5-way) | 3.0% [−8.7, 7.7] (11/20) | 4.3% [2.6, 5.5] (18/20) | 8.42% [8.38, 8.49] (20/20) | 13.78% (20/20) |
| 0.12.1 to 0.13.0, library | 14.2% [6.2, 19.3] (17/20) | 7.0% [5.5, 10.3] (19/20) | 8.72% [8.69, 8.76] (20/20) | 13.78% (20/20) |
| 0.13.0, source to library | 12.6% [6.2, 23.1] (15/20) | 21.2% [18.8, 23.3] (20/20) | 23.16% [23.13, 23.18] (20/20) | 0.00% |

During the 5-way run, background workloads pushed host load above 9, adding wall
variance across the three intervening modes between `0.12.1` and `0.13.0`
(paired elapsed favored `0.13.0` in 11/20 rounds even though its unpaired
median landed higher). The adjacent 24-pair follow-up below compares the two
local source builds directly back-to-back.

Preparing the 115-module std and Ink library once took **0.94 s** for `0.12.1`
and **0.82 s** for `0.13.0` (19.32 MB portable bundle, 68.54 MB local
image).

## Head-to-head against Squid 0.12.1

![Head-to-head comparisons against Squid 0.12.1 on Gdev](pipeline.svg)

### Adjacent 8-worker source builds (24 alternating pairs)

| Metric | 0.12.1 (`44ff69a8`) | 0.13.0 (`a2e0bdb5`) | Median paired saving [95% CI] | Wins |
|---|---:|---:|---:|---:|
| Elapsed time to Wasm | 498.7 ms | 490.6 ms | 4.03% [2.15, 7.11] (−19.9 ms) | 18/24 |
| Total CPU time | 2,781.5 ms | 2,693.4 ms | 3.83% [1.63, 6.65] (−103.5 ms) | 20/24 |
| User instructions | 24.49B | 22.43B | 8.41% [8.38, 8.46] (−2.06B) | 24/24 |
| Wasm size | 8,452,682 B | 7,288,291 B | 13.78% (−1.16 MB) | 24/24 |

### End-to-end `squidc` + `wtime-aot --blot-cdylib --backend x64` (10 alternating pairs)

| Metric | 0.12.1 (`44ff69a8`) | 0.13.0 (`a2e0bdb5`) | Median paired saving [95% CI] | Wins |
|---|---:|---:|---:|---:|
| `squidc` (8 workers) | 665.2 ms | 617.1 ms | 1.85% [−15.29, 16.82] | 7/10 |
| `wtime-aot` x64 | 379.8 ms | 329.3 ms | 20.21% [−4.34, 23.22] | 8/10 |
| **Total end-to-end** | **1,034.5 ms** | **962.3 ms** | **8.62% [−11.08, 20.50]** | **7/10** |
| Output `.wasm` | 8,452,682 B | 7,288,339 B | 13.78% (−1.16 MB) | 10/10 |
| Output `.so` | 11,145,880 B | 10,756,760 B | 3.49% (−389 KB) | 10/10 |

On quieter runs outside this shared window (5 alternating pairs), the same
end-to-end build dropped from `825.9 ms` (`572.8 + 247.0 ms`) to `740.8 ms`
(`533.5 + 208.0 ms`).

### Single-worker cold builds (5 alternating pairs)

| Metric | 0.12.1 (`44ff69a8`) | 0.13.0 (`a2e0bdb5`) | Median paired saving [95% CI] | Wins |
|---|---:|---:|---:|---:|
| Elapsed time to Wasm | 2,074.7 ms | 1,876.0 ms | 8.90% [0.66, 15.93] | 5/5 |
| Total CPU time | 2,093.4 ms | 1,894.5 ms | 8.67% [1.75, 15.30] | 5/5 |
| User instructions | 24.64B | 20.98B | 14.84% [14.84, 14.86] | 5/5 |
| Wasm size | 8,453,750 B | 7,259,290 B | 14.13% (−1.19 MB) | 5/5 |
| Import requests (profiled) | 638,878 | 21,236 | 96.68% | — |
| Visited imported type entries (profiled) | 1,847,643 | 1,520,385 | 17.71% | — |

## What changed

- **Frontend reuse & embedded prelude:** enabled compact associated imports and
  the embedded prelude across both parallel and 1-worker builds (removing the
  `parse_workers != 1` guard), indexed canonical exports in `ValueCatalog`, and
  pooled serial prelude producer/method slots on `Engine`.
- **Type checker, lowering & uniqueness hot paths:** replaced hot out-of-line
  Goose enum-equality calls (`types::Tag`, `Error`, `ObligationKind`,
  `iface::Kind`) with inline `match` predicates; added fast paths in `head`,
  `resolve`, `resolveChild`, `freeVariablesMode`, `finishSecondaryTypes`, and
  `pendingLiteralKind`; reused guarded per-engine scratch tables across modules
  in `check_factory`, `core_builder`, and `uniqueness`.
- **Direct backend, lambda sets & parallel emit:** made caller inlining caps
  loop-aware (`loop_depth > 0 ? 8192 : 3072`, capping non-loop inlining above
  `8192 B` for oversized callers) while preserving small/loop inlining
  thresholds; pushed `holds()` into only consuming arms in `lambda_sets`; rolled
  up stage-value hashing, deduplicated staged dep/read tracking, and synced
  `<= 16 B` inline rodata bytes in worker sync deltas.

## Runtime & integration verification

The [verification record](verification.json) captures all correctness and
runtime checks for the exact measured binary (`7d90a68c...`):

- **Idiomatic Wasm (18 workloads, Deno 2.9.7 / V8, 3 compile rounds, 31 interleaved samples):**
  Squid **0.13.0** beat Rust Wasm `-O3` on **18 of 18** workloads (**0.51×**
  geomean runtime, closest lead `run_length` at `0.93×`), compiled in **41.4 ms**
  vs **59.0 ms** geomean (**0.70×** Rust), emitted **4.8–7.5 KiB** vs
  **1.56–1.58 MiB** `.wasm`, and matched all 126 outputs across 7 seeds
  ([results](idiomatic/results.json), [chart](idiomatic/idiomatic_overview.svg)).
- **Suite 1 medium runtime (16 benchmarks, 5 reps, 2 warmups, `wtime-aot`):**
  **15 of 16** programs emit identical Wasm byte counts (`+0 B`); `respond`
  changed by `+337 B` (`20,546` to `20,883 B`). Geomean runtime ratio vs
  `0.12.1` was `1.0158` (`+1.58%` host noise across byte-identical Wasm, within
  the 5% runtime budget).
- **WABT-validated serial builds:** Gdev (341 modules, `7,259,290 B`), Wchair
  (124 modules, `4,526,448 B` → `3,778,218 B`, −16.5%), and all Ink modules
  (248 modules, byte-identical `4,751 B`).
- **Inference step cutoffs:** [boundaries.py](../2026-12-12-gdev-literals/boundaries.py)
  matched `0.12.1` on every literal range and associated-type cutoff
  (`3,557/3,558`, `3,595/3,596`, `3,747/3,748`, both 1 and 8 workers).
- **Live NVIDIA RTX 4080 SUPER Vulkan first frame:** `0.12.1` source, `0.13.0`
  source, and `0.13.0 + lib` all passed 6/6 `run_pen.py` checks and produced
  the exact same golden `frame.png` SHA-256
  (`19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8`) and
  `frames.trace` SHA-256
  (`21cd78655c31c0cb4c522c6e2d8b4ece44c8bbd6246cf22625ecb3c72b8356d8`).

## Reproduce

Run from the repository root with Python, NumPy, Matplotlib, WABT,
`wtime-aot`, and Linux user instruction counter access. Set `OLD`, `BASE`, and
`NEW` to the `0.11.1`, `0.12.1`, and candidate `squidc` binaries and `INPUTS`
to the parent directory containing `gdev` and `ink`.

```sh
export PYTHONPATH=.
d=benchmarks/evidence/measurements/2026-12-14-gdev-subsecond
python3 "$d/measure_subsecond.py" "$OLD" "$BASE" "$NEW" --root "$INPUTS" --pairs 20 --e2e-pairs 10 --serial-pairs 5 > "$d/results.jsonl"
python3 "$d/measure_adjacent.py" "$BASE" "$NEW" --root "$INPUTS" --pairs 24 > "$d/adjacent.jsonl"
python3 "$d/plot.py"
```
