# Faster interpreter dispatch and guest calls

Compared with `151a42cb`, the median speedup across [18 programs](../../../idiomatic)
was **5.45× on a warm host** and **1.37× with a fresh CLI process**.
Run-length encoding fell from 13.08 to 0.90 ms warm. Starting a new process
each time took 6.32 ms, down from 19.39 ms.

![Warm and fresh process speedups over 151a42cb](speedup.svg)

The default interpreter spends less time choosing which instruction to run.
It handles more arithmetic and memory operations directly, remembers recent
memory page offsets and combines common comparisons and jumps. Scalar
loops can call guest helpers while keeping local values in registers.
Tests exercise signed remainder, vector values across recursive calls,
memory growth, out-of-bounds accesses and traps inside guest functions.

## Current change

Each time is a median in milliseconds. Each speedup divides the two
medians. Suite numbers use the median of the first 18 ratios. The final
three rows use [larger kernels](../../../runtime-boundaries/registers.sq).

| Workload | Warm before → after | Speedup | Fresh CLI before → after | Speedup |
| --- | ---: | ---: | ---: | ---: |
| `array_filter` | 2.395 → 0.426 | 5.62× | 8.441 → 5.913 | 1.43× |
| `array_map_reduce` | 1.572 → 0.301 | 5.23× | 7.447 → 5.818 | 1.28× |
| `binary_search` | 2.707 → 1.337 | 2.02× | 8.384 → 6.920 | 1.21× |
| `csv_numbers` | 4.426 → 0.694 | 6.37× | 9.782 → 5.914 | 1.65× |
| `decimal_format` | 4.163 → 0.681 | 6.11× | 9.930 → 5.915 | 1.68× |
| `dot_product` | 2.209 → 0.415 | 5.33× | 8.123 → 6.026 | 1.35× |
| `expression_eval` | 2.235 → 0.370 | 6.04× | 7.846 → 5.778 | 1.36× |
| `fibonacci` | 0.491 → 0.338 | 1.46× | 5.810 → 5.533 | 1.05× |
| `gcd` | 4.632 → 3.318 | 1.40× | 9.852 → 8.582 | 1.15× |
| `histogram` | 2.581 → 1.014 | 2.54× | 7.711 → 6.110 | 1.26× |
| `integer_recurrence` | 4.332 → 0.494 | 8.76× | 10.434 → 5.677 | 1.84× |
| `list_pipeline` | 0.830 → 0.214 | 3.87× | 6.411 → 5.443 | 1.18× |
| `matrix_multiply` | 1.309 → 0.278 | 4.72× | 6.887 → 5.784 | 1.19× |
| `option_pipeline` | 4.441 → 0.580 | 7.65× | 10.126 → 5.849 | 1.73× |
| `prefix_scan` | 2.582 → 0.400 | 6.46× | 7.771 → 5.520 | 1.41× |
| `prime_sieve` | 4.076 → 1.345 | 3.03× | 9.029 → 6.509 | 1.39× |
| `run_length` | 13.080 → 0.897 | 14.58× | 19.389 → 6.320 | 3.07× |
| `tree_reduce` | 3.488 → 0.627 | 5.56× | 9.398 → 5.824 | 1.61× |
| `lookup` | 75.588 → 37.383 | 2.02× | 79.459 → 43.720 | 1.82× |
| `dot` | 81.202 → 11.610 | 6.99× | 87.280 → 18.695 | 4.67× |
| `recurrence` | 75.400 → 6.588 | 11.45× | 82.743 → 11.361 | 7.28× |

## Across two runtime changes

A separate run against the older `d9568434` host measured **22.90× warm**
and **2.50× with a fresh CLI process**. This includes the [previous loop
and vector work](../2026-12-20-registers/README.md). Both hosts ran the same
Wasm for each comparison. The two comparisons also used identical modules,
arguments and expected results.

![Warm and fresh process speedups over d9568434](cumulative.svg)

| Workload | Warm before → after | Speedup | Fresh CLI before → after | Speedup |
| --- | ---: | ---: | ---: | ---: |
| `array_filter` | 12.448 → 0.441 | 28.25× | 18.150 → 5.842 | 3.11× |
| `array_map_reduce` | 7.141 → 0.320 | 22.32× | 12.149 → 5.469 | 2.22× |
| `binary_search` | 37.157 → 1.296 | 28.67× | 43.670 → 6.613 | 6.60× |
| `csv_numbers` | 6.739 → 0.644 | 10.46× | 11.993 → 5.974 | 2.01× |
| `decimal_format` | 7.403 → 0.660 | 11.22× | 12.583 → 5.879 | 2.14× |
| `dot_product` | 9.489 → 0.404 | 23.48× | 16.524 → 5.966 | 2.77× |
| `expression_eval` | 2.617 → 0.396 | 6.60× | 7.959 → 5.290 | 1.50× |
| `fibonacci` | 0.491 → 0.357 | 1.37× | 5.649 → 5.428 | 1.04× |
| `gcd` | 4.759 → 3.507 | 1.36× | 9.420 → 8.394 | 1.12× |
| `histogram` | 25.373 → 0.984 | 25.78× | 31.047 → 6.169 | 5.03× |
| `integer_recurrence` | 22.715 → 0.552 | 41.15× | 28.484 → 5.501 | 5.18× |
| `list_pipeline` | 4.176 → 0.236 | 17.69× | 9.143 → 5.371 | 1.70× |
| `matrix_multiply` | 4.930 → 0.262 | 18.85× | 10.920 → 5.831 | 1.87× |
| `option_pipeline` | 23.921 → 0.625 | 38.30× | 29.456 → 5.864 | 5.02× |
| `prefix_scan` | 9.525 → 0.393 | 24.26× | 15.614 → 5.510 | 2.83× |
| `prime_sieve` | 36.073 → 1.318 | 27.37× | 41.654 → 6.313 | 6.60× |
| `run_length` | 24.319 → 0.937 | 25.97× | 29.313 → 6.521 | 4.50× |
| `tree_reduce` | 4.444 → 0.660 | 6.73× | 9.733 → 5.625 | 1.73× |
| `lookup` | 1161.383 → 37.616 | 30.87× | 1159.055 → 43.747 | 26.49× |
| `dot` | 354.243 → 11.599 | 30.54× | 359.931 → 18.058 | 19.93× |
| `recurrence` | 353.352 → 6.267 | 56.38× | 353.212 → 12.229 | 28.88× |

## Reproduction

The [runner](../../../tools/register_loops.py) alternates order and discards
a warmup pair. The warm measurement sends eight pairs of calls to already
running hosts with the module loaded. The fresh measurement launches the
same CLI on prebuilt Wasm for six pairs, changing the host via
`SQUID_GOOSE_HOST`. Neither includes compiling Squid source. Every response
matched both the C backend and native AOT on Linux x64 (Ryzen 7 3800X).
The [current](results.json) and [two-update](cumulative.json) records
include all timings in nanoseconds and executable and module fingerprints.

Save the hosts built at `151a42cb` and `d9568434` before rebuilding the
current CLI, compiler and host. Run once for each saved host.

```sh
taskset -c 6 python3 benchmarks/tools/register_loops.py \
  /path/to/saved-host build/squid-host-goose build/runtime.json \
  --pairs 8 --cli-pairs 6
```
