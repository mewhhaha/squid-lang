# Joining independent Core fragments on cold Gdev builds

**Replay is gone. Splitting three modules still took more CPU and did
not reliably reduce cold wall time.** The compiler implementation is
available as a [standalone experiment](build.sh). The default scheduler
stays unchanged.

## Measurements

Each snapshot has 16 plain pairs and 16 profiled pairs. Times are
milliseconds on a shared Ryzen 7 7800X3D. A positive paired saving
favors the split. The last column gives the median of within-pair
differences with a 95% bootstrap interval. The middle columns give
separate medians. They can disagree as machine load changes.

| Gdev | Metric | Ordinary | Split | Paired saving [interval] |
| --- | --- | ---: | ---: | ---: |
| [339 modules](frozen.jsonl) | Plain wall | 1,337 | 1,445 | −29 [−123, 26] |
| | Check | 758 | 771 | 17 [−41, 46] |
| | Worker CPU | 2,666 | 2,715 | −46 [−77, −18] |
| | CPU of three modules | 260 | 306 | −45 [−52, −43] |
| [340 modules](current.jsonl) | Plain wall | 1,999 | 2,028 | −31 [−285, 31] |
| | Check | 1,246 | 1,187 | −67 [−398, 15] |
| | Worker CPU | 2,793 | 2,844 | −63 [−93, −31] |
| | CPU of three modules | 266 | 308 | −40 [−46, −35] |

The split won 6 and 7 plain pairs respectively. The three modules
together took extra CPU in **all 32**. This last comparison uses the
plain samples. The worker and phase rows use the profiled samples.
Host load varied substantially, including one-minute load averages
above 60 on 16 logical CPUs. Compare within pairs.

### Where the overlap went

Both modes started the module clock just before checking and stopped
after publication of complete Core. The table shows paired elapsed
savings, in milliseconds, on ordinary unprofiled builds.

| Module | 339 modules | 340 modules |
| --- | ---: | ---: |
| world/salt.sq | −11 [−28, 12] | −1 [−32, 13] |
| actors/robots.sq | 10 [−14, 24] | 32 [14, 50] |
| world_storage.sq | −22 [−45, −9] | −24 [−40, −1] |

On the 340-module project, the parent spent about 39 ms of CPU on
the robots branch. The child spent about 40 ms through publication.
Storage was lopsided at 20 and 39 ms. Storage already finished last
among the three modules in 24 of 32 ordinary builds. With splitting it
finished last in 30. Even if robots finished instantly, holding the
other two completion times fixed would leave the median last completion
unchanged. This comparison excludes downstream effects.

The three packets totaled about 2.2 MB. Encoding, reading and restoring
them cost about 10 ms of CPU combined. Planning cost another 2 ms and
finishing inference in the three children cost 14–15 ms. The two
branches also copied some of the same imported schemes, adding 243
imports on the older snapshot and 242 on the newer. These timings
include work that also exists in an ordinary check. They are not all
incremental costs.

The report also models two continuously available cores per split by
subtracting the shorter branch CPU from combined module CPU. It leaves
the rest serial, ignores scheduling delays and sums the three module
durations. That model suggests 41–45 ms of local savings. It cannot
predict the project time because modules overlap and some workers wait
for other producers. The observed joint CPU increase and the storage
delay argue against further tuning packet encoding alone.

## Verification and limits

Both modes elaborated 10,565 and 10,584 bodies on the two snapshots
and lowered 10,823 and 10,842 bodies respectively. Each assembled
module had exactly one body per planned global. All 128 builds produced
one of the two previously recorded Wasm variants for their inputs.
Both modes emitted both variants on each snapshot. WABT validated all
four artifacts. The profiled builds had zero worker retries.

[Two negative cases](diagnostics.py) inserted a Boolean where a U32 was
required in a copy of the 339-module project. Both branches of storage
were exercised. Both modes returned identical ordered diagnostics,
including the type mismatch at byte offsets 26256–26287 in
`encode_schema` and 32738–32769 in `decode_schema`.

This experiment is limited to fresh Linux project workers. It can start
more processes than the configured worker count. Two diagnostic examples
and matching Wasm on Gdev do not establish budget accounting or diagnostic
order for arbitrary programs. Cross-branch constraints, effects and type
identity also need independent coverage before production use.

### Live checkout and Pen

The live sibling sources changed since the snapshots. A separate
[12-pair repeat per mode](live.jsonl) when load eased measured 1,006
and 1,022 ms cold. The paired median saving was 30 ms [−38, 50] for
the project and 3 ms [−30, 40] for checking. Worker CPU increased
48 ms [28, 58]. Robots published 17 ms sooner and storage 11 ms later.
Storage finished last among the three in 11 of 12 ordinary builds and
every split build. The three modules together used more CPU in all
12 pairs.

The live project had 340 modules, 4,251,578 source bytes and 10,588
elaborations. Both modes emitted both live hashes. The integration
runner also compiled it with the production release and the experiment
with eight workers, profiling, no cache and no retries. WABT validated
both artifacts. I inspected the 640×480 startup frame from the hardware
Pen run. Its PNG and one-frame trace matched the production control
byte for byte. This checks startup only.

| Live artifact | SHA-256 |
| --- | --- |
| Production Wasm | `d71f8cae3db71a76f8751b8874e9a3d317b45fd0799a5da8b3690b3ea707fb30` |
| Joined Wasm | `0f2fa2693482a2d18f3a9f074119640f8c46a8f187bcb56b0a0ba0916adbbd49` |
| Pen | `017707cd36706f5acd54ecd1798586aae591379df82d4ff07dd18586ef93b976` |
| Sibling wtime-aot | `ef159f8b7f4e138f892cfe972af14d329e952bd31d3b62ece4cc3ab2ad0e7b77` |
| PNG | `19a03f0a92e7ad3cd6c1480ab2e538cd57a4553963ffa03122d4b59a68b663e8` |
| Trace | `21cd78655c31c0cb4c522c6e2d8b4ece44c8bbd6246cf22625ecb3c72b8356d8` |

