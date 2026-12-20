# Ink build times with an explicit type for shapes.far

Declaring `far` as `F32` shortened fresh builds of Ink's game example in
two experiments. The larger physics examples spent less time waiting
inside contact but showed no reliable improvement in total build time.
For game, use the [one-line patch](ink-far.patch). There is no measured
reason to move the bounds function or change the compiler's inference rules.

![Time saved and paired intervals in the second experiment](contact.svg)

## Fresh builds

In the [first experiment](timings.csv), game took 93.54 ms at baseline,
85.51 ms with the explicit type, 94.59 ms with only `bounds` moved before
the hull helpers, and 85.49 ms with both changes. The annotation alone
saved 8.04 ms (8.6%, paired 95% interval 4.32–12.94 ms). Physics appeared
21.73 ms slower, but the interval included zero and the difference shrank
in the repeat.

The [second experiment](repeat.csv) tested just the annotation. Game
saved 4.6%. The editor never imports the physics modules and measures
how much variation is possible even with the same input graph. Columns
are independently rounded. Positive savings mean a shorter build.

| Project | Baseline ms | Explicit F32 ms | Saved ms | Paired 95% interval, ms | Faster pairs |
| --- | ---: | ---: | ---: | ---: | ---: |
| Game | 95.51 | 91.13 | 4.37 | 2.48 to 10.51 | 38/48 |
| Physics | 222.90 | 226.10 | −3.20 | −13.91 to 9.68 | 17/48 |
| Steps | 228.67 | 224.62 | 4.05 | −4.94 to 13.05 | 23/48 |
| Joints | 228.39 | 234.82 | −6.43 | −15.27 to 9.23 | 25/48 |
| Editor | 98.35 | 95.18 | 3.17 | −3.29 to 8.86 | 24/48 |

## What blocked contact

The [checker](../../../../compiler-goose/src/check/check.goose) creates a
pending literal when it encounters a floating-point number without a
known type. Its `publishGroup` function withholds declarations with
unresolved literals so another worker cannot rely on a provisional type.
This matters for the unannotated `far` at line 119 of Ink's
`lib/physics/shapes.sq`. Contact first reads it at line 171 of
`lib/physics/contact.sq`.

The [queue probe](../2026-12-20-parallel/trace.c) recorded the binding
number requested at each wait. On these sources, top-level values and
functions are numbered from one in source order. The long wait was for
binding 7, `far`. In separate diagnostic runs, moving the declaration
ahead of `zero` moved the wait to 5. Inserting a private constant just
before it moved the wait to 8. Both changes preserved the game Wasm.

The [one-line patch](ink-far.patch) supplies the expected type as soon
as the literal is checked. The usual safety checks for publishing a
declaration still apply. The experiment used private copies of Ink's
library and left the checkout unchanged.

## Why the whole build sometimes gets faster

In the [worker traces](waits.csv), contact finished last in all 12
baseline game builds. After the annotation it finished last five times
and shapes finished last seven times. Moving `bounds` too shortened
contact's median wait further to 2.51 ms, but shapes was still running.
Workers finished at 51.41 ms with both changes and 51.91 ms with the
annotation alone. That leaves little room for the second change to help.

The table reports median milliseconds across 12 traces per variant.
The first two columns measure blocking inside contact. The last two
measure elapsed time since checker workers started.

| Project | Waiting for far | Waiting for all shapes declarations | Contact finished | Last worker finished |
| --- | ---: | ---: | ---: | ---: |
| Game | 13.38 → 0 | 14.61 → 4.86 | 61.00 → 50.87 | 61.00 → 51.91 |
| Physics | 12.82 → 0 | 14.13 → 6.79 | 54.37 → 47.75 | 102.93 → 100.59 |
| Steps | 11.42 → 0 | 12.46 → 3.56 | 52.61 → 44.52 | 96.71 → 92.19 |
| Joints | 13.67 → 0 | 16.59 → 10.59 | 53.44 → 51.25 | 97.84 → 102.85 |

In physics, steps and joints, `lib/physics.sq` finished last in every
trace. The next dependency to investigate is its call to
`scene.empty_bodies` at line 62. The physics example spent a median
31.34 ms waiting for that declaration at baseline. Scene itself spent
17.55 ms waiting on `shapes.pack`. Those waits can overlap.

All five projects produced byte-identical Wasm across the four variants.
Both baseline and annotated outputs passed `wasm-validate` and returned
identical values from `sample 1.0`, `fall 3.0`, `advance 0.016`,
`pendulum 1` and `edit_and_play 0.1`, respectively.

## Reproduction and limits

Use the Squid release compiler from `7e374823` and sibling Ink at
`e7fbfcb`. The [input hashes](inputs.json) include the compiler, sources,
four versions of shapes and five Wasm outputs. Measurements used a shared
Linux x86-64 Ryzen 7 3800X host with eight logical CPUs available. The
compiler selected its own worker count.

```sh
study=benchmarks/evidence/measurements/2026-12-21-contact
out=build/contact
cc=compiler-goose/build/squidc-goose
taskset -c 4-11 python3 "$study/study.py" "$cc" "$out"
taskset -c 4-11 python3 "$study/study.py" "$cc" "$out/repeat" --repeat
python3 "$study/../2026-12-20-parallel/trace.py" --link "$out/probe"
taskset -c 4-11 python3 "$study/waits.py" "$out/probe" "$out/repeat"
```

The [runner](study.py) times a fresh `build-project` process with runtime
index checks, installed standard sources and a temporary Ink library
at the same path for each variant. File edits and Wasm verification are
outside the timer. One warmup round is discarded. The four-way run balances
position and preceding variant. The repeat alternates adjacent baseline
and annotated builds and cycles through all five projects in each round.

For the 95% intervals, resample complete rounds within each project
20,000 times with replacement. For each resample subtract the median
annotated wall time from the median baseline time. Use percentiles 2.5
and 97.5 and NumPy 2.5.5 `default_rng(42)` once per CSV in project order.
These intervals capture sampling variation on this host. Load changed
between runs, so compare variants within each run.

The [trace collector](waits.py) depends on the pinned sources' binding
order and the [earlier probe's](../2026-12-20-parallel/README.md#reproduction-and-limits)
Linux packet layout. It checks worker counts, CPU totals, wait totals
and Wasm hashes. The probe adds overhead and runs separately from wall
timings. Waiting for one declaration can span several publications.
