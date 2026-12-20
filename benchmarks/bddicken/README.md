# `bddicken/languages` Suite: Squid vs Goose, C, C++ & Rust

> [!NOTE]
> The runner now covers Squid, Goose, C and C++. For the recorded Rust comparisons, use the [archived suite](https://github.com/mewhhaha/squid-lang/tree/41f92b9846d882ed71e0759b1171fcbd88778f3b/benchmarks/bddicken).

The November 30 run uses Squid source `affe8601`, wtime-aot `52f073e`, and native Goose `d5ae5bb`. Squid beat Goose on `levenshtein` and trailed on the other three workloads. It beat C on 3/4 workloads and C++ on 4/4.

| Workload | Squid (ms) | Goose (ms) | C (ms) | C++ (ms) | Rust (ms) |
|---|---:|---:|---:|---:|---:|
| `fibonacci` | 47.22 | 43.88 | 49.23 | 52.14 | 42.04 |
| `loops` | 37.85 | 34.53 | 120.06 | 119.83 | 119.58 |
| `levenshtein` | 45.11 | 46.14 | 54.18 | 51.61 | 39.94 |
| `hello-world` | 0.383 | 0.359 | 0.295 | 0.642 | 0.361 |

![bddicken results](https://raw.githubusercontent.com/mewhhaha/squid-lang/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-bddicken/bddicken_chart.svg)

## Protocol & Verification

- **Workloads**:
  - `fibonacci`: naive recursive `fib(37)` (`24,157,817`).
  - `loops`: `10,000 × 10,000` modulo inner loop with parameter `u = 40` (output in `195,000..204,999`).
  - `levenshtein`: Wagner-Fischer 2-row DP across all `2,556` pairs of the official 72-word dictionary (`554,324`).
  - `hello-world`: whole-process launch + stdout emit (`Hello, World!`), median wall time over 100 launches.
- **Timing**. Each language runs its in-process benchmark loop with a 500 ms warmup and a 2,000 ms measurement window across three interleaved repetitions. The charts report the best mean per language. The `hello-world` row uses the best of three medians over 100 process launches each.
- **Reproduce**:

```bash
WTIME_AOT_BIN="$PWD/build/wtime-aot" \
  taskset -c 6 python3 benchmarks/bddicken/run_bddicken.py \
  --run-ms 2000 --warmup-ms 500 --reps 3 --hello-runs 100 --out-dir build/bddicken-rerun
```

[November 30 samples and hashes](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-30-bddicken/results.json) · [November 29 run](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-29-bddicken/results.json) · [November 28 run](https://github.com/mewhhaha/squid-lang/blob/e38c1fa1dcfe460964d5bee0b08a1d41d0cb0337/benchmarks/evidence/measurements/2026-11-28-bddicken/results.json).
