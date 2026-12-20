# Nested loops and vector arithmetic in the Squid interpreter

The median speedup across [18 existing programs](../../../idiomatic)
was **3.85× with a warm host** and **1.46× with a fresh CLI process**.
The binary-search program improved from 45.77 ms to 3.37 ms warm.
With 131,072 lookups the improvement was still 12.13× after including
process startup.

![Speedups for warm calls and fresh CLI processes](speedup.svg)

The [interpreter changes](../../../../scripts/wtime-0.18.10.patch) let
wtime translate nested control flow and common vector operations into
register instructions. This cuts the work spent pushing and popping
intermediate results. A scalar loop can now use registers even if the
function also uses vectors elsewhere. Vector arithmetic reuses wtime's
existing operations. Unsupported loops use the ordinary interpreter.

## Results

Each time is a median in milliseconds. Each speedup divides the baseline
median by the candidate median. The suite summary takes the median of
the first 18 ratios. The final three rows scale up the work in
[separate kernels](../../../runtime-boundaries/registers.sq).
All executions checked the result against the C backend. The x64 native
backend agreed on all 21 cases.

| Workload | Warm before → after | Speedup | Fresh CLI before → after | Speedup |
| --- | ---: | ---: | ---: | ---: |
| `array_filter` | 15.133 → 2.925 | 5.17× | 24.956 → 14.988 | 1.66× |
| `array_map_reduce` | 6.858 → 1.718 | 3.99× | 29.926 → 16.886 | 1.77× |
| `binary_search` | 45.773 → 3.367 | 13.59× | 71.998 → 15.831 | 4.55× |
| `csv_numbers` | 13.734 → 10.600 | 1.30× | 20.637 → 15.128 | 1.36× |
| `decimal_format` | 7.320 → 4.532 | 1.62× | 22.463 → 20.321 | 1.11× |
| `dot_product` | 11.401 → 2.652 | 4.30× | 27.300 → 17.532 | 1.56× |
| `expression_eval` | 2.801 → 2.758 | 1.02× | 11.456 → 11.465 | 1.00× |
| `fibonacci` | 0.599 → 0.626 | 0.96× | 9.552 → 8.934 | 1.07× |
| `gcd` | 5.860 → 5.873 | 1.00× | 15.679 → 17.428 | 0.90× |
| `histogram` | 26.072 → 2.869 | 9.09× | 44.328 → 17.096 | 2.59× |
| `integer_recurrence` | 36.172 → 6.922 | 5.23× | 39.860 → 15.943 | 2.50× |
| `list_pipeline` | 5.521 → 1.125 | 4.91× | 16.542 → 13.202 | 1.25× |
| `matrix_multiply` | 5.355 → 1.449 | 3.70× | 21.085 → 16.430 | 1.28× |
| `option_pipeline` | 25.957 → 5.345 | 4.86× | 40.764 → 14.705 | 2.77× |
| `prefix_scan` | 10.228 → 2.755 | 3.71× | 23.897 → 12.935 | 1.85× |
| `prime_sieve` | 39.091 → 4.427 | 8.83× | 49.638 → 12.559 | 3.95× |
| `run_length` | 24.372 → 15.033 | 1.62× | 34.281 → 26.312 | 1.30× |
| `tree_reduce` | 4.712 → 4.508 | 1.05× | 11.660 → 11.713 | 1.00× |
| `lookup` | 1509.582 → 109.413 | 13.80× | 1310.911 → 108.046 | 12.13× |
| `dot` | 478.214 → 114.994 | 4.16× | 441.115 → 114.489 | 3.85× |
| `recurrence` | 464.580 → 140.455 | 3.31× | 416.433 → 100.685 | 4.14× |

Fibonacci took 0.027 ms longer warm, and GCD took 1.75 ms longer with
a fresh CLI process. GCD changed by only 0.013 ms warm. Other jobs shared
the machine. The two timing series ran separately, so differences between
columns do not isolate startup cost.

## Reproduction

The previous host came from `d9568434`. Save its `build/squid-host-goose`
before rebuilding the current host. The [runner](../../../tools/register_loops.py)
uses one Wasm file per program for both executables. It checks each result
before accepting the sample and alternates the order after one discarded
pair. Source compilation and native reference calls are outside the timer.

```sh
python3 scripts/build_goose_host.py
python3 scripts/goose_wtime.py
export WTIME_AOT_BIN="$PWD/build/wtime-aot"
taskset -c 6 python3 benchmarks/tools/register_loops.py \
  build/loop-study/before build/squid-host-goose build/loop-study/replay.json
```

Warm timing covers ten pairs of calls over the Squid v2 pipes, including
fresh guest memory, computation, invocation cleanup and result transport.
The process and loaded module survive between calls. Fresh CLI timing
covers eight pairs of `squid run module.wasm export input` launches, each
with its own host. The original measurements ran the warm suite first
and then the fresh CLI suite. The combined replay groups both by program.

[Raw times, checksums and binary identities](results.json) were recorded
on Linux x64, Ryzen 7 3800X, logical CPU 6, Goose v2026.6-11, Clang 23.1.7
and Squid's patched wtime 0.18.10. The idiomatic programs use seed 7.
The larger cases use 131,072 lookups, 262,144 pairs for the dot product
and 1,048,576 recurrence steps.
