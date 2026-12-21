# Adaptive worker startup on Ink lighting and cinematic builds

Keep the current threshold. Under lighter load, starting earlier saved
**2.12 ms of Wasm emission** on `examples/d2_lighting.sq` and still kept
`examples/cinematic.sq` serial. Under heavy load the same change cost
5.51 ms of lighting emission. A small program that discovers its work
late lost every emission comparison.

![Paired build and emission changes under two host loads](adaptive.png)

## Paired timings

Each cell gives the median change in milliseconds and a 95% confidence
interval. A positive value means the adaptive rule was slower. These
are paired differences, so subtracting the two separate build medians
can give a different result.

| Entry | Comparison | Full build | Wasm emission | Total CPU |
| --- | --- | ---: | ---: | ---: |
| 2D lighting | Release builds | −7.30 [−17.41, +2.60] | −1.96 [−8.78, +6.23] | −0.85 [−9.17, +7.38] |
| 2D lighting | Same binary | +17.49 [−5.09, +33.16] | +5.51 [+1.86, +13.08] | +13.59 [+2.82, +20.52] |
| 2D lighting | Same binary, lighter load | −6.02 [−8.65, −2.51] | −2.12 [−3.16, −1.44] | +1.27 [−8.53, +9.11] |
| Cinematic | Release builds | +5.24 [−3.46, +19.48] | −0.94 [−3.11, +0.81] | +2.21 [−2.33, +7.93] |
| Cinematic | Same binary | +6.31 [−7.38, +18.83] | +0.15 [−1.85, +2.36] | +1.48 [−4.37, +8.14] |
| Cinematic | Same binary, lighter load | +1.14 [−0.93, +2.81] | +0.106 [+0.003, +0.304] | −0.83 [−5.07, +5.00] |

In the [lighter-load repeat](repeat.csv) lighting finished faster in 119
of 192 pairs and in 19 of 24 eight-round blocks by median. The block
median change was −4.33 ms [−9.80, −1.71] for full builds and −2.52 ms
[−3.46, −0.56] for emission. Checking also ran 1.27 ms faster per pair,
even though checking precedes worker startup. The full 6.02 ms difference
cannot be attributed solely to the rule. Cinematic's small emission change
was uncertain across blocks at +0.06 ms [−0.08, +0.45]. Its full build
interval includes both a speedup and a slowdown.

The [first run](paired.csv) coincided with heavy CPU contention. The
release compiler's median lighting build took 713.92 ms here, compared
with 184.17 ms in the prior experiment. Within the first run, both
lighting comparisons gave uncertain full build results. The same-binary
test found slower emission in 18 of 24 balanced eight-round blocks.
The median of the block changes was +4.88 ms [+2.29, +14.20]. Both rules
kept `cinematic` serial, so variation there also illustrates timing noise.

The two runs differ in host conditions and comparison order. They do
not establish a CPU load cutoff. A future rule could require sustained
queue growth across multiple functions before lowering the threshold.

## A small program can fill the queue late

The [additional control](burst.csv) exposes 32 small recursive functions
at once after twelve unrelated exports and the entry point. The project
has enough unreachable data to meet the compiler's size floor. At eight
workers the [trace](burst.txt) shows the candidate opening a pool after
13 functions, just as on lighting. Here the queue finishes at 45 jobs
and the entire parallel phase lasts one batch.

In the same binary, adaptive startup added **31.45 ms** [29.58, 33.45]
of emission time, losing all 32 pairs. Full builds took 28.80 ms longer
[16.78, 43.79]. Separate release builds reproduced the cost at +31.59 ms
[28.75, 33.68] in emission and +25.60 ms [14.75, 44.11] overall.
This is a constructed counterexample. It does not estimate how frequently
that pattern occurs in real projects.

## Correctness

Both Ink examples matched their previously verified Wasm hashes in every
timed build. [Separate checks](workers.csv) reproduced the bytes with
automatic selection and 1, 2, 4, 8 and 16 requested workers. The medium
program cap is eight. With at least two workers, lighting started after
13 of 292 jobs instead of 39. Cinematic stayed serial for all 60 jobs.
Both modules passed `wasm-validate`. The [headless runs](execution.txt)
passed the lighting room check and matched the release's camera output
at 0, 4.5 and 6 seconds. All 28 project integration tests passed with
the candidate. This experiment leaves the production compiler unchanged.

## Rule under test

