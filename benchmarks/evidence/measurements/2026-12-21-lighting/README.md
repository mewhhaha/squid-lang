# Ink 2D lighting build regression

Fresh compilation of `examples/d2_lighting.sq` slowed by **2.56 ms**
per pair, about 1.4% of the previous median. The larger repeat confirmed
the slowdown. Delaying worker startup reproduced the emission penalty in
one compiler binary. Starting workers earlier for every input would lose
the benefit on smaller programs such as `cinematic`.

![Paired build and Wasm emission changes in milliseconds](lighting.png)

## Paired differences in milliseconds

Positive values mean slower. Each cell gives the median paired change
and its 95% confidence interval. Build time includes emission.

| Comparison | Pairs | Full build | Wasm emission |
| --- | ---: | ---: | ---: |
| Current versus previous, first | 96 | +1.16 [−2.96, +4.58] | +1.52 [−0.43, +2.50] |
| Current versus previous, repeat | 192 | +2.90 [+1.17, +4.75] | +1.20 [+0.67, +2.11] |
| **Current versus previous, combined** | **288** | **+2.56 [+1.04, +3.76]** | **+1.26 [+0.67, +1.78]** |
| Later versus earlier startup, first | 96 | +2.43 [−1.48, +4.27] | +1.69 [−0.10, +3.30] |
| Later versus earlier startup, repeat | 192 | +4.00 [+2.58, +5.41] | +1.60 [+0.27, +2.38] |
| **Later versus earlier startup, combined** | **288** | **+3.73 [+2.15, +4.80]** | **+1.64 [+0.53, +2.24]** |

The separate build medians were 181.85 and 184.17 ms. The current release
was slower in 168 of 288 pairs and in 27 of 36 balanced eight-round
blocks by median. It was slower both when run first (+1.93 ms) and when
run second (+3.41 ms). Total CPU time changed by −1.23 ms [−5.94, +4.23].
The release difference outside emission was +0.87 ms [−0.46, +2.21]
when subtracting emission from each build before pairing. The evidence
points to a cost in emission but cannot assign the entire wall time
difference to startup.

All 1,152 timed lighting builds produced the same 486,180-byte Wasm
as one-worker builds with all three binaries. SHA-256 was
`e6f85023946ceac4f5d1afe8d4322659105015b837f2f7b73cbadffb225f2e06`.
`wasm-validate` passed and `test_d2_lighting_room` returned
`#[1.0, 0.0]` for its movement, HUD and frame packet checks. These are
compile-time measurements. No GPU frame timings were collected.

## What changed

The [earlier survey](../2026-12-21-emit/fresh.csv) showed 197.20 ms and
199.54 ms for separate build medians. Within the same 18 rounds the current
release won nine times and lost nine. The median paired change was −1.82 ms
for the whole build and +1.79 ms for Wasm emission. Those rounds used a
third historical compiler too. They are excluded from the new samples.

The release comparison includes changes to specialization and worker
startup. The [probe](startup.patch) switches just the startup decision in
one binary built from the current compiler. Each build sees the same code
layout. The earlier rule can start at 24 pending functions if their combined
source spans reach 12,000 bytes. It always starts by 48 pending functions.
For this size of program the current rule requires 64 discovered functions
and 24 still pending.

The [warmup traces](trace.txt) and [repeat traces](repeat.txt) show the same
split for both comparisons. Of 292 jobs, the parent emitted 13 before
starting workers under the earlier rule and 39 under the current one. The
first batch grew from 24 to 34 jobs. Lighting has 120,407 Core nodes,
the compiler's count of operations and other elements in its internal
program representation.

In [32 additional pairs](split.csv) the time before allocating the worker
pool increased in every pair. Its median paired increase was 12.31 ms
[9.39, 17.36]. The remainder of emission got faster in every pair, with a
median change of −8.66 ms [−11.04, −6.76]. Medians of the parts do not add.
Total emission in this diagnostic changed by +4.95 ms [−1.08, +9.11].
A [repeat of the diagnostic](split-repeat.csv) confirmed the same direction
in every pair for both parts. Its paired medians were +9.18 ms before the
allocation, −8.01 ms afterward and +1.71 ms [+0.13, +2.89] overall.
The split includes preparation before the allocation and all remaining
work after it, including worker startup. It cannot isolate the cost of
forking. The primary comparisons ran without this instrumentation.

