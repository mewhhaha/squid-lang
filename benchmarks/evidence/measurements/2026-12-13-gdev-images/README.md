# Mapped libraries for cold Gdev builds

This report covers the first image reader at `603cc055`. See the
[byte comparison results](exact/README.md) for the current compiler.

With the standard library and Ink prepared, opening a project retired
**83.6% fewer instructions**. Time to Wasm fell **23.1%** against the
previous portable bundle. A fresh source build remained competitive.
In a separate 32-pair comparison, the image used **10.8% less CPU**
than source and took **4.0% longer** to return Wasm.

![Paired Gdev instruction counts and elapsed timings](images.png)

## What changed

The producer already validates the frozen dependency graph. It can now
publish a second, machine-local representation in a trusted cache. The
reader checks the complete portable bundle digest, maps the image read-only,
checks table contents as it copies them into compiler-owned storage, and
releases the mapping. It still checks current source files, import resolution,
settings and inference limits. There is no saved application Wasm.

The [previous measurements](../2026-12-13-gdev-libraries/README.md)
identified scalar decoding as the largest open cost. The first prototype
left 8.09 MB of metadata. Principal interface bindings and type nodes
accounted for 5.03 MB of that. Projecting selected records onto the fields
kept by the portable format brought metadata down to 1.13 MB in the
development probe. Loading still requires an owned copy of each table.

## Results

Each percentage is the median of paired reductions. Positive numbers
mean less work or elapsed time with the image. Durations are separate
medians, so their ratio can differ from the paired percentage.

| Reference | Library | Open time | Time to Wasm | Paired time reduction, 95% interval | Instruction reduction |
| --- | --- | ---: | ---: | ---: | ---: |
| Previous compiler, bundle | Std | 66 → 21 ms | 897 → 824 ms | 3.5% [−0.2, 13.7] | 2.2% |
| Previous compiler, bundle | Std + Ink | 658 → 172 ms | 2,624 → 2,079 ms | 23.1% [15.2, 31.8] | 13.5% |
| Same compiler, bundle | Std | 66 → 21 ms | 917 → 824 ms | 6.0% [0.7, 12.0] | 2.2% |
| Same compiler, bundle | Std + Ink | 725 → 172 ms | 2,801 → 2,079 ms | 24.8% [22.6, 27.2] | 13.5% |
| Same compiler, source | Std | 2 → 21 ms | 875 → 824 ms | 4.9% [−10.6, 13.7] | −1.4% |
| Same compiler, source | Std + Ink | 10 → 172 ms | 2,249 → 2,079 ms | 10.9% [−0.5, 15.0] | 16.3% |
| Same compiler, source, follow-up | Std + Ink | 2 → 78 ms | 704 → 756 ms | −4.0% [−7.8, −1.3] | 16.2% |

The [first Ink series](ink.jsonl) left the source comparison uncertain.
The [32-pair follow-up](followup.jsonl) used only source and image builds.
The machine was less busy during this series. The mapped build checked
4,652 bodies instead of 9,977. It used fewer instructions and less CPU
in all 32 pairs. After open it saved a median 39 ms per pair. Including
open, it lost a median 26 ms. The two series support a CPU saving, with
no consistent elapsed-time win over source.

The [standard library alone](std.jsonl) raised CPU time by 3.1% against
source. In the [source-only control](source.jsonl), changes between
compilers were inconclusive for both instructions and time. The compiler
still requires an explicit library to use an image.

Preparation is separate. The larger library took 2.46 s to prepare in the
first series and 0.96 s in the follow-up. Its 49.27 MB image accompanies
the required 19.31 MB portable bundle. The smaller library took 0.26 s
and occupied 8.98 MB plus 3.57 MB. These are individual preparation runs.
Use a [trusted local cache](../../../../docs/compiler/PROJECT_PROTOCOL.md)
for reuse across builds.

## Method and verification

- The reference is `6455153d`. Each release compiler prepared its own
  compatible bundle. The current portable and mapped cases read the same
  file. Each set rotated and reversed the order of four cases. The
  follow-up and source control alternated two cases.
- Every process opened the same frozen 341-module project with eight
  workers. The smaller library supplied 21 modules and the larger supplied
  115. The remaining 320 or 226 modules were fresh. The benchmark asserts
  the module counts, no saved Wasm hit and no syntax reuse.
- Wall time starts before client creation and ends on receipt of Wasm.
  CPU time and Linux user instructions cover the process tree through exit.
  The OS file cache can be warm. The machine was shared with other work,
  including the test suite. Compare within each series. Intervals use
  20,000 bootstrap resamples of pairs.
- Pair −1 profiles the frontend separately. One initial standard-library
  warm-up reported a worker retry. That run stopped before timed samples
  and the entire series restarted. All recorded warm-ups passed the
  no-retry check. Five separate CLI probes per mode confirmed image use
  and measured decoding, validation and source checks.
- Single-worker bundle builds produced identical bytes across the previous
  compiler, portable decoder and mapped reader. [Verification records](verification.json)
  cover matching one-worker source builds of Gdev, Wchair and Ink, and
  identical live Gdev frames and traces under Pen. The live mapped build
  reused 115 modules and checked 226. Worker scheduling can change Wasm
  layout, so the parallel comparison uses the rendered result.

## Reproduce

Run from the repository root on x86-64 Linux with user instruction counting,
NumPy, Matplotlib and WABT available. Set `INPUTS` to the parent of the
frozen Gdev and Ink trees or omit `--root` for current siblings.

```sh
export PYTHONPATH=.
d=benchmarks/evidence/measurements/2026-12-13-gdev-images
python3 "$d/images.py" "$BEFORE" "$AFTER" --root "$INPUTS" > "$d/ink.jsonl"
python3 "$d/images.py" "$BEFORE" "$AFTER" --root "$INPUTS" --std-only > "$d/std.jsonl"
python3 "$d/../2026-12-13-gdev-methods/instructions.py" "$BEFORE" "$AFTER" \
  --root "$INPUTS" --pairs 12 > "$d/source.jsonl"
python3 "$d/images.py" "$BEFORE" "$AFTER" --root "$INPUTS" \
  --source-comparison --pairs 32 > "$d/followup.jsonl"
python3 "$d/chart.py"
```
