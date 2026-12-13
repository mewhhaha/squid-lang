# Stable sorting through the last merge

Ink's generic `short_order` compiles unchanged in strict mode. On 127
keys, the inferred version used **10.78% less Wasm CPU than explicit
guards** and **7.10% less than runtime checks**. Removing the guards
also reduced the work of a fresh strict build by **2.02%** relative
to the old compiler building the guarded program.

![Wasm CPU for a stable sort of 127 keys](vertices.png)

The [fixture](../../../../../compiler-goose/tests/fixtures/merged_index_runs.sq)
uses Ink's identity helper and short sort. It generates keys with five
distinct values, sorts indices in runs of up to 16, merges the runs
in three passes and hashes the final order. The last run is short.
Equal keys must keep their original order. This measures a full short
sort in isolation. Ink also uses radix sorting for longer inputs.

## What the proof replaces

At `66241218`, the [insertion stage](../insertion/) compiled on its own.
The remaining strict diagnostics had three causes.

| Case | First missing proof | Extra work in the guarded program |
| --- | --- | --- |
| Swap buffers after each pass | `keys[ids[i]]` | Scan every ID before the next pass |
| Restore the ID bound with a scan | `ids[i]` | Check both buffer lengths against the key count |
| Run one pass or supply both checks | `ids[j]` in the right arm | Check whether the right run is empty |

The checker now tracks the length and element bound of both buffers
through the swap. Each output position advances just one cursor. If
the left input is exhausted, the right cursor can be no greater than
the current output position. The [proof rules](../../../../../docs/compiler/INDEX_PROOFS.md#merging-runs)
describe the other branch and the checks on exits.

## Execution

| Version | Median CPU | Wasm bytes | Paired saving with inference (95% interval) | Faster rounds |
| --- | ---: | ---: | ---: | ---: |
| Strict with explicit guards | 11.605 ms | 8,247 | 10.78% (8.86 to 14.51) | 30/36 |
| Runtime checks | 11.279 ms | 7,878 | 7.10% (5.41 to 9.33) | 32/36 |
| Strict with inference | 10.349 ms | 7,683 | — | — |

The [harness](../measure.py) checks that the old compiler rejects the
unguarded program in strict mode and that both release compilers emit
byte-identical Wasm for each control. Inference saves 564 bytes over
the guarded version and 195 bytes over runtime checks.

The [runner](../measure.mjs) checks the result against JavaScript's
stable sort for 0, 1, 15, 16, 17, 41 and 127 keys. Each sample measures
process CPU for 4,096 calls, including allocation and cleanup. After
six warmup rounds it rotates through all six orders for 36 rounds.
Savings are median reductions within rounds. Intervals bootstrap the
paired percentages with 20,000 resamples.

The [release run](results.jsonl) used Node 24.19.0 on a shared Ryzen
7 7800X3D. A [pilot](pilot.jsonl) with the same Wasm hashes saved 9.12%
over explicit guards and 12.38% over runtime checks. The intervals
describe variation within the release run only.

## Cold compilation

The [counter](compile.py) measures retired user instructions across
a fresh compiler process and its workers, including startup and Wasm
emission. Each of the six orders runs three times with zero cached
modules. These [measurements](compile.jsonl) describe compiler work.
Elapsed time on the shared machine can vary with scheduling.

| Strict build | Median instructions | Change from baseline |
| --- | ---: | ---: |
| Old compiler, guarded sort | 220.296 million | — |
| New compiler, same guarded sort | 223.635 million | +1.52% |
| New compiler, guards removed | 215.845 million | −2.02% |

Keeping the guards costs more because the checker also establishes the
new bounds. Removing them saves enough work to offset that cost. The
new compiler's SHA-256 is `8a14c36d51cab8ed1e506c8bf80f6066d820478ea0d52bf2312779212cca5906`.

## Integration

The frozen single-worker builds of Gdev (341 modules), Wchair (118)
and an import-only Ink entry (248) matched their baselines byte for
byte with runtime checks enabled. Uncached eight-worker builds of live
Gdev produced two Wasm variants, 8,452,682 and 8,452,730 bytes.
[Repeated builds](gdev-replays.txt) reproduced both on each compiler.
The columns give compiler, source bytes, Wasm bytes and SHA-256.
The larger variant has one more function named `map`. Both variants
passed validation. Pen produced byte-identical frame PNGs and traces
for one hardware frame.

Ink's separate `merge_sort_into` also compiled in a strict extraction.
The entire sorting module still needed a guard on the radix write
`next[at] := id`. The current proof establishes valid IDs. Bounding
the destination requires accounting for how many entries each bucket
receives. The sibling sources are unchanged.

## Reproduction

Set `BEFORE` and `AFTER` to the release compilers. Run from the
repository root with WABT, Node, NumPy and Matplotlib installed. The
cold-build counter also requires x86-64 Linux with user instruction
counting available.

```sh
d=benchmarks/evidence/measurements/2026-12-13-validated-indices
PYTHONPATH=. python3 "$d/measure.py" "$BEFORE" "$AFTER" merging > "$d/merging/results.jsonl"
python3 "$d/chart.py" merging
PYTHONPATH=. python3 "$d/merging/compile.py" "$BEFORE" "$AFTER" > "$d/merging/compile.jsonl"
```
