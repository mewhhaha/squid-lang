# Fresh parallel builds on the iterator tests and Ink

The [earlier 2–5% gains](../2026-12-20-fresh/README.md) were too small
to confirm on this shared machine. In 36 alternating pairs per project, all
three estimates favored the new compiler, but each 95% interval includes
1.00×. All builds produced identical Wasm for a given project.

| Project | Files | Auto workers | Before ms | After ms | Speedup | 95% interval | Faster pairs |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Iterator tests | 17 | 4 | 228.10 | 221.97 | 1.028× | 0.982–1.045× | 19/36 |
| Ink game | 30 | 8 | 141.42 | 138.12 | 1.024× | 0.986–1.097× | 23/36 |
| Ink editor | 42 | 8 | 148.89 | 147.24 | 1.011× | 0.977–1.052× | 16/36 |

![Build phases and a representative Ink game worker trace](parallel.svg)

## Where the time goes

The [driver](../../../../compiler-goose/src/driver/cli_project.goose)
switches to the parallel loader at 16 files with automatic workers.
The [worker path](../../../../compiler-goose/src/reuse/persistent_unit.goose)
reuses the prelude but checks and lowers the remaining standard modules
again. Both revisions checked exactly 1,368, 1,639 and 1,894 bodies
respectively. Every automatic profile recorded one verified prelude
and zero retries. The new checker can spend less time on each body,
but the large reduction in body count from serial builds disappears.

The chart uses arithmetic means so the phases add up. The compiler's
parallel `check_us` clock covers worker setup, checking, interface
publication, lowering into Core, collecting results and joining workers.
The zero `lower_us` field on this path reflects that accounting.
Other time includes process startup and exit, index checks, writing and
cleanup. Positive deltas below are mean milliseconds saved per pair.

| Project | Current mean wall ms | Check and lower share | Load Δ | Check and lower Δ | Wasm Δ | Other Δ | Total Δ |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Iterator tests | 222.81 | 57.5% | 0.07 | 0.77 | 1.20 | 0.33 | 2.37 |
| Ink game | 142.55 | 74.4% | 0.60 | 1.88 | −0.04 | 0.12 | 2.57 |
| Ink editor | 146.87 | 66.6% | 0.99 | 3.10 | 0.01 | 0.28 | 4.38 |

On Ink, the combined checking phase accounts for most of the small mean
difference. On the iterator tests, emission accounts for roughly half.
The backend was unchanged. These differences are descriptive, and the
timings do not establish that the patch sped up emission.

## What workers actually did

A separate Linux probe timed every module from queue claim to publication
of Core. It read the compiler's own CPU counters for checking, freezing
the interface and lowering. Their sum matched the reported worker total
in every trace. The remaining CPU includes packet handling. The columns
below are medians over 12 current runs. Standard-library share cuts across
all phases. Average busy workers divides the sum of worker CPU by elapsed
time from launch to the last publication. Waits can overlap among workers.

| Project | Standard share of worker CPU | Checking | Freeze | Lower | Average busy workers | Last module in 12/12 runs |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| Iterator tests | 82.7% | 80.8% | 1.2% | 15.9% | 2.21 / 4 | `tests/std/iter.sq` |
| Ink game | 36.5% | 74.6% | 1.3% | 21.4% | 4.02 / 8 | `ink/lib/physics/contact.sq` |
| Ink editor | 35.1% | 75.4% | 1.6% | 20.7% | 4.48 / 8 | `ink/lib/editor/scene.sq` |

- The iterator entry started at 71.9 ms, used 56.1 ms of CPU and
  spent 11.1 ms waiting for declarations. Emitting 404 Wasm functions
  cost another 66.3 ms on average in ordinary builds.
- Game contact started at 46.7 ms and waited 18.7 ms for declarations
  from shapes. The chart shows round 2, the trace closest to the median
  span. Six workers had published their last module by 65 ms. Contact
  finished at 88.8 ms.
