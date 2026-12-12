# Parallel inference inside large Gdev modules

**The workers overlapped, but neither partition produced a reliable cold
speedup.** Keep the current early declaration packets. The experiment
points to sharing the prepared import environment across groups before
investing in a general merger for independent inference stores.

## What ran

The release comparison used Squid `350fcefb`, Linux, a shared Ryzen 7
7800X3D, eight frontend workers and the [newer Gdev snapshot](../2026-12-12-gdev-declarations/current.jsonl).
Input SHA-256 was `a6b34d85aa792893c0e8a18e79e67d3f47a585ee3039ea1200951246e7dfdb22`.
The compiler executable was `c97833b837ccdca7d449ec7ec347d5fd6916f923659fda2e76d471b0b00d7ced`.

**First experiment, split after headers.** A disposable compiler build
forked the real checker after header collection and operator validation.
It targeted producers eligible for early publication with at least 5,500
syntax nodes and a nonempty second part. One process started at the first
root after the source midpoint. The other started at the beginning.
Both followed normal recursive inference, including dependencies across
the cut. The parent recorded its elaborations at the cut, continued
through the rest of the module and supplied the entire result. This
measures duplication before a possible merge. No worker result from the
second process entered the artifact.

The [probe](fork.jsonl) counted 4,301 elaborations for the two parts
versus 3,477 for the whole modules. The excess was 824 (23.7%). The
second part alone reached 46 of 48 declarations in `world_storage.sq`.
The parent CPU field covers its full walk. The child CPU field includes
its initial process setup. The timing results below exclude this build.

**Second experiment, partition by dependency.** A separate instrumented
compiler recorded same-module edges in discovery and global preparation
and worker CPU in body inference and group finishing. Each
[graph row](groups.jsonl) contains a relative path, one-based local
binding, name, measured nanoseconds and direct dependency IDs. These
costs guide placement for this workload only.

The [scheduler](partition.py) closes both branches over their dependencies,
places their intersection in a shared group and leaves consumers of both
in a final group. A recursive cycle reached from either branch stays
together. Local type declarations go into the shared group. For salt the
scheduler selects the cut minimizing the heavier closure. For robots it
separates the update and its prerequisites from unrelated work. For world
storage it starts with the encode and decode paths. The latter two use
hand-selected roots. The original source declarations are checked by the
ordinary worker pool as temporary Squid modules.

| Original module | Shared | Branch 1 | Branch 2 | Final | Total values |
| --- | ---: | ---: | ---: | ---: | ---: |
| world/salt.sq | 52 | 96 | 80 | 0 | 228 |
| actors/robots.sq | 32 | 29 | 56 | 1 | 118 |
| world_storage.sq | 4 | 17 | 18 | 9 | 48 |

* `base` uses the original project.
* `join` re-exports each module's declarations under its original path.
* `direct` rewrites callers to import from the group that provides each
  name. One forwarding module becomes unreachable.

The second experiment exercises real independent stores, checking,
publication, lowering and execution. It also incurs real module import
costs and changes module identities. It cannot certify diagnostic order,
budget parity, incremental behavior or the cost of merging stores inside
a single module. The partition plan is precomputed, so the timings omit
graph construction and rewriting.

## Measurements

A [plain round](cold.jsonl) started a fresh process for each layout,
using prepared directories. A [profiled round](profile.jsonl) used fresh
processes and source overlays. The latter add 326 kB for `join` and 886 kB
for `direct`. Use the plain rounds for overall time. All builds had zero
module and syntax reuse. All profiled runs had zero checker retries.
The client timed project open through receipt of Wasm. Each successive
block of six rounds used all six orders once, shuffled with a fixed seed.

| Layout | Cold wins / 24 | Paired cold saving ms | Check wins / 18 | Paired check saving ms |
| --- | ---: | ---: | ---: | ---: |
| Join | 15 | 75 [−33, 272] | 12 | 29 [−10, 51] |
| Direct | 15 | 255 [−281, 555] | 10 | 8 [−21, 50] |

Savings are medians of baseline minus candidate in each round. Brackets
give percentile bootstrap intervals from 10,000 resamples of the paired
differences, using seed 31. The machine was heavily contended. Plain
baseline builds ranged from 790 to 7,105 ms. Even the median percentage
savings had intervals crossing zero. Do not compare the absolute times
to a quieter earlier run.

| Layout | Modules | Elaborated bodies | Imported schemes | Type nodes |
| --- | ---: | ---: | ---: | ---: |
| Base | 339 | 10,565 | 18,309 | 2,036,642 |
| Join | 348 | 10,565 | 19,316 | 2,080,506 |
| Direct | 347 | 10,565 | 19,316 | 2,077,324 |

Three [instrumented runs](overlap.jsonl) per layout recorded the worker,
module start, first body start, last body finish and start of lowering
in nanoseconds relative to the first target module. Empty body ranges
are zero. CPU fields are nanoseconds. Branch body intervals on distinct
workers overlapped in 8 of 9 cases for join and 9 of 9 for direct.
Intervals include descheduling. Median summed header and import setup
CPU for the three modules and their parts was 24.9 ms for the baseline,
64.7 ms for join and 60.0 ms for direct. Body inference and finishing
took 187.5, 169.8 and 165.7 ms respectively. These measurements include
instrumentation and should only be compared within this trace set.

## Reproduction and checks

Run from the Squid repository root. Supply the archived snapshot's parent
directory containing Gdev and Ink. The script checks the [36 affected
files](sources.json) before applying the snapshot-specific plan. It uses
temporary copies or in-memory overrides and leaves both sibling checkouts
alone. The original timings used separate scratch scripts. The replay
tool reproduced every overlay byte and the same output variants in smoke
runs of both modes.

```sh
export PYTHONPATH=.
d=benchmarks/evidence/measurements/2026-12-12-gdev-groups
python3 "$d/measure.py" --summarize "$d/cold.jsonl"
python3 "$d/measure.py" --summarize "$d/profile.jsonl"
python3 "$d/measure.py" --root build/stream/snapshot
python3 "$d/measure.py" --root build/stream/snapshot --profile
```

All six distinct Wasm hashes in the timing files passed WABT validation
and a hardware startup run using Pen
`81eaf0cbd0c899e69e10dbf06b7142be9d717e666859ce06ba0906c65b5dd20c`.
They produced the same guest trace
`1cba99da92420220f18727d25f460e376b9c2c0b033fe6a12886f0ada84820b6`
and inspected 640×480 PNG
`19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8`.
This covers one startup frame.
