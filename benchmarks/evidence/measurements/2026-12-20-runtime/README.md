# Guarded loops and text search

Scanning 1,048,576 integers for the first zero went from 1,248 ms to
102 ms with **the same Wasm**. The interpreter previously executed
each instruction individually when a loop contained a conditional exit.
Squid's [Goose patch](../../../../scripts/wtime-0.18.10.patch) lets wtime
keep the loop's values in registers through one level of conditional
branches. Nested conditions and branches beyond the loop region fall
back to ordinary dispatch. Metered conditional loops keep per-instruction
fuel accounting.

![Median elapsed times for the scan, text operations and arithmetic control](runtime.svg)

| Workload | Before, ms | After, ms | Speedup |
| --- | ---: | ---: | ---: |
| Scan to the final zero, 1,048,576 integers | 1,247.70 | 102.37 | 12.19× |
| Arithmetic control, 1,048,576 iterations | 90.92 | 98.08 | 0.93× |
| Trim 524,288 Unicode scalars | 1,430.64 | 28.57 | 50.07× |
| Repeated prefix in Text | 1,754.68 | 63.21 | 27.76× |
| Repeated prefix in String | 1,378.86 | 62.85 | 21.94× |
| Reverse byte search | 308.78 | 62.24 | 4.96× |
| Find a comma in 262,144 scalars | 700.47 | 263.73 | 2.66× |

The [loop cases](../../../runtime-boundaries/loops.sq) isolate the host.
The [search cases](../../../runtime-boundaries/search.sq) include the
library changes. Trimming now copies a contiguous slice in bulk. Search
builds a table of matching prefixes only after spending a delimiter's
length of work on failed comparisons for a long delimiter. This keeps
worst-case search linear. The three repeated-prefix inputs deliberately
make almost all of a 128-element pattern match at many positions in an
8,192-element buffer. The comma case uses a single-character delimiter.

## How broadly does this help?

On the [18 idiomatic programs](../../../idiomatic) the median of the
individual speedups was **1.07× elapsed and 1.05× CPU**. CSV parsing and
decimal formatting improved by 1.48× and 1.51× in CPU time. Expression
evaluation, GCD and tree reduction took 1–4% longer by the wall clock.
The arithmetic control also took 8% longer while its CPU time fell from
70.13 to 67.19 ms. The machine was shared with other builds, so small
differences are inconclusive.

For seed 7 both interpreter builds agreed with the C and corrected x64
native backends on every program. In the original x64 compiler two
successive vector locals could share a register. The final reduction in
matrix multiplication overwrote the second partial sum and doubled the
first, returning 222337664. The patched compiler checks the physical
register before combining the operations. The package check requires
222989440. Native execution is excluded from all timings here.

## Reproduction

The baseline is `cf786063`. Use the same CLI for both sides, setting
`SQUID_GOOSE_HOST` to each host in turn. Use the same compiled modules
for the loop and idiomatic programs. Compile search.sq separately with
each revision's standard library. The timed commands start fresh
processes and include startup, module loading, input construction and
result transport. Compilation is outside the timer.

```sh
build/squid build benchmarks/runtime-boundaries/loops.sq build/loops.wasm
build/squid build benchmarks/runtime-boundaries/search.sq build/search.wasm
build/squid run build/loops.wasm scan 1048576
build/squid run build/loops.wasm count 1048576
build/squid run build/search.wasm trim 524288
build/squid run build/search.wasm scalars 8192
build/squid run build/search.wasm ascii 8192
build/squid run build/search.wasm reverse 8192
build/squid run build/search.wasm comma 262144
```

[Measurements and SHA-256 identities](results.json) include every result
and paired sample. The Linux x64 host used a Ryzen 7 3800X, logical CPU 6,
Goose v2026.6-11, Clang 23.1.7 and wtime 0.18.10. After one warm-up pair,
alternate the order of the two commands for eight pairs per focused case
and six pairs per idiomatic program (`run 7`). Check each answer, then
divide the before median by the after median. CPU time is the sum of
child user and system time.