As a control, Ink's `cinematic` has only 60 jobs. The earlier rule started
workers after one function. The current rule skipped them entirely.
In 24 pairs changing only this rule reduced emission time by 5.84 ms
[4.32, 7.64] and total CPU time by 42.55 ms [30.13, 57.14].
The complete release comparison saved 7.42 ms [2.02, 11.44] in wall time.

## Method and limits

- Ink `e7fbfcb3bb31a1286f7f8be5268e4aa99d910707`, entry
  `examples/d2_lighting.sq`, SHA-256
  `a1d3b8948e25e63d926b3c71db0997fa0b77e4ff389681a51b1dd0856b3e2b4a`.
- Linux x86-64, Ryzen 7 3800X, CPUs 4–11 on eight distinct cores,
  Goose v2026.6-11 and Clang 23. The host also ran other builds.
  The previous release was rebuilt from `56239b3f`. Its source identity
  matches the tracked one, though its executable hash differs from the
  earlier survey. The `be5f6b2b` release binary matches the earlier survey.
  The trace files record all executable hashes.
- Each process builds from source with automatic workers, project settings
  and no shared modules. Remove the output before starting the timer.
  Include process startup and exit, then hash the output outside the timer.
  Filesystem caches are warm. CPU time sums the compiler and workers.
- After one untimed warmup per variant, [the runner](paired.py) shuffles
  all eight ways to order two adjacent pairs and the variants within each
  pair once per eight rounds. The [first run](paired.csv) covered 96
  lighting rounds and 24 control rounds. The initial lighting interval
  included both signs, so a [second run](repeat.csv) used 192 lighting
  rounds with a new seed. All samples are included, even during host load
  spikes. No pairing crosses a run boundary.
- [The summary](summary.py) takes the median of within-round differences.
  Brackets give two-sided 95% sign-test intervals for that median. These
  assume independent rounds. Shared host load can correlate observations.
  Combined intervals are descriptive given the follow-up decision and
  multiple metrics. An interval spanning zero leaves the direction uncertain.

## Reproduce

From the repository root with the pinned Ink checkout alongside it and the
current release compiler built, use temporary source archives for the other
two binaries. The patch is only for the temporary probe.

```sh
b="$PWD/benchmarks/evidence/measurements/2026-12-21-lighting"
d=$(mktemp -d)
c=compiler-goose/build/squidc-goose
export GOOSEW_BIN="$PWD/compiler-goose/build/goosew/v2026.6-11/bin/goosew"
mkdir "$d/previous" "$d/probe"
git archive 56239b3f compiler-goose std scripts VERSION | tar -xf - -C "$d/previous"
git archive be5f6b2b compiler-goose std scripts VERSION | tar -xf - -C "$d/probe"
(cd "$d/previous" && sh compiler-goose/build.sh --release)
(cd "$d/probe" && patch -p1 < "$b/startup.patch" && sh compiler-goose/build.sh --release)
taskset -c 4-11 python3 "$b/paired.py" "$d/previous/$c" "$d/probe/$c" \
  > "$d/paired.csv" 2> "$d/trace.txt"
taskset -c 4-11 python3 "$b/paired.py" "$d/previous/$c" "$d/probe/$c" \
  --seed 120407 --blocks 24 --control-blocks 0 > "$d/repeat.csv" 2> "$d/repeat.txt"
clang -shared -fPIC -O2 "$b/clock.c" -ldl -o "$d/clock.so"
taskset -c 4-11 python3 "$b/split.py" "$d/probe/$c" "$d/clock.so" > "$d/split.csv"
taskset -c 4-11 python3 "$b/split.py" "$d/probe/$c" "$d/clock.so" > "$d/split-repeat.csv"
cp "$b/summary.py" "$d/"
python3 "$d/summary.py"
```

The separate Linux diagnostic locates the eight-worker shared mapping
by size, one 64 MiB sync buffer and eight 64 MiB lanes plus metadata.
It matches the surrounding monotonic timestamps to the compiler's
`emit_us` and rejects ambiguous starts separated by 2 µs or more.
