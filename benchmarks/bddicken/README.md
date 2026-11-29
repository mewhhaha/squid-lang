# `bddicken/languages` Suite: Squid vs Goose, C, C++ & Rust

Compiler `680f0ef1` with wtime-aot `9133131`. Squid beat C on 3/4 and C++ on 4/4 workloads. On `loops(40)` Squid took 42.26 ms, compared with 36.80 ms for Goose and 127.01 ms for C++.

| Workload | Squid (ms) | Goose (ms) | C (ms) | C++ (ms) | Rust (ms) |
|---|---:|---:|---:|---:|---:|
| `fibonacci` | 47.89 | 44.19 | 53.58 | 54.22 | 43.95 |
| `loops` | 42.26 | 36.80 | 128.61 | 127.01 | 126.61 |
| `levenshtein` | 50.10 | 48.82 | 57.04 | 53.60 | 42.95 |
| `hello-world` | 0.418 | 0.412 | 0.331 | 0.675 | 0.380 |

![bddicken results](../evidence/measurements/2026-11-29-bddicken/bddicken_chart.svg)

## Protocol & Verification

- **Workloads**:
  - `fibonacci`: naive recursive `fib(37)` (`24,157,817`).
  - `loops`: `10,000 × 10,000` modulo inner loop with parameter `u = 40` (output in `195,000..204,999`).
  - `levenshtein`: Wagner-Fischer 2-row DP across all `2,556` pairs of the official 72-word dictionary (`554,324`).
  - `hello-world`: whole-process launch + stdout emit (`Hello, World!`), median wall time over 100 launches.
- **Timing**: For `fibonacci`, `loops`, and `levenshtein`, each language runs its in-process benchmark loop (`500 ms` warmup, `2,000 ms` measurement window) across 3 interleaved repetitions; charts report the best mean per language.
- **Reproduce**:

```bash
WTIME_AOT_BIN="$PWD/build/plb-work/wtime-9133131/wtime-aot" taskset -c 2 python3 benchmarks/bddicken/run_bddicken.py --run-ms 2000 --warmup-ms 500 --reps 3 --hello-runs 100 --out-dir build/bddicken-rerun
```

[Recorded measurements](../evidence/measurements/2026-11-29-bddicken/results.json) · [Previous November 28 run](../evidence/measurements/2026-11-28-bddicken/results.json).
