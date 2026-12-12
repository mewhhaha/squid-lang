# Squid development runtime results, December 12, 2026

Squid had the lowest median runtime in **46 of 46 comparisons** on this
machine. The [development revision](https://github.com/mewhhaha/squid-lang/tree/5bfb3c8b19220d1176618ff0059b4f4ef1c0cbe1)
includes compiler changes, a standard library change and edits to the Squid
programs for `calc` and `respond`. The reference programs, workload sizes,
timers and output checks are unchanged.

| Suite | 0.11.1 wins | Development wins | Development time / fastest reference¹ | Closest lead |
| --- | ---: | ---: | ---: | --- |
| Cross-language | 15/16 | 16/16 | 0.71× | scene, 1.8% |
| Idiomatic Wasm | 12/18 | 18/18 | 0.50× | run_length, 4.2% |
| Parallel | 12/12 | 12/12 | 0.34× | thumbnail, 4 threads, 2.8% |

¹ Geometric mean of the per-case ratios. These counts cover execution
time only. The smallest differences are sensitive to background load.
For example, `scene` took 70.78 ms against 72.06 ms for Goose.

More wins did not translate into a faster average in every suite.
Relative to the fastest reference, the cross-language geometric mean
was nearly unchanged (0.707× to 0.710×), Wasm improved from 0.687× to
0.501×, and parallel moved from 0.284× to 0.345×. The parallel binaries
matched the release hashes for all four implementations, so the change
in those timings reflects run conditions.

![Release and development runtime ratios across all three suites](runtime.svg)

The [compiler](https://github.com/mewhhaha/squid-lang/commit/272930ba986172bde09395ccdcc20cbb84ccf702)
and [calc](https://github.com/mewhhaha/squid-lang/commit/eff96c0d52ee2d1a3a822d00bb22e5c56e461f0a)
changes were present in the first full runs. Two other workloads then lost.
The chart uses the full reruns after changing
[binary search](https://github.com/mewhhaha/squid-lang/commit/26245d5b5c7186ebe50d97b96439ad70b0b05636)
and [respond](https://github.com/mewhhaha/squid-lang/commit/5bfb3c8b19220d1176618ff0059b4f4ef1c0cbe1).
In the final cross-language run, `calc` took 115.73 ms against 131.93 ms
for expert C++ and `respond` took 92.01 ms against 121.17 ms for streaming
Goose. The separate controls below help distinguish the effects of the
source changes from variation between runs.

## What changed

Five programs use the same push iterator machinery. An iterator now carries
both an accumulator and a flag that lets a consumer stop early. The previous
SIMD pass recognized a bare accumulator, so it still built the input arrays
in parallel lanes but consumed them one element at a time.

The compiler now checks the callback bodies, including the constructors
that set or preserve the flag. It can vectorize a sum or XOR, a prefix
scan followed by a reduction, a divisibility filter, and maps over one or
two arrays when it can prove every element continues. Other consumers
keep their original control flow. Scalar tails handle partial blocks.
The histogram optimization generates 16 successive states of an affine
recurrence in parallel, then performs each indexed write in order. This
preserves the result when two lanes hit the same counter. The compiler
also retains all constants in a chain of additions to a recurrence.

**The calc gain comes from the Squid program.** Its input generator now
uses an explicit stack with four bits per pending action. The benchmark
limits nesting to six levels. The timed code still generates and corrupts
every expression, parses it, builds the tree and evaluates it. Both versions
of the program ran on the same published 0.11.1 compiler in a separate
control. Median CPU time for 400,000 expressions fell from
[198.14 ms](calc-recursive.json) to [139.43 ms](calc-iterative.json)
over eight rounds. The other five implementations returned the same output
in both runs. The [input check](check-inputs.sh) compared 66,413,553 bytes
across 1,600,000 expressions, including malformed ones, on both compilers.

**The binary search gain comes from the standard library.** A quarter
of the queries exceed the maximum. Checking the last element first lets
those queries finish in constant time. Other calls pay for an extra load
and comparison. The first [Wasm pass](idiomatic/initial.json) finished
17/18, including all six prior losses. Binary search took 72.30 µs against
70.36 µs for Rust. On the [second pass](idiomatic/results.json) it took
51.56 µs against 69.35 µs. Only this Squid module changed between passes.
All 126 results matched the release witnesses.

**The respond gain comes from the Squid serializer.** The first
[cross-language pass](suite1/initial.json) finished 15/16. The original
serializer ran in 142.90 ms against 136.39 ms for streaming Goose. The
release compiler and the new compiler produced identical Wasm for this
program. The revised implementation hashes the six SKU bytes directly and
combines the two field names and one quantity digit into a single FNV-1a
step. The five possible quantities require three additional 256-entry
tables of 64-bit offsets, adding 6 KiB. It still writes every byte.
In a [24-round control](respond-control.json) on the 0.11.1 compiler,
the old version took 140.9 ms, expanding just the SKU loop took 140.2 ms
and the combined change took 131.5 ms. Streaming Goose took 136.7 ms.
The combined change beat the original in 22 of 24 rounds on the same core
with rotating order and matching output.
A separate [verification build](check-serializer.sh) rehashed each
completed buffer one byte at a time. All 400,000 responses matched across
91,800,236 bytes, with aggregate checksum `8685297199210497210`.

## Method

The [release run](../2026-12-12-squid-0.11/README.md) provides the open
circles. Each point divides the Squid median by the fastest competing median
from the same run. A value of 0.60 means Squid took 60% of the reference
time. The two runs happened at different times on a shared Ryzen 7 7800X3D
running Linux. Background work varied, particularly during the CPU tests.
Small gaps can change sign on another run. Absolute times between the two
runs include changes in load.

- [Cross-language](suite1/results.json) compares all 93 implementations on
  medium inputs. Each timed invocation checks stdout. The statistic is median
  child CPU time for eight rounds after a warmup with rotating execution order.
- [Idiomatic Wasm](idiomatic/results.json) compares the same 18 pairs in
  Deno against optimized Rust Wasm. Each median uses 31 interleaved samples.
  The runner also measures three fresh compiler launches per program.
- [Parallel](parallel/results.json) compares four kernels at 1, 4 and 8
  threads using median elapsed time over nine rounds. As in the release
  comparison, each row uses the faster median of Squid fast and peak, and
  the faster median of native Rust and C++. Loading and pool creation are
  outside the timer. This run preceded the library change. Recompiling the
  four kernels after it produced byte-identical Wasm. The fast tier alone
  won 12/12. Peak alone won 10/12.

## Reproduction

Use the [release run's reference toolchains](../2026-12-12-squid-0.11/README.md#reproduction),
including its Linux x64 package in `NEW`, and the development revision
identified above. Run from the repository root with a full Git history.

```sh
just build-compiler
export SQUIDC_BIN="$PWD/compiler-goose/build/squidc-goose"
export WTIME_AOT_BIN="$NEW/bin/wtime-aot" RUSTUP_TOOLCHAIN=1.99.0
evidence=benchmarks/evidence/measurements/2026-12-12-simd-streams
out="$PWD/build/streams-reproduction"
mkdir -p "$out/suite1" "$out/parallel"
sh "$evidence/check-inputs.sh"
sh "$evidence/check-serializer.sh"
PATH="$(dirname "$(rustup which rustc)"):$PATH" taskset -c 5 \
  python3 benchmarks/goose-suite/run_suite.py --sizes medium --reps 8 --warmups 1 \
  --out "$out/suite1/results.json"
taskset -c 5 benchmarks/idiomatic/run.sh --compiler "$SQUIDC_BIN" \
  --rounds 3 --samples 31 --out "$out/idiomatic"
python3 benchmarks/comparison/run_par_macro.py --rounds 9 --squidc "$SQUIDC_BIN" \
  --wtime-aot "$WTIME_AOT_BIN" --out "$out/parallel/results.json"
python3 "$evidence/plot.py"
```

The last command checks the archived JSON files and rebuilds the chart
from those records. New runs stay under `build/`.

## Gdev integration

The release and development compilers each built all 340 modules with
eight frontend workers and no cache. The first pair used 4,252,916 source
bytes. After the array change the final development build used 4,252,972.
All three outputs passed Wasm validation. Parallel builds can emit different
byte layouts. Pen ran one hardware frame per output and produced identical
PNGs and frame traces. The inspected 640×480 frame showed two lines of
text on a dark grid. Pen and its sibling wtime tool changed between the
first pair and final check. The native benchmarks used the same 0.11.1
package's wtime-aot throughout.

| Artifact | SHA-256 |
| --- | --- |
| Development compiler | `2866a8cad2a58535c27b097eaec892180d3058b118425e3e0ba6ecf73c8e4909` |
| 0.11.1 and final development Gdev Wasm | `16383c7bfb2560cf980cdbf134ca12716c767e65041c6a38bb986e89859bde6f` |
| First development Gdev Wasm | `75cdd55dfd3bf8096486f01fdfd71781ecca1bb63f0fc6fdfc0ee2e3b266f583` |
| First Pen | `69639453d38b037311a904ebe3992011c4b2102babeaa93e09799c8133a74364` |
| First Pen wtime-aot | `e2585e3807fa29cfa6ac0114e0b71ca4a1eab53cb2fae906e670319babc5a6d9` |
| Final Pen | `2d84811b609d16010ed777586d8ff4494875d1d0adeb7810442430e2e2f11cf2` |
| Final Pen wtime-aot | `9e4e5441bc80736948cfedfa54928bc91cdff081f371bd46d9148fd7a3b56280` |
| Frame | `19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8` |
| Trace | `21cd78655c31c0cb4c522c6e2d8b4ece44c8bbd6246cf22625ecb3c72b8356d8` |
