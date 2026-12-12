# Cold Gdev checking with shared imports

**Sharing imports reduced worker CPU on both Gdev snapshots. Cold wall
time was inconclusive.** The checker keeps the catalog. A separate
experiment ran independent inference stores on three original modules.
It served real requests from another process's checked declarations, but
replaying those bodies for Core erased the benefit.

## Ordinary release builds

The reference was `2e89ea1e`. Both Linux binaries used the same Clang 23
and Goose (`ae52c8166daa`) with `-O2`. Each snapshot had 24 pairs each
of plain and profiled builds. Each build started a fresh compiler process,
opened the project with eight frontend workers and ran through receipt
of Wasm. There was zero syntax or module reuse. Profiled builds had zero
worker retries. The two compilers emitted the same set of two Wasm hashes
on each snapshot.

| Snapshot | Measure | Before ms | After ms | Paired saving ms [95% interval] |
| --- | --- | ---: | ---: | ---: |
| [339 modules](frozen.jsonl) | Plain wall | 1,435 | 1,656 | 105 [−157, 256] |
| | Check | 699 | 800 | 29 [−84, 161] |
| | Worker CPU | 2,386 | 2,351 | 53 [29, 77] |
| [340 modules](current.jsonl) | Plain wall | 856 | 841 | 1 [−87, 71] |
| | Check | 459 | 439 | 16 [−5, 76] |
| | Worker CPU | 2,244 | 2,198 | 46 [4, 81] |

Before and after are separate medians. The paired column takes the median
of differences within rounds. They can disagree under changing load. The
first run overlapped the Rust test suite on a busy host. The second started
after the suite finished. Worker CPU sums the workers' time across cores.

The frozen project went from 387,695 to 21,079 import requests with
10,565 bodies, 18,309 imported schemes and 2,036,642 type nodes unchanged.
The newer snapshot went from 388,877 to 21,110 requests with 10,584 bodies,
18,339 imported schemes and 2,044,134 type nodes unchanged. Requests
include registration and scheme lookups. Skipping registration avoids
creating per-module records for every visible value.

Backend time on the newer snapshot initially increased by a paired
27 ms (5–134 ms). A [follow-up](scheduler.jsonl) added Linux scheduler
counters to 24 profiled pairs. The slowdown did not repeat. Backend
paired saving was 17 ms (−13 to 39 ms) and main-thread CPU saving was
2 ms (−2 to 9 ms). Median time queued to run was 197 and 186 ms across
the full session. This records substantial scheduling delays but cannot
attribute any single phase's timing difference to contention.

## How the catalog works

A persistent worker owns the decoded interface and exports for each producer.
It now builds two read-only indexes when decoding a packet. Symbol lookup
returns an external target. The reverse lookup returns that target's first
spelling, including re-exports. Each namespace records where it appeared
among explicit imports so that using a different alias first cannot change
the source location of the binding. Early and final views stay alive for
the worker's lifetime. Each worker builds its own indexes.

A module applies local shadowing before exposing the implicit prelude.
It keeps prelude binding IDs in the source-order table that associated
method discovery already traverses. An inference store copies a scheme
on first use. Nominals, constructors, contracts, effects, explicit names
and source validation still use the ordered import walk.

## Testing independent stores on the original modules

The [experiment](groups.patch) runs the [previously measured declaration
partitions](../2026-12-12-gdev-groups/README.md) directly on the original
339 modules. No source rewriting or module identity changes are involved.
A fixed plan selects roots after the ordinary header and operator checks.
It is specific to the snapshot. The timings exclude dependency discovery
for planning. Ordinary recursive inference still follows every dependency.

The worker first checks common prerequisites. A Linux fork shares the
prepared headers, producer catalogs and inferred common schemes through
copy-on-write. Parent and child then infer disjoint branches with private
mutable stores. The child exports an early declaration packet, a mask of
offered bindings and two catalog lengths through a private queue. The parent
publishes that packet to real consumers, replays the right branch for Core
and checks the remaining roots. The normal packet confirmation compares the
offered interface with its final projection byte for byte. Any disagreement
would force a retry and fail the measurement.

| Module | Common | Left | Right | Final | Offered | Reads from common | Reads from child |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| world/salt.sq | 52 | 96 | 80 | 0 | 100 | 4 | 4 |
| actors/robots.sq | 32 | 29 | 56 | 1 | 56 | 1 | 7 |
| world_storage.sq | 4 | 17 | 18 | 9 | 17 | 0 | 0 |

