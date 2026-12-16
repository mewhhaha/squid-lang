# Gdev first edit after a parallel build

The first lighting edit took **24.03 ms** at `11e4311e`, down from **227.09 ms**
with the [local 0.16.0 PGO baseline](../2026-12-16-squid-0.16/profile.jsonl).
This is a 9.4× speedup for that edit. Subsequent edits were already fast.
The targets of 10 ms for edits and 300 ms for fresh builds remain open.

| Gdev workload | Samples per compiler | Median ms before → after | p95 ms before → after | Median user instructions before → after |
|---|---:|---:|---:|---:|
| Fresh, auto workers | 24 | 546.94 → 480.87 | 1084.38 → 1047.87 | 20.47B → 20.48B |
| First edit, auto | 24 | 227.09 → 24.03 | 410.74 → 35.19 | 4758M → 127M |
| Edits 2–10, auto | 216 | 18.75 → 16.55 | 44.70 → 24.23 | 145.59M → 126.82M |
| Edits 1–10, one worker | 80 | 21.43 → 16.47 | 29.24 → 23.19 | 181.53M → 132.80M |

## What changed

Workers strip source declaration locations from execution packets. A local
recheck restores them. The generated comparison treated that difference as
a change in executable Core. The compiler now ignores the diagnostic table
and continues to compare the types, layouts, callbacks and handler evidence
and validate proof sites. All 24 first edits patched four operands instead
of emitting the module again. All 120 parallel reverts restored the exact
bytes delivered when their sessions opened.

A serial loader can retain immutable syntax trees even when it defers entry
parsing. A loader that may change symbol IDs still needs private trees or a
validated mapping. The compiler compares symbol boundaries and spelling in
bulk and copies the entries together when offsets are stable.

## Measurement and correctness

[First run](sessions.jsonl) and [repeat](repeat.jsonl) used a Ryzen 7 7800X3D,
Linux x64 and Clang 23. Each run alternated compiler order over 12 auto
worker pairs and four single-worker pairs, with ten toggles of the same
lighting preset per session. The table pools both runs and uses nearest-rank
p95. Times include receipt of the complete Wasm, with process startup and
session open included for fresh builds. No disk artifact cache or native AOT
was used. The input digest covers the local Gdev, Ink and standard library
inputs. The JSON headers also identify both binaries and control hashes.

Background load varied substantially. Candidate fresh medians were 451 and
674 ms across runs, with a best sample of 373 ms. Fresh instruction counts
were essentially unchanged. There is no clear fresh-build speedup.
First-edit medians were 201 → 23 ms and 314 → 29 ms respectively.

Every single-worker result matched the appropriate fresh baseline hash.
Independent parallel emissions can differ in byte layout. A separate
[180-frame replay](../2026-12-15-loops/frames.mjs) of the patched module
matched the baseline edit and fresh edited builds at both worker settings.
The host transcript SHA-256 was
`7aa02961e418073be818088a37d19fc1090724476da6c8beaf6f930d10c9ae4e`.
The original Gdev hardware frame and trace matched the 0.16.0 baseline
byte for byte. Nine single-worker reject, recover and revert cycles matched
fresh builds and diagnostics. The full compiler gate passed.

Run from the Squid repository root with local PGO executables built using
`sh compiler-goose/build.sh --pgo` on each revision. Omit `--instructions`
on systems without Linux x86-64 perf event access.

```sh
python3 -B benchmarks/evidence/measurements/2026-12-16-gdev-first-edit/sessions.py \
  --instructions /path/to/baseline /path/to/candidate
```

## Remaining costs

A separate [eight-worker experiment](ink-training.jsonl) compared the
default PGO recipe with `--ink-root ../ink` on the same intermediate
compiler, before the symbol optimizations. Gdev remained outside training.
The Ink recipe also switches to IR profiling. Across eight alternating
pairs, median instructions fell from 20.07B to 19.25B and time from
415 to 409 ms. Ranges overlapped and compiler build cost rose substantially.
The default training recipe is unchanged.

A short-term experiment would batch file and path validation. A separate
profile put median loading at 8.9 ms out of 19.9 ms for later edits.
Saving a quarter of that phase would save about 2 ms. This needs a loader
change that still observes deleted, redirected and overlaid paths.

Longer term, [#96](https://github.com/mewhhaha/squid-lang/issues/96)
needs dependency tracking for structural edits. That could preserve analysis
for unrelated functions at the cost of extra retained state and invalidation
tests. For fresh builds, checking took 357 ms and emission 197 ms in one
loaded 615 ms profile. Even a 20% reduction in checking would save only
about 71 ms there. Reducing repeated type work and overlapping more backend
work with checking are larger compiler changes. These are estimates.