The [current compiler](../../../../compiler-goose/src/direct/emit.goose#L5083)
requires 24 pending functions and 64 discovered functions for medium
programs (75,000 to 199,999 Core nodes). Discovered includes functions
already emitted. Pending counts the work still in the queue.

The [candidate](candidate.patch) keeps the 24 pending minimum. If the
backlog reaches 24 before the parent has processed one function per worker,
it keeps the 64 discovered minimum too. Otherwise it starts workers as soon
as the backlog reaches 24. This uses the queue position at the first large
backlog as a signal that more work may follow. There is no timer, source
name check or queue scan. Smaller and larger programs retain their rules.

## Method

The [prior investigation](../2026-12-21-lighting/README.md) isolated a
cost for lighting when worker startup moved from 13 to 39 functions.
All comparisons here use fresh measurements. The two examples come from
one Ink checkout.

- **Release builds** compare the active compiler at Squid `645874c3` (same
  binary as `be5f6b2b`) with a separately built release using the candidate
  patch. Recompilation can affect code layout elsewhere in the compiler.
- **Same binary** compares both decisions in one separate release build
  using [a test-only switch](probe.patch). This isolates the scheduling
  decision. Both arms use equal-length command paths and environment keys.
  Neither patch is applied to the active compiler.
- The first run has 192 rounds per example with two adjacent pairs per round.
  [The runner](compare.py) reverses example order each round and shuffles
  all eight pair and variant orders once per eight rounds. One warmup per
  variant records the [executable hashes and pool traces](trace.txt).
  Tracing is off during timed runs.
- The [repeat](repeat.csv) uses the same schedule with the release pair
  removed, for 192 additional same-binary pairs per example. It started
  when CPU contention eased. The host was still shared. See the [repeat
  traces](repeat.txt) for startup decisions.
- Each build starts a fresh process with automatic workers, project settings,
  a warm filesystem, no shared modules and no prior output. Wall time includes
  process startup and exit. CPU time sums the parent and workers. Hashing
  and validation are outside the timer.
- Reported changes are medians of within-pair differences in milliseconds.
  Negative means faster. The 95% sign-test intervals assume independent
  pairs. This is a shared host with other build activity, so adjacent
  timings can be correlated. All observations are included. Intervals are
  per metric, with no multiple-comparison adjustment.
- Linux x86-64, Ryzen 7 3800X pinned to logical CPUs 4–11 on eight distinct
  cores, Clang 23, Goose v2026.6-11. Ink revision
  `e7fbfcb3bb31a1286f7f8be5268e4aa99d910707`. These are compilation
  timings, with no frame rate measurements.

## Reproduce

Run from the Squid repository root with the pinned Ink checkout alongside
it, the release compiler and CLI built, and WABT on PATH. Use scratch
archives for the two experiments.

```sh
a="$PWD/benchmarks/evidence/measurements/2026-12-21-adaptive"
d=$(mktemp -d)
c=compiler-goose/build/squidc-goose
export GOOSEW_BIN="$PWD/compiler-goose/build/goosew/v2026.6-11/bin/goosew"
for variant in candidate probe; do
  mkdir "$d/$variant"
  git archive 645874c3 compiler-goose std scripts VERSION | tar -xf - -C "$d/$variant"
  (cd "$d/$variant" && patch -p1 < "$a/$variant.patch" && sh compiler-goose/build.sh --release)
done
taskset -c 4-11 python3 "$a/compare.py" "$d/candidate/$c" "$d/probe/$c" \
  > "$d/paired.csv" 2> "$d/trace.txt"
taskset -c 4-11 python3 "$a/compare.py" "$d/candidate/$c" "$d/probe/$c" \
  --burst --blocks 4 > "$d/burst.csv" 2> "$d/burst.txt"
taskset -c 4-11 python3 "$a/compare.py" "$d/candidate/$c" "$d/probe/$c" \
  --policy-only > "$d/repeat.csv" 2> "$d/repeat.txt"
taskset -c 4-11 python3 "$a/check.py" "$c" "$d/candidate/$c" \
  > "$d/workers.csv" 2> "$d/execution.txt"
SQUIDC_BIN="$d/candidate/$c" python3 -m unittest discover -s tests/cli -p test_projects.py
PYTHONPATH="$a" python3 -c 'import sys
from pathlib import Path
from compare import summarize
for file in sys.argv[1:]:
    summarize(Path(file))' "$d/paired.csv" "$d/burst.csv" "$d/repeat.csv"
```
