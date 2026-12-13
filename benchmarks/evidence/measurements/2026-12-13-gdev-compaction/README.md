# Cold Gdev after sharing method indexes and compacting Wasm

**Total compiler CPU fell by 1.30%** relative to the merge of PR #60.
There was no reliable change in the wait for Wasm. Of 32 pairs,
24 used less CPU and 16 finished sooner.

![Paired CPU and wall time changes](combined.png)

The backend removes redundant local stores and reads. It now moves
the surviving runs of Wasm bytes together instead of copying individual
bytes. The compiler also gained a [strict row proof](../2026-12-13-complete-rows/).
The Gdev runner uses runtime index checks, so it skips that proof.

## Measurements

The combined comparison starts at `acbe8c81`. The backend comparison
starts at `35e51ee1`, which already includes the [shared prelude
index](../2026-12-13-gdev-prelude/). Both comparisons end at the same
release executable with SHA-256 prefix `71a648453d6e`.

| Comparison | Metric | Before | After | Paired saving (95% interval) | Improved |
| --- | --- | ---: | ---: | ---: | ---: |
| [Combined](combined.jsonl) | Process tree CPU, ms | 3,778.1 | 3,743.0 | 48.9 (17.6 to 69.2) | 24/32 |
| Combined | Elapsed, ms | 1,192.3 | 1,151.1 | 2.3 (−61.3 to 109.6) | 16/32 |
| [Backend](backend.jsonl) | Process tree CPU, ms | 3,752.6 | 3,713.8 | 41.7 (−9.3 to 72.1) | 21/32 |
| Backend | Elapsed, ms | 1,145.8 | 1,061.7 | 67.3 (−29.1 to 141.0) | 19/32 |
| [Backend with counter](instructions.jsonl) | Million user instructions | 24,780.1 | 24,703.6 | 73.9 (65.9 to 85.2) | 24/24 |
| Backend with counter | Elapsed, ms | 1,261.6 | 1,467.7 | −128.0 (−335.0 to 2.7) | 8/24 |

The counter run indicated a possible slowdown, which the repeat without
counters did not reproduce. Machine load varied during the full compiler
tests. Each row gives the two medians and the median of paired differences.
Positive savings favor the candidate. Percentages use the median of paired
percent changes. Intervals use 20,000 bootstrap resamples with seed 20261213.

The [cold harness](../2026-12-13-gdev-syntax/cold.py) alternates two
ordinary Clang 23 release compilers on Linux with a Ryzen 7 7800X3D.
It opens a fresh project with eight frontend workers and receives
complete Wasm. Filesystem caches are warm. Each build compiles 341
modules (4,282,766 source bytes) with no syntax or artifact hits.
CPU sums user and system time for the child processes. Each comparison
reproduced both existing eight-worker outputs. The serial frozen Gdev,
Wchair and Ink import builds matched byte for byte. A live hardware run
also matched the previous compiler's Wasm, frame PNG and trace.

## Reproduce

Set `MERGE`, `PRELUDE` and `FINAL` to the release binaries and
`INPUTS` to the frozen sibling root. Check the recorded input digest
because the local sibling checkouts contain edits.

```sh
export PYTHONPATH=$PWD
d=benchmarks/evidence/measurements/2026-12-13-gdev-compaction
c="$d/../2026-12-13-gdev-syntax/cold.py"
python3 "$d/../2026-12-13-gdev-methods/instructions.py" "$PRELUDE" "$FINAL" --root "$INPUTS" --pairs 24 > "$d/instructions.jsonl"
python3 "$c" "$PRELUDE" "$FINAL" --root "$INPUTS" --cpu --pairs 32 > "$d/backend.jsonl"
python3 "$c" "$MERGE" "$FINAL" --root "$INPUTS" --cpu --pairs 32 > "$d/combined.jsonl"
python3 "$d/chart.py"
```
