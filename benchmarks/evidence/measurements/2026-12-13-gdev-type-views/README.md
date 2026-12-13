# Compiling Gdev with Squid 0.12.1

The 0.12.1 candidate returned Wasm sooner than 0.11.1 in **15 of 20**
paired builds from source. The median paired saving was **5.9%**.
The prepared library reduced CPU time further. We could not establish
an elapsed-time benefit for that mode on this shared machine.

![Gdev elapsed time, compiler instructions and CPU time](overview.svg)

## Cold builds

| Compiler | Modules checked | Elapsed ms | CPU ms | Billion user instructions |
|---|---:|---:|---:|---:|
| 0.11.1 | 341 | 5,325 | 4,615 | 27.08 |
| 78d9f183 | 341 | 4,939 | 4,216 | 24.41 |
| 0.12.1 | 341 | 4,853 | 4,238 | 24.41 |
| 78d9f183 with library | 226 | 4,942 | 3,750 | 20.01 |
| 0.12.1 with library | 226 | 5,050 | 3,499 | 18.78 |

Each row shows medians across 20 processes. The following savings use
pairs within each round, so they can differ from ratios of those medians.
Brackets give 95% bootstrap intervals. Negative values mean a cost increase.

| Change | Elapsed saving | CPU saving | Instruction saving |
|---|---:|---:|---:|
| 0.11.1 to 0.12.1, source | 5.9% [0.9, 9.9] | 7.7% [6.9, 8.2] | 9.9% [9.8, 9.9] |
| 78d9f183 to 0.12.1, source | −1.0% [−5.3, 6.9] | −0.2% [−1.0, 0.9] | 0.01% [−0.04, 0.05] |
| 78d9f183 to 0.12.1, library | 2.0% [−5.2, 7.0] | 7.5% [5.1, 7.9] | 6.1% [6.1, 6.2] |
| 0.12.1, source to library | 2.9% [−7.5, 7.8] | 17.0% [15.9, 17.5] | 23.1% [23.0, 23.1] |

The import change targets library builds. The local source controls
performed essentially the same number of instructions and made the
same 21,226 import requests.

The median paired CPU saving from 0.11.1 to 0.12.1 was **355 ms**.
In the [earlier 0.12.0 candidate run](https://github.com/mewhhaha/squid-lang/blob/191faacc/benchmarks/evidence/measurements/2026-12-13-gdev-type-views/README.md)
the elapsed saving was 15.5% and the instruction saving was again 9.9%.
The Windows linker fix changed the compiler identity, so we repeated
the experiment. The second run started December 13 and finished December
14 in Warsaw. Host load varied substantially between runs.

Preparing std and Ink took 5.05 s for 78d9f183 and 5.56 s for 0.12.1
in single runs. The candidate wrote a 19.33 MB portable bundle and
a 68.61 MB local image. Reuse makes sense when several builds can
share that work and reducing CPU demand matters.

## Why imports mattered

Workers used to copy type definitions eagerly whenever the project
included a verified library. This affected even imports between
fresh modules. The coordinator already knew which module defined each
type, including definitions reached through a re-export. Workers now
consult that module's interface on demand and share a prelude method
index across jobs in the same worker.

![Checker requests and type nodes with a verified standard library and Ink](imports.svg)

Both local builds checked 226 modules and reused 115. The profiles show
where the work disappeared.

| Median per build | 78d9f183 | 0.12.1 | Reduction |
|---|---:|---:|---:|
| Import requests | 188,018 | 15,769 | 91.6% |
| Visits to imported types | 1,623,564 | 1,316,783 | 18.9% |
| New type nodes during import | 607,331 | 504,664 | 16.9% |
| Worker reply bytes | 76,328,388 | 49,611,647 | 35.0% |

The checker still creates local IDs for the types it needs. In a separate
experiment, giving imports of the same nominal type a common ID let
unification skip a comparison. The forwarded-constructor regression
accepted an inference budget of 3,557 steps when it needed 3,558. We
discarded that experiment. The [cutoff test](../../../../tools/squid-cli/tests/serve_numeric_and_simd/module_abstraction_import_execution.rs)
checks both sides of the limit with one and eight workers, with and
without a library.

## Method

The [raw run](results.jsonl) records the source digest, compiler hashes,
library preparation, profiles and every process measurement. All builds
used the same Gdev, Ink and current standard library sources on a shared
Ryzen 7 7800X3D running Linux x86-64. The three compilers were the
[0.11.1 Linux x64 package](https://github.com/mewhhaha/squid-lang/releases/tag/v0.11.1)
and local release builds of [78d9f183](https://github.com/mewhhaha/squid-lang/commit/78d9f183)
and the 0.12.1 candidate. The comparison with 0.11.1 includes toolchain
and packaging differences. The local pair isolates the import change.
The [December 12 run](../2026-12-12-squid-0.11/README.md) used 340 modules
and a different machine load.

Each of 20 rounds ran all five configurations, rotating the order and
reversing it on alternate rounds. Each build started a new compiler
with eight workers, read current files and returned complete Wasm.
No saved application Wasm or parsed syntax was reused. The OS file
cache was warm. Library runs include opening and validating an existing
bundle. Each local compiler prepared its own std and Ink bundle once
before measurement.

Elapsed time runs from client startup through the Wasm response. CPU time
sums user and system time for the process tree through shutdown. Linux
hardware counters count user instructions in the compiler and its workers.
Paired savings are the median percentage reduction within rounds. Positive
values mean less work or time. The 95% intervals resample complete pairs
20,000 times. Three additional profiled processes per configuration
measure checker work and verify the number of worker jobs and zero retries.
The runner validates a parallel Wasm sample for each configuration with
WABT and compares single-worker library output byte for byte.

## Remaining work

Imports still account for 504,664 of the 1,382,521 type nodes created
in a library build. A small follow-up could measure which imported
signatures are never used and delay copying them. The lookup adds
overhead when a signature is used immediately. A larger redesign could
store immutable type structure in producer graphs while keeping local
identities and solver state separate. It could avoid more copies, but
would require auditing every equality shortcut and inference charge.
The node count bounds the opportunity. Neither option has a measured
time estimate.

## Integration

The [verification record](verification.json) compares both local builds.
Single-worker Wasm matched for Gdev (341 modules), Wchair (118) and
an entry importing all Ink modules (248 including dependencies).
The [inference checks](../2026-12-12-gdev-literals/boundaries.py) kept
the same outcomes at 3,557/3,558, 3,595/3,596 and 3,747/3,748 steps.

On the live Gdev checkout, we ran the previous source build, the new
source build and the new library build in Pen with hardware rendering.
The PNG and frame trace matched across all three. The first frame was
inspected. Parallel Wasm layout can vary with worker scheduling. This
check covers one frame.

## Reproduce

Run from the repository root with Python, NumPy, Matplotlib, WABT and
access to Linux user instruction counters. Set `OLD`, `BASE` and `NEW`
to the three compiler executables above and `INPUTS` to the parent of the
matching Gdev and Ink trees. The module counts guard against workload drift.

```sh
export PYTHONPATH=.
d=benchmarks/evidence/measurements/2026-12-13-gdev-type-views
python3 "$d/measure_imports.py" "$OLD" "$BASE" "$NEW" --root "$INPUTS" --pairs 20 > "$d/results.jsonl"
python3 "$d/plot.py"
```
