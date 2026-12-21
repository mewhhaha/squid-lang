# Production flow proofs

Squid `0682b75f` implements the seven rules from the [original experiment](../README.md).
The [executed fixture](../../../../../compiler-goose/tests/fixtures/flow_proofs.sq)
covers index selection, reverse traversal, remaining capacity, a named Boolean
and limit, branch joins, literal ranges and validated record spans.

## Fresh build time

| Workload | Before (ms) | After (ms) | Paired change (ms) | 95% interval (ms) |
| --- | ---: | ---: | ---: | ---: |
| 96 eligible accesses | 26.93 | 13.89 | −13.26 | [−15.23, −13.01] |
| 96 wrong-array guards | 16.95 | 16.37 | −0.15 | [−0.54, +0.13] |
| Strict proof fixture | 19.21 | 18.65 | −0.99 | [−1.21, −0.68] |
| Ink 2D lighting | 183.02 | 183.22 | −2.85 | [−7.37, +0.60] |
| Ink hardening | 324.09 | 323.83 | +2.42 | [−3.18, +7.22] |

The targeted workload compiled faster in every pair. Neither Ink workload
showed a clear change. The hardening interval still allows about 2.2% overhead.
The two Ink outputs, strict fixture and wrong-array control were byte-identical
between compilers.

Each row has 64 pairs. The first columns are separate medians. The change
and its 95% sign-test interval use adjacent differences, candidate minus
baseline. Within each block of eight pairs, four ran in each order.
A shared host and correlated timings limit the precision of small differences.
The [main run](timing.csv) mixed four workloads. The [wrong-array control](misses.csv)
ran separately. All runs used fresh compiler processes pinned to CPUs 4–11
on a Ryzen 7 3800X with warm filesystem caches. No compiled modules were shared.
Each build included Wasm emission. The harness removed the old output
before timing and checked the result hash afterward.

## Behavior

The [execution check](execution.txt) validated 14 modules and compared 56
calls, including `U32` maximum inputs. The stress case puts 32 copies of the
three index patterns in one function. It went from 96 dynamic to 96 proven
accesses and from 9,004 to 8,140 Wasm bytes. Checking the wrong array kept all
96 accesses dynamic. Neither workload measures runtime speed.

The compiler gate passed, including all 152 recorded fixtures. Only the new
fixture added Wasm. Sixteen prior fixtures changed their type counts with
direct primitive comparisons. The project replay passed 359 entries and
Ink passed 25 tests across hardening, advanced animation and animation
storage. This checks Gdev seed values, without rendering a hardware frame.

The checker uses a limited number of local facts. The separate probes for transitive
integer narrowing through a variable limit, `min` clamping and indexing a
nonempty slice still need more evidence. A scan must reject invalid spans
on every row. A wrapping sum comparison alone is insufficient.

## Reproduction

Build Squid `a8f5adf4` and `0682b75f` in release mode with Goose
`v2026.6-11`, Clang 23 and Ink `e7fbfcb3` adjacent to Squid. Keep both
executables and set `before` and `after` to their paths. Use the updated
harness with WABT on PATH and a built Squid CLI. Variant 0 is the baseline
and variant 1 is the candidate.

```sh
a=benchmarks/evidence/measurements/2026-12-21-flow
results=$(mktemp -d)
python3 "$a/flow.py" execute "$after" --baseline "$before"
taskset -c 4-11 python3 "$a/flow.py" time "$after" 8 --baseline "$before" > "$results/timing.csv"
taskset -c 4-11 python3 "$a/flow.py" misses "$after" 8 --baseline "$before" > "$results/misses.csv"
python3 "$a/flow.py" summary "$results"
```

Compiler SHA-256 values in baseline and candidate order follow.

```
c603df5c58b848a444c17b2ea32b0d636df14b03deac2bea1824b9ef0a04cad3
6ca2f367f33f63a9bcf54da2a9a1cdde2a57a9d140b0e6a72879bcd986fe7ccc
```
