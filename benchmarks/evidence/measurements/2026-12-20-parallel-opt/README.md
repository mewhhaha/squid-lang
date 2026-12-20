# Fresh builds with shared standard modules

The [earlier profile](../2026-12-20-parallel/README.md) found that parallel builds
rechecked the standard library. The compiler now shares verified standard
modules with the workers and skips checker workers for a lone application
module. It also prioritizes the longest downstream dependency chains and
moves temporary storage for strings, free type variables and ownership
checks off common paths.

![Median elapsed time and aggregate CPU savings](speed.svg)

## Fresh build results

The release compiler at `1192950d` won 107 of 108 alternating pairs against
`1cd15d7b`. Every build of a given project produced identical Wasm. Times
are medians in milliseconds. CPU sums the compiler and all children.

| Project | Files | Wall before → after | Speedup | Paired 95% interval | Faster pairs | CPU before → after |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Iterator tests | 17 | 179.11 → 121.27 | 1.48× | 1.42–1.56× | 36/36 | 334.76 → 131.83 |
| Ink game | 30 | 105.43 → 91.51 | 1.15× | 1.11–1.19× | 35/36 | 396.31 → 314.86 |
| Ink editor | 42 | 111.64 → 94.33 | 1.18× | 1.15–1.23× | 36/36 | 438.89 → 345.61 |

## Where the savings came from

The compiler spent slightly longer loading the project. It recovered much
more time in checking and lowering. On the parallel path the checking
timer includes lowering, packet transfer and joining workers. The combined
column uses the median of each run's sum so the two paths are comparable.

| Project | Bodies checked | Bodies lowered | Load ms | Check + lower ms | Wasm emission ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| Iterator tests | 1,368 → 28 | 1,404 → 29 | 13.32 → 16.43 | 100.27 → 40.02 | 53.44 → 51.94 |
| Ink game | 1,639 → 738 | 1,666 → 756 | 14.82 → 15.58 | 76.35 → 60.52 | 8.30 → 8.26 |
| Ink editor | 1,894 → 920 | 1,937 → 954 | 15.29 → 16.77 | 71.87 → 52.70 | 17.75 → 18.81 |

In the separate [profile runs](profile.csv), automatic checking went from
4 workers and 17 jobs to zero workers on iterator. Both Ink projects kept
8 workers. Game fell from 30 jobs to 20 and editor from 42 to 29. Median
worker replies shrank from 10.21 to 6.23 MB and 11.21 to 7.11 MB respectively.
There were no automatic retries. In a [one-worker control](control.csv),
adding a comment to a private copy of `std/iter.sq` raised median iterator
time from 122.87 to 271.16 ms by forcing standard modules through checking.

## Holding work constant

The [checker control](checker.csv) gave both versions a single worker and
identically edited copies of the standard library. Each version checked and
lowered the original number of bodies. With library reuse and scheduling
held constant, the checking gains on Ink were small. The iterator interval
includes no change.

| Project | Median checking ms | Speedup | Paired 95% interval | Faster pairs |
| --- | ---: | ---: | ---: | ---: |
| Iterator tests | 148.14 → 147.70 | 1.003× | 0.998–1.011× | 17/24 |
| Ink game | 153.41 → 151.12 | 1.015× | 1.008–1.025× | 21/24 |
| Ink editor | 164.48 → 161.70 | 1.017× | 1.010–1.025× | 21/24 |

The [small CLI controls](small.json) also produced identical Wasm with
fresh build medians 1.02–1.06× faster across seven programs. These shorter
runs used 12 alternating pairs per project and a single logical CPU.

## Dependency chains

In [12 separate traces](units.csv) the game contact module started at a
median 21.64 ms after worker launch, down from 32.54 ms. Editor scene
started at 27.01 ms, down from 44.55 ms. These are comparisons of the
whole change. Contact still finished last in every run and [waited](waits.csv)
14.07 ms for declarations, up from 13.30 ms. Scene finished last in nine
of twelve runs. The other three ended with `kernel_kits.sq`.