The Pen binary required `--cdylib`. The installed wtime tool rejected
that option. Both runs used `PEN_WTIME_AOT_BIN` pointing to the release
binary in `../wtime/tools/wtime-aot/target/release`.

## How the checker joins Core

The [patch](fragments.patch) extends the persistent Linux worker in
`5977b979`. It changes no Squid sources or module identities. The earlier
[parallel experiment](../2026-12-12-gdev-catalog/README.md) sent only
signatures and checked 154 bodies twice. Here the child returns executable
Core, including its type tables. The parent never needs the child's mutable
inference store.

1. After header collection, discover local dependencies and process roots
   in descending order of source span. Give each dependency closure to
   the lighter side after allowing for dependencies already on that side.
   Check the intersection once. Delay roots with substantial dependencies
   on both branches. A cycle reached by either branch stays together.
2. Fork after shared prerequisites. Both processes keep the same headers,
   global IDs and bindings allocated before the fork. Each gets private
   inference state. Compare the completed binding set and elaboration
   count with the plan after each group. The parent can still release
   stable declarations early, subject to ordinary packet confirmation.
3. The child finishes inference and lowers the common and right bodies.
   It leaves slots for the others and sends its tables through a private
   queue. The parent imports missing schemes with fresh variables, then
   checks the remaining roots. Already complete globals are skipped.
4. Start with the child's Core tables. Reuse shared binding IDs, match
   external bindings by target and append new parent locals. Fill the
   missing global slots, lower only the remaining bodies, verify the
   body-to-binding links and run uniqueness on the assembled module.

The planner looks at modules of at least 64 KiB with at least 24 imports
and 32–384 values. It requires simple declaration forms and sequential
global IDs. Each branch must own at least 15,000 source bytes and a fifth
of the value bytes. These filters came from the Gdev workload. An earlier
size-only trial selected seven modules. In `std/bytes.sq` one branch
inferred an extra dependency. Its final body count still looked correct.
That motivated the per-binding checks. The benchmark fails on retries.

| Module | Common | Parent | Child | After join |
| --- | ---: | ---: | ---: | ---: |
| world/salt.sq | 38 | 78 | 105 | 7 |
| actors/robots.sq | 32 | 31 | 55 | 0 |
| world_storage.sq, 339 modules | 2 | 14 | 28 | 4 |
| world_storage.sq, 340-module snapshot | 2 | 15 | 27 | 4 |
| world_storage.sq, live | 2 | 14 | 28 | 4 |

The module IDs in the logs are 177, 297 and 37 on the 339-module
snapshot and 178, 298 and 37 on the 340-module snapshot.

## Reproduce

Run from the Squid repository root on Linux. Use the same Goose and
Clang for both modes. The build script extracts the pinned source into
a temporary directory and leaves the usual compiler alone. The comparison
runs the same instrumented executable in both modes. Its launcher sets
`SQUID_PROBE_GROUPS` only for the split mode. Set `ROOT` to a directory
with the two sibling checkouts or a frozen copy of Gdev and Ink.

```sh
export PYTHONPATH=.
d=benchmarks/evidence/measurements/2026-12-12-gdev-fragments
sh "$d/build.sh"
ROOT=..
python3 "$d/compare.py" build/squidc-fragments --root "$ROOT" --pairs 16 \
    --out build/fragment-wasm > build/fragment-pairs.jsonl
python3 "$d/report.py" build/fragment-pairs.jsonl
for f in build/fragment-wasm/*; do wasm-validate --enable-all "$f"; done
python3 "$d/diagnostics.py" build/squidc-fragments --root "$ROOT"
```

The recorded binary used Clang 23.1.5, Goose `ae52c8166daa` and
`-O2` with ten parallel C translation units. Each JSONL file records
the binary hash and an input digest using the
[earlier comparison](../2026-12-12-gdev-declarations/measure.py).
The digest is checked after the final build. Plain and profiled rounds
alternate order and so do the two modes within each pair. The report
resamples paired differences 10,000 times with a fixed seed.

Each sample opens a fresh project process and ends on receipt of complete
Wasm. The OS file cache is warm. No project artifact, syntax or module is
reused. The eight ordinary workers can each start one child for a split.
The plain measurements still include a few timing records on stderr.
Profiled runs check that all modules ran once through the worker queue,
with zero retries.

* `ms` is wall time in milliseconds. Phase and aggregate worker CPU
  fields are microseconds. The worker counter omits children, so the
  harness adds each child's thread CPU through publication. It excludes
  child teardown. Other frontend counters such as type nodes still omit
  child work. The patch counts imported schemes and body work on both sides.
* `units` holds nanoseconds. `checked` ends after module checking and
  reaping the child. `published` includes interface and Core publication.
  Both start immediately before checking. `workerCpu` covers the latter
  interval and includes child CPU. Modules can overlap, so the sum of
  their times is a cost comparison, never a project duration.
* `parts` records split timings in nanoseconds. `childCpu` runs from
  process creation through right inference. `finishCpu`, `lowerCpu`
  and `writeCpu` follow it. `leftCpu` includes the fork. `readCpu`
  and `adoptCpu` measure decoding and scheme adoption. `mergeCpu`
  includes lowering the remaining bodies and uniqueness. `totalWall`
  starts at the fork and ends after merging, excluding the common work.
