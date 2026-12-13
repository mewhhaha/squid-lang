# Checking mapped libraries against the exact bundle

A cold Gdev build with the standard library and Ink prepared took
**22.7% less time** than the previous portable bundle path. Opening
the project fell from 802 to 139 ms. Against a fresh source build,
the image saved **17.9% of instructions** and **11.3% of CPU time**.
The measurements do not show a reliable elapsed-time win over source.

![Gdev median opening and total build times](exact.png)

## The 115-module library

[After the test suite](ink.jsonl), the new reader beat the previous
bundle in 17 of 20 paired builds. It used less CPU in all 20. The
first three comparisons below isolate different parts of that gain.

| Reference | Median time to Wasm | Paired reduction with byte comparison | 95% interval | Instruction reduction |
| --- | ---: | ---: | ---: | ---: |
| Previous compiler, portable | 3,463 → 2,803 ms | 22.7% | 11.1 to 27.6% | 15.3% |
| Same compiler, portable | 3,752 → 2,803 ms | 21.7% | 13.2 to 30.2% | 15.2% |
| Intermediate compiler, image with digest | 3,028 → 2,803 ms | 1.0% | −12.6 to 13.3% | 2.0% |
| Same compiler, source | 2,900 → 2,803 ms | 1.6% | −20.3 to 14.7% | 17.9% |

In five separate CLI probes, median decoding took 345 ms for the
portable file and 55 ms for the mapped image. The portable reader
also spent 112 ms validating the graph. The producer already does
that work before publishing an image. Current source checks took
11 and 13 ms respectively. These probes are independent of the
end-to-end samples.

The [concurrent series](ink-concurrent.jsonl) showed a 21.8% reduction
against the previous bundle, but an 11.1% **increase** in elapsed time
against source. It saved 11.5% of CPU against source. The host was
busier after the suite exited, so compare cases within each series.

For a single application, start with the source build. An explicit
library is useful when sharing a verified graph or reducing CPU usage
across applications. The 68.58 MB image includes a copy of the required
19.31 MB bundle. The intermediate image took 49.28 MB. The byte check
cut opening instructions further, with an inconclusive change to total
elapsed time relative to that intermediate reader.

Opening instructions fell from 3.84 billion with the previous portable
reader to 631 million with a digest and 238 million with a byte check.
The final check therefore saves 62.2% of opening instructions relative
to the digest and 93.8% relative to the original bundle path. The
additional 19.3 MB of storage stays within the existing slot limit.

## The 21-module library

With [Std alone](std.jsonl), opening fell from 128 to 32 ms compared
with the previous bundle. The full build used 2.5% fewer instructions
and 1.5% less CPU. The 4.2% reduction in paired elapsed time was
inconclusive (95% interval −4.3 to +10.8%). Relative to fresh source,
Std alone used 3.2% more CPU and 1.1% more instructions. The image
occupied 12.55 MB alongside the 3.57 MB bundle.

The producer took 0.96 s for Std and 2.06 s for Std + Ink in the
post-test runs. These are individual observations. No consumer
measurement includes preparation.

## What remains

Opening now accounts for about 5% of the larger mapped build using
the post-test medians. Even eliminating the entire open would leave
most of the build untouched. A small next experiment would measure
how much of the remaining 139 ms can overlap with loading application
files, at the cost of speculative reads on invalid bundles. A larger
change would let workers share immutable tables for the session
instead of cloning and rebinding the library for each application.
That requires separating application-specific IDs and paths from
verified data and managing the mapping through edits. Savings from
either change are unmeasured.

## How the check works

The compiler compares the requested portable file with its copy in the
read-only mapping. A hit requires byte equality. Lengths, checksums on
the portable copy and table metadata, and the checksum of each table
are checked before the compiler uses the records. The match avoids
recomputing a full GooseHash256 digest of the bundle at open.

This trades disk space for less work on the opening thread. The compiler
still has four cache slots limited to 128 MiB apiece. An oversized image,
a missing entry or a checksum failure takes the portable path. A damaged
portable file or stale source remains an error. Use a [trusted local cache
directory](../../../../../docs/compiler/PROJECT_PROTOCOL.md).

## Method

Each series has 20 sets of five fresh Gdev builds with eight workers.
We rotate the case order and reverse it on alternate sets. Every process
reads the same frozen application and returns Wasm. Pair −1 profiles the
frontend separately. There are no whole-build cache hits or retained
syntax. The OS file cache may be warm.

- **Previous bundle** uses the portable reader at `6455153d`.
- **Current bundle** uses the current reader with the image cache disabled.
- **Image + digest** uses the first [mapped reader](../README.md) at
  `603cc055`.
- **Image + byte check** uses the same portable file as the current
  bundle row, with the local image enabled.
- **Source** runs the current compiler with all 341 modules fresh.

The library images supply 21 modules for Std or 115 for Std + Ink.
They leave 320 or 226 fresh modules respectively. The Ink case
checks 4,652 bodies, compared with 9,977 for source. Every reused
module still counts against inference limits.

Elapsed time runs from before client creation to receipt of Wasm. CPU
time and user instructions include child processes through exit. Opening
is part of elapsed time. Preparing the libraries is separate. Percentage
changes are medians of paired reductions. Intervals use 20,000 bootstrap
resamples of the pairs. The graph shows medians of the raw times, so
percentages computed from the bars may differ.

The first two series ran alongside the Rust tests. Timing changed
between the initial image experiment and the concurrent series, so
we ran the same comparison again after the gate exited. The machine was
shared throughout. The two sets of timings show sensitivity to machine
load and scheduling. They do not isolate the effect of any single process.

Each run verifies identical serial Wasm across all four bundle modes.
[Verification records](verification.json) also cover byte-identical
one-worker Gdev, Wchair and Ink source builds compared with `6455153d`.
Live Gdev with 115 reused modules matched the source build's frame PNG
and trace in Pen. The parallel builds can differ in Wasm layout.

## Reproduce

Use the [same prerequisites](../README.md#reproduce) as the first image
study. Set `BEFORE`, `DIGEST` and `AFTER` to release compiler paths.
Pass the parent of the frozen Gdev and Ink trees as `INPUTS`.

```sh
export PYTHONPATH=.
d=benchmarks/evidence/measurements/2026-12-13-gdev-images
python3 "$d/images.py" "$BEFORE" "$AFTER" --root "$INPUTS" --digest-compiler "$DIGEST" \
  --pairs 20 > "$d/exact/ink.jsonl"
python3 "$d/images.py" "$BEFORE" "$AFTER" --root "$INPUTS" --digest-compiler "$DIGEST" \
  --pairs 20 --std-only > "$d/exact/std.jsonl"
python3 "$d/exact/plot.py"
```

The graph also reads [Ink during tests](ink-concurrent.jsonl) and
[Std during tests](std-concurrent.jsonl). To refresh those records,
run the two commands during the Rust tests and use the filenames with
the `-concurrent` suffix.