- The editor scene module started at 68.5 ms, used 19.8 ms of CPU and
  had no median declaration wait. Its late start leaves little work for
  the other workers. Inspect when its dependencies become available before
  changing queue priorities.

## Which change to try first

**Prefer the prechecked library for projects with only standard imports.**
In a separate uninstrumented sweep, one worker won 17 of 18 iterator rounds.
It checked 28 bodies and lowered 29, compared with 1,368 and 1,404 in
automatic mode. Appending a comment to a private copy of `std/iter.sq`
forced the same one-worker compiler to check 1,368 bodies again and raised
the median from 218.59 to 442.66 ms. The resulting Wasm stayed identical.

Keep parallel checking for mixed projects. Automatic selection beat one
worker in all 15 rounds for each Ink project. The next experiment there is
to supply verified standard dependencies to the parallel queue, then retime
contact and scene. The standard CPU percentages are an upper bound on
the work targeted by reuse. Wall time also depends on overlapping jobs.

| Current compiler, separate control run | 1 worker | 4 workers | 8 workers | Automatic |
| --- | ---: | ---: | ---: | ---: |
| Iterator tests | 218.59 ms | 301.56 ms | 302.79 ms | 309.07 ms |
| Ink game | 420.94 ms | 195.52 ms | 198.37 ms | 204.19 ms |
| Ink editor | 500.45 ms | 385.15 ms | 293.99 ms | 281.52 ms |

## Reproduction and limits

Linux x64 Ryzen 7 3800X, CPUs 4–11 on eight physical cores, Clang 23,
goosew v2026.6-11. The baseline was `5cce9e5f`, the candidate `cef5002a`
and Ink `e7fbfcb`. Each call launched `build-project` directly, deleted
the previous output and used no Wasm cache. The OS file cache was warm.
The host became busier during the later controls. Compare within each
experiment. The differing absolute times across tables illustrate why.

Use the [runner](../../../tools/profile_parallel.py) from the repository root
with the saved baseline and candidate release binaries. Keep Ink beside
Squid. All reported measurements exclude one warmup per configuration.

```sh
out=build/parallel-profile
taskset -c 4-11 python3 benchmarks/tools/profile_parallel.py /path/to/baseline "$out"
```

- [Inputs and output hashes](inputs.json) and [ordinary builds](paired.csv).
  Divide median elapsed times. For each interval, resample 36 whole pairs
  with replacement 20,000 times and take percentiles 2.5 and 97.5 of the
  ratios. Use NumPy 2.5.5 `default_rng(42)` once, advancing from iterator
  to game to editor. These intervals describe sampling variation on this
  host and cannot exclude systematic timing bias.
- [Compiler profiles](profile.csv) rotate six configurations for 12 rounds.
  [Controls](control.csv) rotate five configurations for Ink and six for
  iterator, each over three full rotations. Zero workers means automatic.
  CPU time sums user and system time of the compiler and its children.
- [Worker spans](units.csv) and [declaration waits](waits.csv) use the
  [linker probe](trace.c) and [collector](trace.py) separately from all
  elapsed-time comparisons. The probe depends on this pair of revisions'
  little-endian Core packet layout. It adds trace overhead.

To reproduce the probe, save this directory and the runner together with
their relative paths. Run the link command from each corresponding checkout
after its release build, with the original build objects and stage logs
still available. The script verifies that the uninstrumented link is
byte-identical to that release before linking a separate trace executable.
Use absolute paths to the same script and output directory for both links.
Run collection from the candidate checkout.

```sh
trace="$PWD/benchmarks/evidence/measurements/2026-12-20-parallel/trace.py"
out="$PWD/build/parallel-profile"
# From the baseline checkout
python3 "$trace" --link "$out/before"
# From the candidate checkout
python3 "$trace" --link "$out/after"
taskset -c 4-11 python3 "$trace" --collect "$out"
```