All 12 split runs had these counts. Before replay the branches visited each
of their 296 bodies once. The normal worker counters omit the 154 child
elaborations. Every run had zero retries and emitted one of the two known
Wasm hashes. Changing root order changed the type-node count from 2,036,642
to 2,033,988 in both group modes.

### What the split saved and cost

Each [profiled round](branches.jsonl) used one binary, with the three
modes in balanced order. The standard mode runs the usual checker. Serial
checks the same groups in order without an early release for these three
modules. Split enables the fork, early release and replay. The split build
uses up to three additional processes beyond the eight workers. Its
compiler was built with the local ten-way Clang wrapper for iteration.
Compare modes within this experiment only.

* The summed time from the end of common inference through the two branches
  was 197.65 ms serial and 168.77 ms split, including transfer and publication
  in split mode. Median paired saving was 24.75 ms (95% bootstrap interval
  10.22–47.44). These durations can overlap across modules and exclude replay.
* Serializing the three packets took 3.02 ms of child CPU. Parent replay
  took 75.63 ms of CPU. Including measured child CPU through publication,
  split consumed an extra 88.17 ms of worker CPU against standard
  (72.61–93.55). Child teardown and trace writes after the sample are
  excluded.
* Whole-project checking was faster in 5 of 12 split pairs against
  standard. The median paired saving was −10.72 ms (−113.21 to 24.02).
  The split stays out of normal builds.

The missing result is a checked body that can cross stores. A principal
scheme lets another module call a function. Core also needs its body,
binding references, ownership facts, types, effects and obligations. A
future merger would need to relocate those IDs and preserve diagnostic
order and budget accounting. The 25 ms saving above is a small allowance
for that work on these three modules. It cannot be counted directly as a
cold-build speedup.

## Live integration

The tracked Gdev runner used eight workers, profiling and no disk cache.
Both releases compiled 340 modules and 4,250,642 source bytes without
retrying. Both Wasm files passed `wasm-validate --enable-all`. The Pen
release required its own Steamworks build directory on `LD_LIBRARY_PATH`.
Both outputs then ran one hardware startup frame. The trace and inspected
640×480 PNG matched byte for byte. This check covers startup only.

| Artifact | SHA-256 |
| --- | --- |
| Baseline Wasm | `fc49dc2c035e2c2e1e312380dfbfe7a6fa1a0f5163d7ce2383d6ffad4cdec641` |
| Candidate Wasm | `1112cfcb755f908bcc7827d663cc96642286e755cabc981c9e8e35ff1b734e45` |
| Pen | `29be328914bd42a7d5b7d1f9a03471d8b82ad4a162368f143111cfcc0c3158a5` |
| Guest trace | `21cd78655c31c0cb4c522c6e2d8b4ece44c8bbd6246cf22625ecb3c72b8356d8` |
| PNG | `19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8` |

## Reproduction

Run from the repository root with the archived snapshot's parent directory
as `ROOT`. It must contain Gdev and Ink. The group driver checks the
source digest before enabling the fixed binding IDs. The regular comparison
accepts another root and checks for input changes. Set `BEFORE` and `AFTER`
to ordinary release binaries compiled with the same Goose and Clang.

```sh
export PYTHONPATH=.
d=benchmarks/evidence/measurements/2026-12-12-gdev-catalog
python3 "$d/../2026-12-12-gdev-declarations/measure.py" "$BEFORE" "$AFTER" \
    --root "$ROOT" --pairs 24 > build/paired.jsonl

# Add --scheduler to the comparison for profiled pairs with Linux schedstat.

# Put the experimental patch in a disposable copy of the compiler sources.
probe=$(mktemp -d)
git archive HEAD compiler-goose std | tar -xf - -C "$probe"
git -C "$probe" apply "$PWD/$d/groups.patch"
(cd "$probe" && sh compiler-goose/build.sh --inline=-O2 --release --output "$probe/probe")
python3 "$d/branches.py" "$probe/probe" --root "$ROOT" > build/branches.jsonl
python3 "$d/report.py" build/paired.jsonl build/branches.jsonl
```

The branch trace uses nanoseconds for the fields ending in `Cpu` and
`Wall`. Each hit records a consumer unit and a producer binding. Top-level
`ms` measures wall milliseconds, and `check`, `cpu` and `backend` use
microseconds, as do `mainCpu` and `mainQueued`. The report pairs builds by round and resamples paired
differences 10,000 times with a fixed seed.