The Ink modules themselves used more aggregate worker CPU in these traces.
Game rose from 182.86 to 218.74 ms and editor from 192.94 to 223.48 ms
even as the total CPU cost fell. These sums include work outside the
checker and are sensitive to concurrent load. The single-worker control
above separates out changes when the amount of checking is held fixed.

For a separate [scheduling comparison](schedule.csv), the candidate
replayed the [old and new priorities](priorities.csv) on the same live
modules. Both policies used the shared library. The old policy gave a
module at least three times its own estimated cost. The new policy uses
its own cost plus the longest downstream path. Both estimate cost in
syntax nodes. The elapsed worker span measures launch through the last
Core publication.

| Project | Workers | Prior → path, ms | Speedup | Paired 95% interval | Pairs |
| --- | ---: | ---: | ---: | ---: | ---: |
| Game | [2](schedule2.csv) | 89.22 → 85.60 | 1.042× | 0.984–1.082× | 20 |
| Editor | 2 | 87.25 → 85.86 | 1.016× | 0.984–1.048× | 20 |
| Game | [4](schedule4.csv) | 56.16 → 53.48 | 1.050× | 0.994–1.097× | 20 |
| Editor | 4 | 55.33 → 52.85 | 1.047× | 0.976–1.083× | 20 |
| Game | [8](schedule.csv) | 52.06 → 53.27 | 0.977× | 0.955–1.022× | 32 |
| Editor | 8 | 43.18 → 43.49 | 0.993× | 0.960–1.040× | 32 |
| Game | [4, repeat](confirm4.csv) | 54.93 → 55.32 | 0.993× | 0.964–1.021× | 80 |
| Editor | 4, repeat | 53.10 → 53.26 | 0.997× | 0.974–1.023× | 80 |

The apparent four-worker advantage disappeared in the longer repeat.
Every interval includes 1×. The simpler path rule removes a multiplier,
but the comparison does not establish a scheduling speedup. The clearest
remaining target on game is the dependency between contact and shapes.

## Reproduction

The [input record](inputs.json) pins the two release executables, all
standard and Ink sources, CPU affinity and output hashes. The host was
a shared Linux x86-64 Ryzen 7 3800X running Clang 23 and goosew
v2026.6-11. The Ink checkout was at `e7fbfcb`. Use the same CLI for both
versions of the [small-project benchmark](small.json).

```sh
out=build/parallel-opt
study=benchmarks/evidence/measurements/2026-12-20-parallel-opt
# Save the two release binaries as $out/before and $out/final.
taskset -c 4-11 python3 benchmarks/tools/profile_parallel.py "$out/before" "$out" --compiler "$out/final"
taskset -c 6 python3 benchmarks/tools/repeat_build.py build/squid "$out/before" "$out/small.json" --compiler "$out/final" --no-cache --pairs 12
taskset -c 6 python3 "$study/checker.py" "$out" "$out/before" "$out/final"
```

[Elapsed-time pairs](paired.csv) alternate order after warmup. Each build
starts a new process. No compiler output cache is used. Intervals use
20,000 bootstrap resamples of entire pairs, dividing median times and
taking the 2.5th and 97.5th percentiles. Use NumPy 2.5.5 `default_rng(42)`
once per CSV, in project order, with the same indices for all metrics
within a project. The intervals capture sampling variation on this host.
Host load varied between experiments, so compare times within each run.

Worker traces follow the [earlier probe procedure](../2026-12-20-parallel/README.md#reproduction-and-limits)
and use the job count to account for prechecked modules. For scheduling,
wrap `squid_persist_node` in the candidate probe and replace each checker
priority with the corresponding column of `priorities.csv` by project
and unit number. Leave parse queue priorities unchanged. Alternate both
policies after one warmup pair and check each Wasm hash. In those CSVs,
`wall_us` is the compiler's internal total, `span_us` is the last worker
end timestamp and the tail columns track contact or scene regardless
of which module finished last. The instrumented runs are separate from
the main elapsed-time comparisons.
