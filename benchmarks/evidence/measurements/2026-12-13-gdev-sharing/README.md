# Sharing verified library tables in Gdev

The compiler saved **34 MiB of peak resident memory** on both builds
of a Gdev session. The first build went from 286 to 252 MiB (12%).
The second went from 350 to 316 MiB (10%). These are medians of four
sessions per release compiler. Each session opened a verified standard
library and Ink bundle, then checked all 226 application modules twice.
Peak RSS measures the coordinator's high-water mark through each build.
It excludes the separate worker processes.

![Peak compiler memory for two builds per session](sharing.png)

## What changed

Previously, the coordinator cloned Core for every reused library module
while the workers checked the application. The new coordinator retains
one reference to the verified tables per revision. It copies a nominal
or operation table on the first changed display path and keeps those
edits private to the revision. Workers inherit the module paths and
verified export indexes when they fork.

[Five instrumented runs of the baseline](probe.csv) placed the main costs
at 14.1 ms of CPU to clone Core, 1.3 ms to adjust paths and install
the headers, 2.0 ms to index exports, and 4.5 ms to resolve module paths.
The sum of these medians was about 0.6% of 3,522 ms total CPU. The timing
probe used thread CPU clocks around the clone and the rest of
`installCompiled` for 115 modules, catalog setup in eight workers, and
`populateOrigins` in nine processes. The release comparisons below omit
that instrumentation.

## Cold builds

[Sixteen rotating comparisons](sharing.jsonl) used fresh compiler
processes, eight workers and no saved Wasm. Each compiler created its
own bundle and local image before timing. The reference is `294d7c04`,
which already used a mapped image. The source rows compile all 341
modules. Both library rows reuse 115 modules. The profiled pass checked
worker counts, retries and Wasm validity separately.

| Comparison | Fewer instructions | Less CPU time | Less elapsed time |
| --- | ---: | ---: | ---: |
| Shared vs previous library | 0.37% | 0.65% | −8.05% |
| Shared vs current source | 18.02% | 12.41% | 3.41% |
| Current source vs previous source | 0.18% | −1.12% | −7.36% |

The shared library build retired fewer instructions in all 16 comparisons
with the previous library. It finished sooner in only five. The 95%
interval for elapsed time ranged from 16.25% slower to 3.91% faster.
The host ran other workloads and the Rust test suite during measurement.

To check the apparent source CPU regression, we ran [20 adjacent source
pairs](source.jsonl) alternating compiler order. Each compiler used less
CPU in ten pairs. The median paired CPU reduction was 0.18% (95% interval
−1.90 to 1.41%). The change in minor page faults was also inconclusive.
Instruction count fell 0.11%.

[Twenty adjacent library pairs](library.jsonl) confirmed the reduction
in work. All 20 retired fewer instructions (median 0.38%) and incurred
fewer minor page faults (3.77%). CPU time fell in 16 pairs, with a
median reduction of 1.61% (95% interval 0.64 to 3.74%). Wall time was
4.05% slower in the paired median, with an interval spanning 12.46%
slower to 5.57% faster. These measurements establish a memory saving
and a small reduction in CPU work. They leave elapsed time unresolved.

All percentages use medians of per-pair reductions. Intervals use 20,000
bootstrap resamples. Scheduling changes the order of parallel Wasm output.
[Serial comparisons](verification.json) matched byte for byte for Gdev,
Wchair and Ink, and the two library builds produced identical serial Gdev
Wasm. The live eight-worker Gdev builds with and without the library
matched the baseline frame PNG and trace on Pen.

## Where the remaining work is

In [one profiled live build](live.json), checking took 2.36 s and the
backend took 1.94 s. Workers returned 76.4 MB and added 607,323 type nodes
during imports out of 1,485,430 total. These counts describe the scale of
the work. They do not measure the time spent copying each node.

A small next experiment would count repeated imports of identical closed
types within a module and reuse those immutable results. A broader change
would allow inference to read closed types directly from the producer's
verified graph. That could avoid more materialization, but requires a
clear separation between shared type identities and local solver variables.
Neither change has a measured speed estimate yet.

## Reproduce

Use the [image benchmark prerequisites](../2026-12-13-gdev-images/README.md#reproduce).
Run from the repository root with the release compiler paths in `BEFORE`
and `AFTER` and the parent of the Gdev and Ink trees in `INPUTS`.

```sh
export PYTHONPATH=.
d=benchmarks/evidence/measurements/2026-12-13-gdev-sharing
python3 "$d/sharing.py" "$BEFORE" "$AFTER" --root "$INPUTS" --pairs 16 --memory 4 > "$d/sharing.jsonl"
python3 "$d/pairs.py" "$INPUTS" "$BEFORE" "$AFTER" 20 > "$d/source.jsonl"
python3 "$d/pairs.py" "$INPUTS" "$BEFORE" "$AFTER" 20 --library > "$d/library.jsonl"
python3 "$d/plot.py"
```

For a live profile, run `python3 "$d/live.py" "$AFTER" "$LIBRARY"` with a
matching std and Ink bundle for the sibling checkouts. Its cache directory
should be the directory containing the bundle.
