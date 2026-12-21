# Transitive bounds, clamping and nonempty slices

Squid `07508331` adds the last three cases from the [flow survey](../README.md).
The [regression fixture](../../../../../compiler-goose/tests/fixtures/flow_limits.sq)
tests the combined rules. The [CLI tests](../../../../../tests/cli/test_index_proofs.py)
also exercise stale bindings, missing guards, signed comparisons, a function
named `min` that ignores the cap and a prelude with its comparison reversed.

For the original `clamp` and `slice` probes, the baseline rejected strict
compilation and the candidate accepted it. In runtime index mode both
compilers produced the same answers on inputs 0, 1, 2 and 4,294,967,295.
The [Wasm comparison](checks.diff) shows one fewer bounds trap per probe.
Clamping went from 4,970 to 4,961 bytes and slicing from 4,998 to 4,989.
The slice constructor still checks its endpoints. No runtime speedup was measured.

## Fresh builds

| Workload | Before (ms) | After (ms) | Paired change (ms) | 95% interval (ms) |
| --- | ---: | ---: | ---: | ---: |
| Ink 2D lighting | 205.86 | 200.12 | -4.77 | [-10.11, -1.44] |
| Ink hardening | 368.11 | 360.83 | -9.05 | [-14.34, -3.52] |
| Strict proof fixture | 21.29 | 20.51 | -0.83 | [-2.14, -0.19] |
| 96 proven indices | 15.28 | 15.88 | -0.38 | [-1.05, +1.13] |
| 96 wrong-array guards | 19.92 | 19.41 | -0.87 | [-2.75, -0.20] |

Each row compares 64 adjacent pairs, four in each order per block of eight.
The first two columns are medians. The paired change and its 95% sign-test
interval use the within-pair differences, candidate minus baseline. The
host was shared, so nearby timings can correlate. The [mixed run](timing.csv)
and [wrong-array control](misses.csv) repeat the prior workloads. These
measure the cost on existing programs. The synthetic rows exercise the
earlier index rules. The previous compiler rejects the new fixture.

## Reproduction

Use release compilers built with Goose `v2026.6-11` and Clang 23 from
`d16bf558` (variant 0) and `07508331` (variant 1). Use the adjacent Ink
checkout at `e7fbfcb3` and a Ryzen 7 3800X. The harness launches a fresh
compiler process per build with warm filesystem caches, removes the prior
output and checks its hash after timing. Set `before` and `after` to the
two executable paths.

```sh
a=benchmarks/evidence/measurements/2026-12-21-flow
results=$(mktemp -d)
taskset -c 4-11 python3 "$a/flow.py" time "$after" 8 --baseline "$before" > "$results/timing.csv"
taskset -c 4-11 python3 "$a/flow.py" misses "$after" 8 --baseline "$before" > "$results/misses.csv"
python3 "$a/flow.py" summary "$results"
```

For the Wasm comparison, use `source(OPEN[name])` from [flow.py](../flow.py)
with `name` set to `clamp` or `slice`. Compile each with `build-project`,
`--std-root std --prelude std/prelude.sq --runtime-index-checks`, validate
with WABT and compare the two `wasm2wat` outputs.

Compiler SHA-256 values in baseline and candidate order follow.

```
6ca2f367f33f63a9bcf54da2a9a1cdde2a57a9d140b0e6a72879bcd986fe7ccc
40d37b5875a08c2352df695f18ae791b90ef6bb7ba8baa0f5ee4a23d70000007
```
