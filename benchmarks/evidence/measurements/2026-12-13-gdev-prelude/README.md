# Sharing the prelude method index

Cold Gdev builds retired **0.50% fewer user instructions** at
`35e51ee1` than at `acbe8c81`. All 24 pairs improved. The median
saving was 124.6 million instructions (95% interval 113.4 to 134.8
million) across the compiler and workers.

![Paired cold Gdev instruction counts and elapsed time](cold.png)

## What changed

Workers used to build the same member and operator dictionaries for
many modules. Now each checker worker builds a table for the public,
locally defined methods of the decoded prelude. Each consumer needs
the exact same leading methods, targets and operator mappings to share
it. A consumer still owns its mutable bindings and checks local entries
first. The method already names its producer, so a separate list of
pending targets was redundant.

[The probe](count.json) found that 331 of 340 method consumers shared
the index. This covered 191,318 of 248,463 method entries, including
56,270 operators. Those counts include the original entries indexed
once per worker. They measure coverage, not the number of avoided writes.

## Results

The [generated project](shared.jsonl) holds the graph at 130 modules
and varies how many of the 64 leaf modules each of 64 consumers imports.
Times are median aggregate checker CPU in ms over 16 alternating pairs.

| Imports | Before | After |
| ---: | ---: | ---: |
| 1 | 83.11 | 78.14 |
| 8 | 87.01 | 83.55 |
| 32 | 89.45 | 86.92 |
| 64 | 95.70 | 88.49 |

The Gdev comparison used ordinary Clang 23 release executables on a
Ryzen 7 7800X3D running Linux. Each trial started a new process with
eight frontend workers and a warm filesystem. All 341 modules
(4,282,766 source bytes) were fresh. The elapsed measurement starts
at session open and ends at receipt of complete Wasm.

The 32 unprofiled pairs did not establish an end-to-end speedup.
The phase timings come from 32 additional profiled pairs. A separate
counter run also favored the candidate on elapsed time in 19 of 24
pairs, but the unprofiled window did not confirm that result.

| Gdev metric in ms | Before | After | Paired saving (95% interval) | Improved |
| --- | ---: | ---: | ---: | ---: |
| Checker CPU | 2,482.9 | 2,456.7 | 29.7 (17.7 to 47.0) | 24/32 |
| Check elapsed | 1,692.4 | 1,539.9 | −3.6 (−124.6 to 160.8) | 15/32 |
| End to end | 2,985.1 | 3,066.7 | 29.9 (−242.1 to 226.4) | 17/32 |

The [hardware counter](instructions.jsonl) and [time measurements](release.jsonl)
ran separately. Other workloads were active and the timing run overlapped
a compiler build. The table shows separate medians and the median of
the paired savings. Intervals use 20,000 bootstrap resamples of the pairs
with seed 20261213. Checker CPU sums time across workers.

## Checks

One-worker outputs matched byte for byte for frozen Gdev and Wchair.
A project importing all Ink modules also matched. Its entry returns zero,
so this checks compilation only. Both eight-worker compilers produced
the same two known Gdev Wasm variants. In a separate live Gdev run
(4,277,970 bytes), both variants validated and produced identical
frame PNG and trace bytes on a GeForce RTX 4080 SUPER using Vulkan.
The frame SHA-256 starts with `19a03f0a92e7`. The two Wasm variants
remain an open determinism issue.

The full test gate passed. A new execution test edits a custom prelude,
shifts a method slot, then restores it. Both serial and parallel builds
give 11, 14 and 11. The separate inference-budget and arity checks
also matched.

## Reproduce

Run from the repository root with the release executables in `BASE`
and `CANDIDATE`. Set `INPUTS` to a directory containing fixed Gdev
and Ink sources under their usual lowercase names. The sibling
checkouts had local edits. Compare input digests before comparing runs.

```sh
export PYTHONPATH=$PWD
d=benchmarks/evidence/measurements/2026-12-13-gdev-prelude
m="$d/../2026-12-13-gdev-methods"
python3 "$m/shared.py" "$BASE" "$CANDIDATE" --pairs 16 > "$d/shared.jsonl"
python3 "$m/instructions.py" "$BASE" "$CANDIDATE" --root "$INPUTS" --pairs 24 > "$d/instructions.jsonl"
python3 "$d/../2026-12-13-gdev-syntax/cold.py" "$BASE" "$CANDIDATE" --root "$INPUTS" --pairs 32 > "$d/release.jsonl"
python3 "$d/chart.py"
```

For the independent counts, apply [probe.patch](probe.patch) to
`35e51ee1`, rebuild, and run
`python3 "$d/prelude.py" "$PROBE" --root "$INPUTS" > "$d/count.json"`.
The probe is absent from both benchmark binaries.
