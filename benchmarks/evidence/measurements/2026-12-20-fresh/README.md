# Fresh Squid compilation

With Wasm reuse disabled, the median speedup across seven programs was
**1.77×** compared with `5cce9e5f`, for both elapsed time and CPU time.
Every measured build produced identical Wasm across versions.

![Elapsed build times and speedups for seven programs](speed.svg)

The first four measurements compare the previous compiler with this
change using the same CLI and `--no-cache`. The last column compares
fresh builds with the original [rebuild study](../2026-12-20-rebuilds/README.md)
baseline, `151a42cb`, in a separate run with an empty cache per pair.
That comparison includes the cost of writing the new CLI cache. Its
median fresh speedup was **2.12×**. The second build of the same
source in each pair measured **17.87×** at the median.

| Program | Before ms | After ms | Wall speedup | CPU speedup | Fresh vs. original |
| --- | ---: | ---: | ---: | ---: | ---: |
| `ecs` | 74.99 | 35.38 | 2.12× | 2.25× | 3.39× |
| `runtime_coordination` | 30.36 | 24.87 | 1.22× | 1.26× | 3.10× |
| `streams` | 20.04 | 22.83 | 0.88× | 1.02× | 0.81× |
| `chain 1000` | 88.05 | 42.74 | 2.06× | 2.04× | 2.12× |
| `bytes` | 199.51 | 112.99 | 1.77× | 1.77× | 2.01× |
| `fibonacci` | 16.82 | 16.42 | 1.02× | 1.03× | 0.75× |
| `array_filter` | 217.09 | 47.40 | 4.58× | 4.82× | 5.60× |

The two smallest examples ran slower in parts of the comparison. Neither
slowdown repeated over 80 additional pairs per example. With the
[Wasm cache disabled](tiny.json), Streams went from 16.69 to 16.38 ms and
Fibonacci from 14.43 to 13.63 ms. Against the [original baseline](tiny-original.json)
with an empty cache, the times were 18.08 to 17.94 ms and 14.20 to 13.41 ms.
These follow-ups are separate from the seven-program medians.

## What changed

The toolchain build now checks and lowers the standard library once and
embeds the results in the compiler. This increased the Linux x64 executable
from 16.3 to 41.2 MiB. The compiler still reads and parses imported
sources. A serial build can skip checking and lowering
the library when all its dependencies match. For example, `array_filter`
checks one function body instead of 983. If a library file changes,
the compiler uses the ordinary checking path.

When inferring a function's type, the checker now tests whether a type
can contain any unresolved effects before allocating a list to collect
them. This also applies to code with no standard imports.

Building the release compiler itself took 779 seconds on the busy host,
including 739 seconds in Clang compiling the generated C file. A second
build reused that object, produced the same executable byte for byte and
took 11 seconds. These are single runs outside the Squid build timings.

## Larger projects

These [direct compiler measurements](large.json) use automatic worker
selection on CPUs 4–11. All three projects reach the 16-file threshold for
parallel loading and bypass the embedded standard modules. Each row
reports ten alternating pairs after one warmup, with identical Wasm.
The Ink examples use commit `e7fbfcb`. Both examples also produced
identical Wasm with one and eight workers.

| Source | Files | Before ms | After ms | Speedup |
| --- | ---: | ---: | ---: | ---: |
| `tests/std/iter.sq` | 17 | 220.61 | 210.34 | 1.05× |
| `../ink/examples/game.sq` | 30 | 132.75 | 128.86 | 1.03× |
| `../ink/examples/showcase_editor.sq` | 42 | 139.68 | 137.28 | 1.02× |

## Reproduction

The Linux x64 host used a Ryzen 7 3800X, Clang 23 and goosew v2026.6-11.
Other workloads were active. Elapsed times include scheduling delays,
process startup, source reads and output writes. CPU times sum user and
system time in the CLI and its compiler child. Treat small differences,
especially those that disagree with CPU time, as inconclusive.

Save the binaries from each baseline before building this revision.
Run from the repository root with the same standard library for all builds.
The [runner](../../../tools/repeat_build.py) uses a new output file per
invocation, discards one warmup pair, alternates which compiler runs first
and leaves the OS file cache warm. It divides median times for each program,
then takes the median of those ratios. The [uncached](fresh.json) and
[original baseline](cumulative.json) records include all samples in
nanoseconds and SHA-256 fingerprints of the binaries, sources and Wasm.

```sh
taskset -c 6 python3 benchmarks/tools/repeat_build.py \
  /path/to/5cce9e5f/squid /path/to/5cce9e5f/squidc-goose build/fresh.json --pairs 12 --no-cache
taskset -c 6 python3 benchmarks/tools/repeat_build.py \
  /path/to/151a42cb/squid /path/to/151a42cb/squidc-goose build/cumulative.json --pairs 12
```
